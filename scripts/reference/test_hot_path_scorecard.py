"""Controls for the hot-path scorecard receipt wrapper."""

from __future__ import annotations

import copy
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


def _engine(directory: Path, report: object, stderr: str = "", error: str = "") -> Path:
    script = directory / f"fake-benchmark-{abs(hash((json.dumps(report, sort_keys=True), stderr, error)))}"
    script.write_text(
        "#!/usr/bin/env python3\n"
        "import sys\n"
        "args = sys.argv[1:]\n"
        "if '--script' not in args or args[args.index('--script') + 1] != 'res://scripts/benchmark_session_hot_path.gd':\n"
        "    print('ERROR: benchmark script is not rooted in the checkout')\n"
        "    raise SystemExit(2)\n"
        f"if {error!r}: print({error!r}, file=sys.stderr)\n"
        "print('Godot Engine v4.7.2.stable.official.ed1daf0bf')\n"
        f"print({json.dumps(report)!r})\n"
        f"if {stderr!r}: print({stderr!r}, file=sys.stderr)\n",
        encoding="utf-8",
    )
    script.chmod(0o755)
    return script


def _failing_engine(directory: Path) -> Path:
    script = directory / "fake-benchmark-exit"
    script.write_text("#!/usr/bin/env python3\nprint('failed')\nraise SystemExit(1)\n", encoding="utf-8")
    script.chmod(0o755)
    return script


class HotPathScorecardTest(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)

    def test_valid_benchmark_writes_receipt_and_summary(self) -> None:
        output = self.root / "scorecard.json"
        summary = hot_path_scorecard.run(ROOT, _engine(self.root, _report()), output=output)
        self.assertTrue(summary["passed"])
        self.assertEqual(summary["engine"], "4.7.2-stable (official)")
        self.assertEqual(summary["snapshot"]["p95_us"], 14)
        self.assertEqual(summary["snapshot"]["checksum"], 1)
        self.assertEqual(summary["workloads"]["8"]["rollback"], {"p50_us": 12, "p95_us": 14, "p99_us": 15, "checksum": 1})
        receipt = json.loads(output.read_text(encoding="utf-8"))
        self.assertTrue(receipt["passed"])
        self.assertEqual(receipt["report"]["samples"], 15)

    def test_missing_p95_fails_closed(self) -> None:
        report = _report()
        del report["snapshot"]["p95_us"]
        with self.assertRaisesRegex(ValueError, "p95_us"):
            hot_path_scorecard.parse_report(json.dumps(report))

    def test_boolean_or_nonpositive_metric_fails_closed(self) -> None:
        for value in (True, 0, -1, 1.5):
            report = copy.deepcopy(_report())
            report["reports"][2]["rollback"]["p50_us"] = value
            with self.subTest(value=value), self.assertRaisesRegex(ValueError, "p50_us"):
                hot_path_scorecard.parse_report(json.dumps(report))

    def test_missing_checksum_fails_closed(self) -> None:
        report = _report()
        del report["snapshot_read"]["checksum"]
        with self.assertRaisesRegex(ValueError, "checksum"):
            hot_path_scorecard.parse_report(json.dumps(report))

    def test_invalid_checksum_fails_closed(self) -> None:
        for value in (True, -1, 1.5):
            report = copy.deepcopy(_report())
            report["reports"][0]["steady"]["checksum"] = value
            with self.subTest(value=value), self.assertRaisesRegex(ValueError, "checksum"):
                hot_path_scorecard.parse_report(json.dumps(report))
        report = copy.deepcopy(_report())
        report["reports"][0]["steady"]["checksum"] = 0
        self.assertEqual(hot_path_scorecard.parse_report(json.dumps(report))["reports"][0]["steady"]["checksum"], 0)

    def test_unordered_percentiles_fail_closed(self) -> None:
        for entry in ("snapshot", "snapshot_read"):
            report = copy.deepcopy(_report())
            report[entry].update({"p50_us": 15, "p95_us": 14, "p99_us": 12})
            with self.subTest(entry=entry), self.assertRaisesRegex(ValueError, "unordered percentiles"):
                hot_path_scorecard.parse_report(json.dumps(report))

    def test_invalid_workload_settings_fail_closed(self) -> None:
        for key in ("state_bytes", "frames", "samples", "window"):
            for value in (0, None, True):
                report = copy.deepcopy(_report())
                report[key] = value
                with self.subTest(key=key, value=value), self.assertRaisesRegex(ValueError, key):
                    hot_path_scorecard.parse_report(json.dumps(report))

    def test_stderr_warning_does_not_corrupt_report(self) -> None:
        output = self.root / "warning.json"
        summary = hot_path_scorecard.run(
            ROOT, _engine(self.root, _report(), stderr="Godot warning: running as root"), output=output
        )
        self.assertTrue(summary["passed"])
        receipt = json.loads(output.read_text(encoding="utf-8"))
        self.assertEqual(receipt["engine_stderr"], "Godot warning: running as root")
        self.assertTrue(receipt["report"]["reports"])

    def test_engine_script_error_fails_closed(self) -> None:
        with self.assertRaisesRegex(ValueError, "engine error"):
            hot_path_scorecard.run(ROOT, _engine(self.root, _report(), error="SCRIPT ERROR: synthetic failure"))

    def test_ordinary_engine_error_fails_closed(self) -> None:
        with self.assertRaisesRegex(ValueError, "engine error"):
            hot_path_scorecard.run(ROOT, _engine(self.root, _report(), error="ERROR: synthetic runtime failure"))

    def test_invalid_report_fails_closed(self) -> None:
        report = _report()
        report["reports"] = report["reports"][:2]
        output = self.root / "invalid.json"
        with self.assertRaisesRegex(ValueError, "2, 4 and 8"):
            hot_path_scorecard.run(ROOT, _engine(self.root, report), output=output)
        self.assertFalse(json.loads(output.read_text(encoding="utf-8"))["passed"])

    def test_nonzero_exit_fails_closed(self) -> None:
        with self.assertRaisesRegex(ValueError, "failed"):
            hot_path_scorecard.run(ROOT, _failing_engine(self.root))

    def test_failure_supersedes_prior_success_receipt(self) -> None:
        output = self.root / "scorecard.json"
        output.write_text(json.dumps({"passed": True}) + "\n", encoding="utf-8")
        report = _report()
        del report["snapshot"]["p95_us"]
        with self.assertRaisesRegex(ValueError, "p95_us"):
            hot_path_scorecard.run(ROOT, _engine(self.root, report), output=output)
        receipt = json.loads(output.read_text(encoding="utf-8"))
        self.assertFalse(receipt["passed"])
        self.assertIn("p95_us", receipt["failure"])


if __name__ == "__main__":
    unittest.main()
