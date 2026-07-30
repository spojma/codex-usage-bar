"""Collect every Codex account limit exposed by the local app-server."""

from __future__ import annotations

import argparse
import json
import sys
import time
from typing import Any

from usage_data import ActiveCodexContext, CodexUsageReader, short_model


WINDOW_KEYS = ("primary", "secondary")


def _clamp_percent(value: Any) -> float | None:
    if not isinstance(value, (int, float)):
        return None
    return max(0.0, min(100.0, float(value)))


def _window_label(minutes: int, fallback: str) -> str:
    if minutes == 5 * 60:
        return "5 hours"
    if minutes == 24 * 60:
        return "1 day"
    if minutes == 7 * 24 * 60:
        return "7 days"
    if 28 * 24 * 60 <= minutes <= 31 * 24 * 60:
        return "1 month"
    if minutes and minutes % (24 * 60) == 0:
        return f"{minutes // (24 * 60)} days"
    if minutes and minutes % 60 == 0:
        return f"{minutes // 60} hours"
    if minutes:
        return f"{minutes} minutes"
    return fallback


def _window(
    raw: Any,
    fallback_label: str,
    bucket_name: str = "",
    include_bucket_name: bool = False,
) -> dict[str, Any] | None:
    if not isinstance(raw, dict):
        return None
    used = _clamp_percent(raw.get("usedPercent"))
    resets_at = raw.get("resetsAt")
    if used is None:
        return None
    minutes = raw.get("windowDurationMins")
    minutes = int(minutes) if isinstance(minutes, int) else 0
    label = _window_label(minutes, fallback_label)
    if include_bucket_name and bucket_name:
        label = f"{bucket_name} · {label}"
    return {
        "label": label,
        "usedPercent": used,
        "remainingPercent": max(0.0, 100.0 - used),
        "resetsAt": float(resets_at) if isinstance(resets_at, (int, float)) else None,
        "windowMinutes": minutes,
    }


def _bucket_display_name(limit_id: str, bucket: dict[str, Any]) -> str:
    name = str(bucket.get("limitName") or "").strip()
    if name:
        return name
    normalized = limit_id.replace("_", " ").replace("-", " ").strip()
    if normalized.casefold() in {"", "codex", "default"}:
        return ""
    return normalized.title()


def parse_codex_rate_limits(
    response: dict[str, Any],
    context: ActiveCodexContext | None = None,
) -> dict[str, Any]:
    """Flatten every app-server bucket/window into rows for the menu UI."""

    raw_buckets = response.get("rateLimitsByLimitId")
    buckets: list[tuple[str, dict[str, Any]]] = []
    if isinstance(raw_buckets, dict):
        buckets = [
            (str(limit_id), bucket)
            for limit_id, bucket in raw_buckets.items()
            if isinstance(bucket, dict)
        ]
    legacy = response.get("rateLimits")
    if not buckets and isinstance(legacy, dict):
        buckets = [(str(legacy.get("limitId") or "codex"), legacy)]

    include_bucket_name = len(buckets) > 1
    limits: list[dict[str, Any]] = []
    seen: set[tuple[str, int, float | None]] = set()
    for limit_id, bucket in buckets:
        bucket_name = _bucket_display_name(limit_id, bucket)
        window_keys = list(WINDOW_KEYS)
        window_keys.extend(
            key
            for key, value in bucket.items()
            if key not in window_keys
            and isinstance(value, dict)
            and "usedPercent" in value
        )
        for key in window_keys:
            item = _window(
                bucket.get(key),
                fallback_label=key.replace("_", " ").title(),
                bucket_name=bucket_name,
                include_bucket_name=include_bucket_name,
            )
            if item is None:
                continue
            fingerprint = (
                item["label"],
                item["windowMinutes"],
                item["resetsAt"],
            )
            if fingerprint in seen:
                continue
            seen.add(fingerprint)
            limits.append(item)

    if not limits:
        raise ValueError("Codex has not returned any limits yet")
    limits.sort(key=lambda item: (item["windowMinutes"] or 10**9, item["label"]))

    model = short_model(context.model) if context else "CODEX"
    effort = context.reasoning_effort.upper() if context else ""
    subtitle = f"{model} · {effort}" if effort else model
    return {
        "id": "codex",
        "name": "Codex",
        "status": "ok",
        "subtitle": subtitle,
        "detail": f"Available limits: {len(limits)}",
        "limits": limits,
        "stale": False,
    }


def codex_agent_snapshot() -> dict[str, Any]:
    reader = CodexUsageReader()
    try:
        response, context = reader.rate_limits_with_context()
        return parse_codex_rate_limits(response, context)
    finally:
        reader.close()


def combined_snapshot() -> dict[str, Any]:
    try:
        agent = codex_agent_snapshot()
    except (RuntimeError, ValueError) as error:
        agent = {
            "id": "codex",
            "name": "Codex",
            "status": "error",
            "subtitle": str(error),
            "limits": [],
            "stale": False,
        }
    return {"updatedAt": time.time(), "agents": [agent]}


def main() -> int:
    parser = argparse.ArgumentParser(description="All Codex usage limits")
    parser.add_argument("--json", action="store_true", help="print JSON for the menu app")
    args = parser.parse_args()
    payload = combined_snapshot()
    if args.json:
        print(json.dumps(payload, ensure_ascii=False))
    else:
        agent = payload["agents"][0]
        if agent["status"] != "ok":
            print(f"Codex: {agent['subtitle']}")
        else:
            values = ", ".join(
                f"{item['label']}: {item['usedPercent']:.0f}% used"
                for item in agent["limits"]
            )
            print(f"Codex: {values}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
