"""Controls for the hot-path scorecard receipt wrapper."""

from __future__ import annotations

import json
from pathlib import Path
import tempfile
import unittest

import hot_path_scorecard

ROOT = Path(__file__).resolve().parents[2]


def _workload() -> dict:
    return {"p50_us": 12, "p95_us": 14, "p99_us": 15, "checksum": 1}


def _report() -> dict:
    return {
        "engine": "4.7.2-stable (official)",
        "state_bytes": 4096,
        "frames": 400,
        "samples": 15,
        "window": 8,
        "snapshot": _workload(),
        "snapshot_read": _workload(),
        "reports": [
            {"players": players, **{name: _workload() for name in hot_path_scorecard.WORKLOADS}}
            for players in (2, 4, 8)
        ],
    }


def _engine(directory: Path, mode: str) -> Path:
    script = directory / f"fake-benchmark-{mode}"
    invalid = json.dumps(_report()).replace('"reports"', '"wrong"') if mode == "invalid" else json.dumps(_report())
    if mode == "exit":
        body = "print('failed')\nraise SystemExit(1)\n"
    else:
        body = f"print('Godot Engine v4.7.2.stable.official.ed1daf0bf')\nprint({invalid!r})\n"
    script.write_text("#!/usr/bin/env python3\n" + body, encoding="utf-8")
    script.chmod(0o755)
    return script


class HotPathScorecardTest(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)

    def test_valid_benchmark_writes_receipt_and_summary(self) -> None:
        output = self.root / "scorecard.json"
        summary = hot_path_scorecard.run(ROOT, _engine(self.root, "valid"), output=output)
        self.assertTrue(summary["passed"])
        self.assertEqual(summary["engine"], "4.7.2-stable (official)")
        self.assertEqual(summary["workloads"]["8"]["rollback"], 12)
        receipt = json.loads(output.read_text(encoding="utf-8"))
        self.assertTrue(receipt["passed"])
        self.assertEqual(receipt["report"]["samples"], 15)

    def test_invalid_report_fails_closed(self) -> None:
        with self.assertRaisesRegex(ValueError, "missing required keys"):
            hot_path_scorecard.run(ROOT, _engine(self.root, "invalid"))

    def test_nonzero_exit_fails_closed(self) -> None:
        with self.assertRaisesRegex(ValueError, "failed"):
            hot_path_scorecard.run(ROOT, _engine(self.root, "exit"))

    def test_failure_supersedes_prior_success_receipt(self) -> None:
        output = self.root / "scorecard.json"
        output.write_text(json.dumps({"passed": True}) + "\n", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "missing required keys"):
            hot_path_scorecard.run(ROOT, _engine(self.root, "invalid"), output=output)
        receipt = json.loads(output.read_text(encoding="utf-8"))
        self.assertFalse(receipt["passed"])
        self.assertIn("missing required keys", receipt["failure"])


if __name__ == "__main__":
    unittest.main()
