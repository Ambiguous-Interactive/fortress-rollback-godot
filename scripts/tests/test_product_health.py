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


def _git(repo: Path, *args: str) -> str:
    return subprocess.run(
        ["git", "-C", str(repo), *args], check=True, capture_output=True, text=True
    ).stdout


class ProductHealthTest(unittest.TestCase):
    def test_parse_log_reads_commit_subject_date_and_files(self) -> None:
        commits = product_health.parse_log(_record("abc123", "Fix rollback input", "2026-12-25", ["addons/a.gd", "tests/unit/a.gd"]))
        self.assertEqual(
            commits,
            [{"sha": "abc123", "subject": "Fix rollback input", "date": "2026-12-25", "files": ["addons/a.gd", "tests/unit/a.gd"]}],
        )

    def test_parse_log_keeps_unicode_line_separator_in_subject(self) -> None:
        commits = product_health.parse_log(_record("abc", "Fix\u2028subject", "2026-12-25", ["addons/a.gd"]))
        self.assertEqual(commits[0]["subject"], "Fix\u2028subject")
        self.assertEqual(commits[0]["files"], ["addons/a.gd"])

    def test_decode_git_path_handles_quotes_and_octal(self) -> None:
        self.assertEqual(product_health._decode_git_path(r'"addons/caf\303\251.gd"'), "addons/café.gd")
        self.assertEqual(product_health._decode_git_path(r'"addons/a\tb.gd"'), "addons/a\tb.gd")
        self.assertEqual(product_health._decode_git_path("addons/plain.gd"), "addons/plain.gd")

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

    def test_verification_script_change_is_not_user_visible(self) -> None:
        commits = product_health.parse_log(
            _record("a", "Refine tooling", "2026-12-25", ["scripts/reference/onboarding_smoke.py", "scripts/benchmark_session_hot_path.gd"])
        )
        report = product_health.summarize(commits)
        self.assertEqual(report["health"], "replan")
        self.assertEqual(report["user_visible_changes"], 0)
        self.assertEqual(report["verification_only_changes"], 1)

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

    def test_newest_five_verification_only_marks_replan(self) -> None:
        records = [
            _record(f"v{index}", "Audit source", "2026-12-25", ["docs/oracle.md"])
            for index in range(5)
        ]
        records.append(_record("runtime", "Fix driver", "2026-12-24", ["addons/fortress_rollback/core/driver.gd"]))
        commit_text = "".join(records) + _record("old", "Old audit", "2026-12-23", ["docs/oracle.md"])
        report = product_health.summarize(product_health.parse_log(commit_text))
        self.assertEqual(report["health"], "replan")
        self.assertEqual(report["newest_five_user_visible_changes"], 0)
        self.assertGreater(report["user_visible_changes"], 0)
        self.assertIn("newest five", report["reason"])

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
                product_health.load_commits(Path("."), 1, "origin/main")

    def test_cli_reports_errors_without_traceback(self) -> None:
        for args, message in (
            (["--count", "0"], "count must be positive"),
            (["--count", "1", "--ref", "missing-ref"], "bad revision"),
        ):
            with self.subTest(args=args):
                stderr = io.StringIO()
                with redirect_stderr(stderr):
                    code = product_health.main(args)
                self.assertEqual(code, 1)
                self.assertIn(message, stderr.getvalue())


class MergeHistoryTest(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.repo = Path(self.temporary.name)
        _git(self.repo, "init", "-q")
        _git(self.repo, "config", "user.email", "test@example.com")
        _git(self.repo, "config", "user.name", "Test")

    def _commit(self, *paths: str) -> None:
        _git(self.repo, "add", "-A")
        _git(self.repo, "commit", "-q", "-m", "commit " + ",".join(paths))

    def test_merge_commit_paths_come_from_first_parent(self) -> None:
        repo = self.repo
        (repo / "base.txt").write_text("base\n", encoding="utf-8")
        self._commit("base.txt")
        _git(repo, "checkout", "-q", "-b", "feature")
        (repo / "addons").mkdir()
        (repo / "addons" / "test.gd").write_text("extends RefCounted\n", encoding="utf-8")
        (repo / "addons" / "café.gd").write_text("extends RefCounted\n", encoding="utf-8")
        self._commit("addons/test.gd", "addons/café.gd")
        _git(repo, "checkout", "-q", "-")
        (repo / "other.txt").write_text("other\n", encoding="utf-8")
        self._commit("other.txt")
        _git(repo, "merge", "--no-ff", "-q", "feature", "-m", "merge feature")
        _git(repo, "update-ref", "refs/remotes/origin/main", "HEAD")
        (repo / "unmerged.txt").write_text("unmerged\n", encoding="utf-8")
        _git(repo, "checkout", "-q", "-b", "work")
        (repo / "addons" / "branch.gd").write_text("extends RefCounted\n", encoding="utf-8")
        self._commit("addons/branch.gd")
        report = product_health.summarize(product_health.load_commits(repo, 1))
        self.assertEqual(report["commits"][0]["subject"], "merge feature")
        self.assertIn("addons/test.gd", report["commits"][0]["files"])
        self.assertIn("addons/café.gd", report["commits"][0]["files"])
        self.assertNotIn("addons/branch.gd", report["commits"][0]["files"])
        self.assertEqual(report["health"], "ok")

    def test_unmerged_feature_change_is_not_counted_as_main_progress(self) -> None:
        repo = self.repo
        (repo / "base.txt").write_text("base\n", encoding="utf-8")
        self._commit("base.txt")
        _git(repo, "update-ref", "refs/remotes/origin/main", "HEAD")
        _git(repo, "checkout", "-q", "-b", "feature")
        (repo / "addons").mkdir()
        (repo / "addons" / "branch.gd").write_text("extends RefCounted\n", encoding="utf-8")
        self._commit("addons/branch.gd")
        report = product_health.summarize(product_health.load_commits(repo, 1))
        self.assertEqual(report["commits"][0]["files"], ["base.txt"])
        self.assertEqual(report["health"], "replan")

    def test_side_branch_commits_are_not_counted_as_separate_merges(self) -> None:
        repo = self.repo
        main = _git(repo, "branch", "--show-current").strip()
        (repo / "base.txt").write_text("base\n", encoding="utf-8")
        self._commit("base.txt")
        _git(repo, "checkout", "-q", "-b", "feature")
        (repo / "addons").mkdir()
        (repo / "addons" / "runtime.gd").write_text("extends RefCounted\n", encoding="utf-8")
        self._commit("addons/runtime.gd")
        (repo / "addons" / "runtime.gd").unlink()
        self._commit("remove runtime")
        (repo / "tests").mkdir()
        (repo / "tests" / "new.gd").write_text("extends RefCounted\n", encoding="utf-8")
        self._commit("tests/new.gd")
        _git(repo, "checkout", "-q", main)
        _git(repo, "merge", "--no-ff", "-q", "feature", "-m", "merge feature")
        _git(repo, "update-ref", "refs/remotes/origin/main", "HEAD")
        report = product_health.summarize(product_health.load_commits(repo, 1))
        self.assertEqual(report["commits"][0]["files"], ["tests/new.gd"])
        self.assertEqual(report["runtime_changes"], 0)
        self.assertEqual(report["health"], "replan")

    def test_rename_out_of_addon_lists_the_deleted_runtime_file(self) -> None:
        repo = self.repo
        (repo / "addons").mkdir()
        (repo / "addons" / "driver.gd").write_text("extends RefCounted\n", encoding="utf-8")
        self._commit("addons/driver.gd")
        _git(repo, "update-ref", "refs/remotes/origin/main", "HEAD")
        (repo / "tests" / "fixtures").mkdir(parents=True)
        _git(repo, "mv", "addons/driver.gd", "tests/fixtures/driver.gd")
        self._commit("move driver")
        _git(repo, "update-ref", "refs/remotes/origin/main", "HEAD")
        report = product_health.summarize(product_health.load_commits(repo, 1))
        files = report["commits"][0]["files"]
        self.assertIn("addons/driver.gd", files)
        self.assertIn("tests/fixtures/driver.gd", files)
        self.assertEqual(report["runtime_changes"], 1)
        self.assertEqual(report["health"], "ok")


if __name__ == "__main__":
    unittest.main()
