"""Self-tests for the product-health report of recent merges."""

from __future__ import annotations

from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import product_health  # noqa: E402


def _record(sha: str, subject: str, date: str, files: list[str]) -> str:
    return "\x1e" + sha + "\x1f" + subject + "\x1f" + date + "\n" + "\n".join(files) + "\n"


class ProductHealthTest(unittest.TestCase):
    def test_parse_log_reads_commit_subject_date_and_files(self) -> None:
        commits = product_health.parse_log(_record("abc123", "Fix rollback input", "2026-12-25", ["addons/a.gd", "tests/unit/a.gd"]))
        self.assertEqual(
            commits,
            [{"sha": "abc123", "subject": "Fix rollback input", "date": "2026-12-25", "files": ["addons/a.gd", "tests/unit/a.gd"]}],
        )

    def test_all_verification_marks_replan(self) -> None:
        commits = product_health.parse_log(
            _record("a", "Audit source", "2026-12-24", ["docs/reference/INVENTORY.md", "tests/unit/example.gd"])
            + _record("b", "Extend evidence", "2026-12-25", ["scripts/oracle/launch.py", ".llm/retrospectives/x.md"])
        )
        report = product_health.summarize(commits)
        self.assertEqual(report["health"], "replan")
        self.assertEqual(report["runtime_changes"], 0)
        self.assertEqual(report["user_visible_changes"], 0)
        self.assertEqual(report["verification_only_changes"], 2)
        self.assertTrue(all(commit["verification_only"] for commit in report["commits"]))

    def test_runtime_change_marks_ok(self) -> None:
        commits = product_health.parse_log(_record("a", "Fix relay fallback", "2026-12-25", ["addons/fortress_rollback/transport/signalfish_fallback.gd"]))
        report = product_health.summarize(commits)
        self.assertEqual(report["health"], "ok")
        self.assertEqual(report["runtime_changes"], 1)
        self.assertEqual(report["user_visible_changes"], 1)
        self.assertEqual(report["verification_only_changes"], 0)

    def test_user_facing_doc_change_marks_ok(self) -> None:
        commits = product_health.parse_log(_record("a", "Document integration", "2026-12-25", ["docs/integration.md"]))
        report = product_health.summarize(commits)
        self.assertEqual(report["health"], "ok")
        self.assertEqual(report["runtime_changes"], 0)
        self.assertEqual(report["user_visible_changes"], 1)
        self.assertEqual(report["verification_only_changes"], 0)

    def test_mixed_commit_with_runtime_counts_as_runtime(self) -> None:
        commits = product_health.parse_log(
            _record("a", "Fix driver and add tests", "2026-12-25", ["addons/fortress_rollback/core/driver.gd", "tests/unit/test_driver.gd"])
        )
        report = product_health.summarize(commits)
        self.assertEqual(report["health"], "ok")
        self.assertEqual(report["runtime_changes"], 1)
        self.assertEqual(report["verification_only_changes"], 0)


if __name__ == "__main__":
    unittest.main()
