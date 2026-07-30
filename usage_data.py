"""Read-only access to Codex account rate-limit snapshots.

The module asks the local Codex app-server for rate limits and reads only model
metadata needed by the UI. It never opens auth/session secrets or performs its
own network requests.
"""

from __future__ import annotations

import json
import os
import queue
import re
import shutil
import sqlite3
import subprocess
import sys
import threading
import time
from dataclasses import asdict, dataclass
from datetime import datetime
from pathlib import Path
from typing import Any, Iterable


@dataclass(frozen=True)
class RateSample:
    timestamp: float
    used_percent: float
    resets_at: int
    window_minutes: int
    plan_type: str
    limit_name: str = ""
    limit_id: str = "codex"


@dataclass(frozen=True)
class UsageSnapshot:
    used_percent: float
    remaining_percent: float
    resets_at: int
    window_minutes: int
    plan_type: str
    model: str
    reasoning_effort: str
    observed_at: float
    predicted_exhaustion_at: float | None
    forecast_window_hours: float | None
    forecast_is_carryover: bool = False


@dataclass(frozen=True)
class ActiveCodexContext:
    model: str
    reasoning_effort: str
    observed_at: float = 0.0


def parse_iso_timestamp(value: str) -> float:
    return datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()


def extract_rate_sample(record: dict) -> RateSample | None:
    payload = record.get("payload")
    if not isinstance(payload, dict):
        return None
    limits = payload.get("rate_limits")
    if not isinstance(limits, dict):
        return None
    primary = limits.get("primary")
    if not isinstance(primary, dict):
        return None

    timestamp = record.get("timestamp")
    used = primary.get("used_percent")
    resets_at = primary.get("resets_at")
    window = primary.get("window_minutes")
    if not isinstance(timestamp, str):
        return None
    if not isinstance(used, (int, float)) or not isinstance(resets_at, int):
        return None
    if not isinstance(window, int):
        window = 0

    return RateSample(
        timestamp=parse_iso_timestamp(timestamp),
        used_percent=max(0.0, min(100.0, float(used))),
        resets_at=resets_at,
        window_minutes=window,
        plan_type=str(limits.get("plan_type") or ""),
        limit_name=str(limits.get("limit_name") or ""),
    )


def compact_samples(samples: Iterable[RateSample], limit: int = 2500) -> list[RateSample]:
    ordered = sorted(samples, key=lambda item: item.timestamp)
    compact: list[RateSample] = []
    for sample in ordered:
        if compact and (
            compact[-1].limit_id == sample.limit_id
            and compact[-1].resets_at == sample.resets_at
            and compact[-1].used_percent == sample.used_percent
        ):
            compact[-1] = sample
        else:
            compact.append(sample)
    return compact[-limit:]


def estimate_exhaustion(
    samples: Iterable[RateSample],
    current: RateSample,
) -> tuple[float | None, float | None]:
    """Return a conservative linear projection using the recent 6–24 hour trend."""

    candidates = [
        item
        for item in compact_samples(samples)
        if item.limit_id == current.limit_id
        and item.resets_at == current.resets_at
        and item.timestamp <= current.timestamp
        and item.used_percent <= current.used_percent
    ]
    if len(candidates) < 2 or current.used_percent >= 100:
        return None, None

    base: RateSample | None = None
    for horizon_hours in (6.0, 12.0, 24.0, 72.0):
        cutoff = current.timestamp - horizon_hours * 3600
        eligible = [
            item
            for item in candidates
            if item.timestamp >= cutoff
            and current.used_percent - item.used_percent >= 2.0
            and current.timestamp - item.timestamp >= 10 * 60
        ]
        if eligible:
            base = eligible[0]
            break
    if base is None:
        return None, None

    elapsed_hours = (current.timestamp - base.timestamp) / 3600
    consumed = current.used_percent - base.used_percent
    if elapsed_hours <= 0 or consumed <= 0:
        return None, None

    percent_per_hour = consumed / elapsed_hours
    if percent_per_hour < 0.02:
        return None, elapsed_hours
    hours_left = (100.0 - current.used_percent) / percent_per_hour
    return current.timestamp + hours_left * 3600, elapsed_hours


def estimate_carryover_exhaustion(
    samples: Iterable[RateSample],
    current: RateSample,
) -> tuple[float | None, float | None]:
    """Project a fresh window from the last comparable observed consumption rate.

    A rate-limit reset deliberately changes ``resets_at``.  That must prevent us
    from treating the old percentage as part of the new window, but it should
    not blank the forecast every time the allowance renews.  We therefore reuse
    only a previously measured *rate*, never an old percentage, and only when
    the plan and window length are compatible.
    """

    ordered = compact_samples(samples)
    prior_resets = sorted(
        {
            item.resets_at
            for item in ordered
            if item.limit_id == current.limit_id
            and item.resets_at != current.resets_at
            and item.window_minutes == current.window_minutes
            and (not current.plan_type or item.plan_type == current.plan_type)
            and current.timestamp - item.timestamp <= 31 * 86400
        },
        reverse=True,
    )
    for reset_at in prior_resets:
        group = [
            item
            for item in ordered
            if item.limit_id == current.limit_id and item.resets_at == reset_at
        ]
        if len(group) < 2:
            continue
        previous = max(group, key=lambda item: item.timestamp)
        predicted, horizon = estimate_exhaustion(group, previous)
        if predicted is None or horizon is None:
            continue
        seconds_left = predicted - previous.timestamp
        consumed_left = 100.0 - previous.used_percent
        if seconds_left <= 0 or consumed_left <= 0:
            continue
        rate_per_second = consumed_left / seconds_left
        if rate_per_second <= 0:
            continue
        return current.timestamp + (100.0 - current.used_percent) / rate_per_second, horizon
    return None, None


def parse_active_model_label(value: str) -> tuple[str, str]:
    """Normalize the localized model selector exposed by the Codex desktop UI."""

    normalized = " ".join(value.strip().split())
    lowered = normalized.casefold()
    effort = ""
    effort_aliases = (
        ("очень высокий", "xhigh"),
        ("very high", "xhigh"),
        ("максимальный", "max"),
        ("maximum", "max"),
        ("ультра", "ultra"),
        ("ultra", "ultra"),
        ("средний", "medium"),
        ("medium", "medium"),
        ("высокий", "high"),
        ("high", "high"),
        ("низкий", "low"),
        ("low", "low"),
    )
    for alias, canonical in effort_aliases:
        if alias in lowered:
            effort = canonical
            break

    version_match = re.search(r"\b(5(?:\.\d+){1,2})\b", lowered)
    version = version_match.group(1) if version_match else ""
    for family in ("sol", "terra", "luna"):
        if family in lowered:
            return f"gpt-{version or '5.6'}-{family}", effort
    if "spark" in lowered:
        return f"gpt-{version or '5.3'}-codex-spark", effort
    if version:
        return f"gpt-{version}", effort
    return normalized, effort


def select_rate_limit_snapshot(
    response: dict[str, Any],
    model: str,
) -> tuple[str, dict[str, Any]] | None:
    """Choose the metered bucket that belongs to the model on the open page."""

    buckets = response.get("rateLimitsByLimitId")
    if not isinstance(buckets, dict):
        buckets = {}
    model_name = model.casefold()
    if "spark" in model_name:
        for limit_id, snapshot in buckets.items():
            if not isinstance(snapshot, dict):
                continue
            limit_name = str(snapshot.get("limitName") or "").casefold()
            if "spark" in limit_name or "bengalfox" in str(limit_id).casefold():
                return str(limit_id), snapshot
    else:
        standard = buckets.get("codex")
        if isinstance(standard, dict):
            return "codex", standard

    legacy = response.get("rateLimits")
    if isinstance(legacy, dict):
        return str(legacy.get("limitId") or "codex"), legacy
    for limit_id, snapshot in buckets.items():
        if isinstance(snapshot, dict):
            return str(limit_id), snapshot
    return None


class ActiveCodexContextReader:
    """Read the visible page's model selector through native accessibility APIs."""

    def __init__(self, helper_path: Path | None = None) -> None:
        if helper_path is not None:
            self.helper_path = helper_path
        elif sys.platform == "darwin":
            self.helper_path = Path(__file__).with_name("active_codex_context_mac.js")
        else:
            self.helper_path = Path(__file__).with_name("active_codex_context.ps1")

    def read(self) -> ActiveCodexContext | None:
        if not self.helper_path.is_file():
            return None
        if sys.platform == "darwin":
            osascript = shutil.which("osascript")
            if not osascript:
                return None
            command = [osascript, "-l", "JavaScript", str(self.helper_path)]
        else:
            powershell = shutil.which("powershell.exe") or shutil.which("powershell")
            if not powershell:
                return None
            command = [
                powershell,
                "-NoLogo",
                "-NoProfile",
                "-NonInteractive",
                "-ExecutionPolicy",
                "Bypass",
                "-File",
                str(self.helper_path),
            ]
        try:
            result = subprocess.run(
                command,
                capture_output=True,
                text=True,
                encoding="utf-8-sig",
                errors="replace",
                timeout=4,
                creationflags=0x08000000 if os.name == "nt" else 0,
            )
            if result.returncode != 0 or not result.stdout.strip():
                return None
            payload = json.loads(result.stdout.strip().splitlines()[-1])
            if not payload.get("windowPresent"):
                return None
            model, effort = parse_active_model_label(str(payload.get("modelLabel") or ""))
            if not model:
                return None
            return ActiveCodexContext(
                model=model,
                reasoning_effort=effort,
                observed_at=float(payload.get("observedAt") or time.time()),
            )
        except (OSError, subprocess.SubprocessError, ValueError, TypeError, json.JSONDecodeError):
            return None


class CodexAppServerClient:
    """Small long-lived JSONL client for the local Codex app-server."""

    def __init__(self, codex_dir: Path) -> None:
        self.codex_dir = codex_dir
        self.process: subprocess.Popen[str] | None = None
        self._next_id = 0
        self._pending: dict[int, queue.Queue[dict[str, Any]]] = {}
        self._lock = threading.Lock()
        self._reader_thread: threading.Thread | None = None

    def _find_executable(self) -> Path | None:
        configured = os.environ.get("CODEX_EXE")
        if configured and Path(configured).is_file():
            return Path(configured)
        candidates: list[Path] = []
        if sys.platform == "darwin":
            candidates.extend(
                [
                    Path.home() / ".codex" / "bin" / "codex",
                    Path("/Applications/Codex.app/Contents/MacOS/codex"),
                    Path("/Applications/Codex.app/Contents/Resources/codex"),
                    Path.home() / "Applications" / "Codex.app" / "Contents" / "MacOS" / "codex",
                    Path.home() / "Applications" / "Codex.app" / "Contents" / "Resources" / "codex",
                ]
            )
            for app_root in (
                Path("/Applications/Codex.app/Contents"),
                Path.home() / "Applications" / "Codex.app" / "Contents",
            ):
                if app_root.is_dir():
                    candidates.extend(app_root.glob("**/codex"))
        else:
            local_app_data = Path(os.environ.get("LOCALAPPDATA", Path.home() / "AppData" / "Local"))
            candidates.extend((local_app_data / "OpenAI" / "Codex" / "bin").glob("*/codex.exe"))
        candidates = [item for item in candidates if item.is_file()]
        if candidates:
            return max(candidates, key=lambda item: item.stat().st_mtime)
        discovered = shutil.which("codex.exe") or shutil.which("codex")
        return Path(discovered) if discovered else None

    def _reader_loop(self) -> None:
        process = self.process
        if process is None or process.stdout is None:
            return
        try:
            for line in process.stdout:
                try:
                    message = json.loads(line)
                except (json.JSONDecodeError, TypeError):
                    continue
                response_id = message.get("id")
                if not isinstance(response_id, int):
                    continue
                with self._lock:
                    target = self._pending.get(response_id)
                if target is not None:
                    target.put(message)
        finally:
            with self._lock:
                pending = list(self._pending.values())
            for target in pending:
                target.put({"error": {"message": "Codex app-server stopped"}})

    def _send_request(
        self,
        method: str,
        params: dict[str, Any] | None = None,
        timeout: float = 8.0,
    ) -> dict[str, Any]:
        process = self.process
        if process is None or process.stdin is None or process.poll() is not None:
            raise RuntimeError("Codex app-server is not running")
        with self._lock:
            self._next_id += 1
            request_id = self._next_id
            response_queue: queue.Queue[dict[str, Any]] = queue.Queue(maxsize=1)
            self._pending[request_id] = response_queue
        request: dict[str, Any] = {"id": request_id, "method": method}
        if params is not None:
            request["params"] = params
        try:
            process.stdin.write(json.dumps(request, ensure_ascii=False) + "\n")
            process.stdin.flush()
            response = response_queue.get(timeout=timeout)
        except (OSError, queue.Empty) as error:
            raise RuntimeError(f"Codex app-server request failed: {method}") from error
        finally:
            with self._lock:
                self._pending.pop(request_id, None)
        if "error" in response:
            message = response.get("error", {}).get("message", "unknown app-server error")
            raise RuntimeError(str(message))
        result = response.get("result")
        if not isinstance(result, dict):
            raise RuntimeError(f"Codex app-server returned no result for {method}")
        return result

    def _start(self) -> None:
        executable = self._find_executable()
        if executable is None:
            raise RuntimeError("Codex executable was not found")
        self.close()
        environment = os.environ.copy()
        environment["CODEX_HOME"] = str(self.codex_dir)
        self.process = subprocess.Popen(
            [str(executable), "app-server", "--stdio"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            encoding="utf-8",
            errors="replace",
            bufsize=1,
            env=environment,
            creationflags=0x08000000 if os.name == "nt" else 0,
        )
        self._reader_thread = threading.Thread(target=self._reader_loop, daemon=True)
        self._reader_thread.start()
        self._send_request(
            "initialize",
            {
                "clientInfo": {"name": "codex-usage-bar", "version": "2"},
                "capabilities": {"experimentalApi": False},
            },
        )

    def read_rate_limits(self) -> dict[str, Any]:
        for attempt in range(2):
            try:
                if self.process is None or self.process.poll() is not None:
                    self._start()
                return self._send_request("account/rateLimits/read")
            except RuntimeError:
                self.close()
                if attempt:
                    raise
        raise RuntimeError("Codex app-server is unavailable")

    def close(self) -> None:
        process, self.process = self.process, None
        reader_thread, self._reader_thread = self._reader_thread, None
        if process is None:
            return
        try:
            if process.stdin is not None:
                process.stdin.close()
            process.terminate()
            process.wait(timeout=1)
        except (OSError, subprocess.SubprocessError):
            try:
                process.kill()
            except OSError:
                pass
        if reader_thread is not None and reader_thread is not threading.current_thread():
            reader_thread.join(timeout=1)


class CodexUsageReader:
    def __init__(self, codex_dir: Path | None = None) -> None:
        self.codex_dir = codex_dir or Path.home() / ".codex"
        self.state_db = self.codex_dir / "state_5.sqlite"
        if sys.platform == "darwin":
            self.cache_dir = Path.home() / "Library" / "Application Support" / "CodexUsageBar"
        else:
            self.cache_dir = Path(os.environ.get("LOCALAPPDATA", Path.home())) / "CodexUsageBar"
        # Version 2 starts a clean history. The old journal-derived file contains
        # model-bucket collisions and remains untouched for rollback/audit.
        self.cache_file = self.cache_dir / "history_v2.json"
        self._samples = self._load_history()
        self._last_context: ActiveCodexContext | None = None
        self.context_reader = ActiveCodexContextReader()
        self.app_server = CodexAppServerClient(self.codex_dir)

    def _load_history(self) -> list[RateSample]:
        try:
            raw = json.loads(self.cache_file.read_text(encoding="utf-8"))
            return compact_samples(
                RateSample(
                    timestamp=float(item["timestamp"]),
                    used_percent=float(item["used_percent"]),
                    resets_at=int(item["resets_at"]),
                    window_minutes=int(item.get("window_minutes", 0)),
                    plan_type=str(item.get("plan_type", "")),
                    limit_name=str(item.get("limit_name", "")),
                    limit_id=str(item.get("limit_id", "codex")),
                )
                for item in raw
            )
        except (OSError, ValueError, TypeError, KeyError):
            return []

    def _save_history(self) -> None:
        try:
            self.cache_dir.mkdir(parents=True, exist_ok=True)
            payload = [asdict(item) for item in compact_samples(self._samples)]
            temp = self.cache_file.with_suffix(".tmp")
            temp.write_text(json.dumps(payload, ensure_ascii=False), encoding="utf-8")
            temp.replace(self.cache_file)
        except OSError:
            pass

    def _latest_thread_context(self) -> ActiveCodexContext | None:
        """Fallback when Desktop accessibility is temporarily unavailable."""

        if not self.state_db.is_file():
            return None
        uri = f"{self.state_db.as_uri()}?mode=ro"
        try:
            with sqlite3.connect(uri, uri=True, timeout=0.25) as connection:
                row = connection.execute(
                    """
                    SELECT COALESCE(model, ''), COALESCE(reasoning_effort, ''),
                           COALESCE(updated_at_ms, 0)
                    FROM threads
                    WHERE COALESCE(archived, 0) = 0
                      AND COALESCE(thread_source, '') = 'user'
                    ORDER BY COALESCE(updated_at_ms, 0) DESC
                    LIMIT 1
                    """
                ).fetchone()
        except sqlite3.Error:
            return None
        if not row:
            return None
        return ActiveCodexContext(
            model=str(row[0]),
            reasoning_effort=str(row[1]),
            observed_at=float(row[2]) / 1000 if row[2] else time.time(),
        )

    def rate_limits_with_context(
        self,
    ) -> tuple[dict[str, Any], ActiveCodexContext | None]:
        context = self.context_reader.read()
        if context is not None:
            self._last_context = context
        else:
            context = self._last_context or self._latest_thread_context()
        return self.app_server.read_rate_limits(), context

    def snapshot(self) -> UsageSnapshot | None:
        response, context = self.rate_limits_with_context()
        model = context.model if context else ""
        effort = context.reasoning_effort if context else ""

        selected = select_rate_limit_snapshot(response, model)
        if selected is None:
            return None
        limit_id, limits = selected
        primary = limits.get("primary")
        if not isinstance(primary, dict):
            return None
        used = primary.get("usedPercent")
        resets_at = primary.get("resetsAt")
        if not isinstance(used, (int, float)) or not isinstance(resets_at, int):
            return None
        window = primary.get("windowDurationMins")
        now = time.time()
        current = RateSample(
            timestamp=now,
            used_percent=max(0.0, min(100.0, float(used))),
            resets_at=resets_at,
            window_minutes=int(window) if isinstance(window, int) else 0,
            plan_type=str(limits.get("planType") or ""),
            limit_name=str(limits.get("limitName") or ""),
            limit_id=limit_id,
        )

        previous = [
            item
            for item in self._samples
            if item.limit_id == current.limit_id and item.resets_at == current.resets_at
        ]
        last = max(previous, key=lambda item: item.timestamp) if previous else None
        if last is not None and current.used_percent < last.used_percent:
            current = RateSample(
                timestamp=now,
                used_percent=last.used_percent,
                resets_at=last.resets_at,
                window_minutes=last.window_minutes,
                plan_type=last.plan_type,
                limit_name=last.limit_name,
                limit_id=last.limit_id,
            )
        if last is None or current.used_percent != last.used_percent:
            self._samples = compact_samples([*self._samples, current])
            self._save_history()

        trend_samples = [
            item
            for item in self._samples
            if item.limit_id == current.limit_id
        ]
        predicted, horizon = estimate_exhaustion([*trend_samples, current], current)
        carryover = False
        if predicted is None:
            predicted, horizon = estimate_carryover_exhaustion(trend_samples, current)
            carryover = predicted is not None
        return UsageSnapshot(
            used_percent=current.used_percent,
            remaining_percent=max(0.0, 100.0 - current.used_percent),
            resets_at=current.resets_at,
            window_minutes=current.window_minutes,
            plan_type=current.plan_type,
            model=model,
            reasoning_effort=effort,
            observed_at=now,
            predicted_exhaustion_at=predicted,
            forecast_window_hours=horizon,
            forecast_is_carryover=carryover,
        )

    def close(self) -> None:
        self.app_server.close()


def russian_date(timestamp: float) -> str:
    months = (
        "янв",
        "фев",
        "мар",
        "апр",
        "мая",
        "июн",
        "июл",
        "авг",
        "сен",
        "окт",
        "ноя",
        "дек",
    )
    value = datetime.fromtimestamp(timestamp)
    return f"{value.day} {months[value.month - 1]}, {value:%H:%M}"


def short_model(value: str) -> str:
    normalized = value.lower()
    if "spark" in normalized:
        return "SPARK"
    if "sol" in normalized:
        return "SOL"
    if "terra" in normalized:
        return "TERRA"
    if "luna" in normalized:
        return "LUNA"
    return value.replace("gpt-", "").upper() or "CODEX"


def duration_hours_minutes(seconds: float) -> str:
    total_minutes = max(0, int(round(seconds / 60)))
    hours, minutes = divmod(total_minutes, 60)
    if hours:
        return f"{hours} ч {minutes:02d} мин"
    return f"{minutes} мин"


def format_snapshot(snapshot: UsageSnapshot) -> tuple[str, str, str, str]:
    model = short_model(snapshot.model)
    effort = snapshot.reasoning_effort.upper()
    model_text = f"{model} · {effort}" if effort else model
    remaining = f"{snapshot.remaining_percent:.0f}% осталось"
    reset = f"сброс {russian_date(snapshot.resets_at)}"
    predicted = snapshot.predicted_exhaustion_at
    if predicted is None:
        forecast = "прогноз собирается"
    elif predicted >= snapshot.resets_at:
        forecast = "хватит до сброса"
    else:
        prefix = "≈ " if snapshot.forecast_is_carryover else ""
        forecast = f"хватит {prefix}{duration_hours_minutes(predicted - time.time())}"
    return model_text, remaining, reset, forecast


if __name__ == "__main__":
    current = CodexUsageReader().snapshot()
    if current is None:
        raise SystemExit("Данные лимита пока не найдены")
    print(" · ".join(format_snapshot(current)))
