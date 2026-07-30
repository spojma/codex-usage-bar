from __future__ import annotations

import unittest

from agent_limits import parse_codex_rate_limits
from usage_data import ActiveCodexContext


class CodexPayloadTests(unittest.TestCase):
    def test_parses_every_standard_window(self) -> None:
        agent = parse_codex_rate_limits(
            {
                "rateLimitsByLimitId": {
                    "codex": {
                        "primary": {
                            "usedPercent": 20,
                            "windowDurationMins": 300,
                            "resetsAt": 1000,
                        },
                        "secondary": {
                            "usedPercent": 40,
                            "windowDurationMins": 10080,
                            "resetsAt": 2000,
                        },
                    }
                }
            },
            ActiveCodexContext(model="gpt-5.6-sol", reasoning_effort="high"),
        )

        self.assertEqual(agent["subtitle"], "SOL · HIGH")
        self.assertEqual(
            [item["label"] for item in agent["limits"]],
            ["5 hours", "7 days"],
        )
        self.assertEqual(agent["limits"][0]["remainingPercent"], 80)
        self.assertEqual(agent["limits"][1]["remainingPercent"], 60)

    def test_parses_dynamic_daily_and_monthly_windows(self) -> None:
        agent = parse_codex_rate_limits(
            {
                "rateLimitsByLimitId": {
                    "codex": {
                        "daily": {
                            "usedPercent": 5,
                            "windowDurationMins": 1440,
                            "resetsAt": 1000,
                        },
                        "monthly": {
                            "usedPercent": 25,
                            "windowDurationMins": 43200,
                            "resetsAt": 2000,
                        },
                    }
                }
            }
        )

        self.assertEqual(
            [item["label"] for item in agent["limits"]],
            ["1 day", "1 month"],
        )

    def test_prefixes_names_when_server_returns_multiple_buckets(self) -> None:
        agent = parse_codex_rate_limits(
            {
                "rateLimitsByLimitId": {
                    "codex": {
                        "limitName": "Codex",
                        "primary": {
                            "usedPercent": 10,
                            "windowDurationMins": 300,
                            "resetsAt": 1000,
                        },
                    },
                    "spark": {
                        "limitName": "Spark",
                        "primary": {
                            "usedPercent": 30,
                            "windowDurationMins": 300,
                            "resetsAt": 1000,
                        },
                    },
                }
            }
        )

        self.assertEqual(
            [item["label"] for item in agent["limits"]],
            ["Codex · 5 hours", "Spark · 5 hours"],
        )

    def test_clamps_percentages(self) -> None:
        agent = parse_codex_rate_limits(
            {
                "rateLimits": {
                    "primary": {
                        "usedPercent": 140,
                        "windowDurationMins": 10080,
                        "resetsAt": 1000,
                    }
                }
            }
        )
        self.assertEqual(agent["limits"][0]["usedPercent"], 100)
        self.assertEqual(agent["limits"][0]["remainingPercent"], 0)

    def test_rejects_empty_payload(self) -> None:
        with self.assertRaises(ValueError):
            parse_codex_rate_limits({})


if __name__ == "__main__":
    unittest.main()
