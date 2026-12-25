"""Self-tests for the product-health report of recent merges."""

from __future__ import annotations

from contextlib import redirect_stderr
import io
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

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

    def test_malformed_files_and_headers_fail_closed(self) -> None:
        for files in ("addons/fortress_rollback/core/driver.gd", None, [None], [""]):
            with self.subTest(files=files), self.assertRaisesRegex(ValueError, "files"):
                product_health.summarize([{"sha": "a", "subject": "x", "date": "2026-12-25", "files": files}])
        with self.assertRaisesRegex(ValueError, "header"):
            product_health.parse_log("\x1edeadbeef\x1f\x1f2026-12-25\naddons/x.gd\n")
        with self.assertRaisesRegex(ValueError, "header"):
            product_health.parse_log("\x1edeadbeef\x1fsubject\n")

    def test_invalid_utf8_git_output_fails_closed(self) -> None:
        completed = subprocess.CompletedProcess([], 0, stdout=b"\x1eabc\x1fsubject\x1f2026-12-25\naddons/x.gd\n\xff", stderr=b"")
        with mock.patch.object(product_health.subprocess, "run", return_value=completed):
            with self.assertRaisesRegex(ValueError, "UTF-8"):
                product_health.load_commits(Path("."), 1)

    def test_cli_reports_errors_without_traceback(self) -> None:
        stderr = io.StringIO()
        with redirect_stderr(stderr):
            code = product_health.main(["--count", "0"])
        self.assertEqual(code, 1)
        self.assertIn("count must be positive", stderr.getvalue())


class MergeHistoryTest(unittest.TestCase):
    def test_merge_commit_paths_come_from_first_parent(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            repo = Path(temporary)

            def git(*args: str) -> None:
                subprocess.run(["git", "-C", str(repo), *args], check=True, capture_output=True, text=True)

            git("init", "-q")
            git("config", "user.email", "test@example.com")
            git("config", "user.name", "Test")
            (repo / "base.txt").write_text("base\n", encoding="utf-8")
            git("add", "base.txt")
            git("commit", "-q", "-m", "base")
            git("checkout", "-q", "-b", "feature")
            (repo / "addons").mkdir()
            (repo / "addons" / "test.gd").write_text("extends RefCounted\n", encoding="utf-8")
            git("add", "addons/test.gd")
            git("commit", "-q", "-m", "runtime change")
            git("checkout", "-q", "-")
            (repo / "other.txt").write_text("other\n", encoding="utf-8")
            git("add", "other.txt")
            git("commit", "-q", "-m", "main change")
            git("merge", "--no-ff", "-q", "feature", "-m", "merge feature")
            report = product_health.summarize(product_health.load_commits(repo, 1))
            self.assertEqual(report["commits"][0]["subject"], "merge feature")
            self.assertIn("addons/test.gd", report["commits"][0]["files"])
            self.assertEqual(report["health"], "ok")


if __name__ == "__main__":
    unittest.main()
