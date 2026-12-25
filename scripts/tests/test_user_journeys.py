"""Self-tests for the developer journey scorecard validator."""

from __future__ import annotations

from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import check_user_journeys  # noqa: E402

REPO = Path(__file__).resolve().parents[2]


class JourneyScorecardTest(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        (self.root / "tests" / "unit").mkdir(parents=True)
        (self.root / "tests" / "unit" / "example.gd").write_text("extends RefCounted\n", encoding="utf-8")
        (self.root / "scripts").mkdir()
        (self.root / "scripts" / "onboarding_smoke.py").write_text("# smoke\n", encoding="utf-8")
        (self.root / "docs").mkdir()
        (self.root / "docs" / "guide.md").write_text("# Guide\n", encoding="utf-8")
        (self.root / "Makefile").write_text("demo:\n\t@true\nonboarding-smoke:\n\t@true\n", encoding="utf-8")

    def _rows(self) -> list[tuple[str, str, str, str, str]]:
        return [
            (name, "ready", "`make demo`", "`tests/unit/example.gd`, `scripts/onboarding_smoke.py`", "—")
            if index % 3 else (name, "partial", "`docs/guide.md`", "`tests/unit/example.gd`", "#38")
            for index, name in enumerate(check_user_journeys.REQUIRED_JOURNEYS)
        ]

    def _write(self, rows: list[tuple[str, str, str, str, str]]) -> None:
        lines = [
            "# Developer journeys",
            "",
            "| Journey | Status | Try it | Acceptance evidence | Gap owner |",
            "| --- | --- | --- | --- | --- |",
        ]
        lines.extend("| " + " | ".join(row) + " |" for row in rows)
        (self.root / "docs" / "user-journeys.md").write_text("\n".join(lines) + "\n", encoding="utf-8")

    def test_accepts_complete_scorecard(self) -> None:
        self._write(self._rows())
        self.assertEqual(check_user_journeys.check(self.root), [])

    def test_rejects_missing_required_journey(self) -> None:
        rows = [row for row in self._rows() if row[0] != "Browser online room"]
        self._write(rows)
        errors = check_user_journeys.check(self.root)
        self.assertTrue(any("missing required journey" in error for error in errors), errors)

    def test_rejects_unknown_status(self) -> None:
        rows = self._rows()
        rows[0] = (rows[0][0], "done", rows[0][2], rows[0][3], rows[0][4])
        self._write(rows)
        errors = check_user_journeys.check(self.root)
        self.assertTrue(any("invalid status" in error for error in errors), errors)

    def test_rejects_broken_evidence_path(self) -> None:
        rows = self._rows()
        rows[0] = (rows[0][0], rows[0][1], rows[0][2], "`tests/unit/missing.gd`", rows[0][4])
        self._write(rows)
        errors = check_user_journeys.check(self.root)
        self.assertTrue(any("missing file" in error for error in errors), errors)

    def test_rejects_missing_make_target(self) -> None:
        rows = self._rows()
        rows[0] = (rows[0][0], rows[0][1], "`make missing-target`", rows[0][3], rows[0][4])
        self._write(rows)
        errors = check_user_journeys.check(self.root)
        self.assertTrue(any("missing make target" in error for error in errors), errors)

    def test_ready_journey_requires_test_or_script_evidence(self) -> None:
        rows = self._rows()
        rows[0] = (rows[0][0], "ready", "`docs/guide.md`", "`docs/guide.md`", "—")
        self._write(rows)
        errors = check_user_journeys.check(self.root)
        self.assertTrue(any("requires tests/ or scripts/" in error for error in errors), errors)

    def test_partial_journey_requires_gap_issue(self) -> None:
        rows = self._rows()
        rows[0] = (rows[0][0], "partial", "`docs/guide.md`", "`tests/unit/example.gd`", "—")
        self._write(rows)
        errors = check_user_journeys.check(self.root)
        self.assertTrue(any("requires a gap issue" in error for error in errors), errors)

    def test_rejects_unbackticked_evidence_path(self) -> None:
        rows = self._rows()
        rows[0] = (rows[0][0], rows[0][1], rows[0][2], "tests/unit/missing.gd", rows[0][4])
        self._write(rows)
        errors = check_user_journeys.check(self.root)
        self.assertTrue(any("missing file" in error for error in errors), errors)

    def test_rejects_nonexistent_prefix_with_valid_suffix(self) -> None:
        rows = self._rows()
        rows[0] = (rows[0][0], rows[0][1], rows[0][2], "`missing/tests/unit/example.gd`", rows[0][4])
        self._write(rows)
        errors = check_user_journeys.check(self.root)
        self.assertTrue(any("missing file" in error for error in errors), errors)

    def test_rejects_unbackticked_make_target(self) -> None:
        rows = self._rows()
        rows[0] = (rows[0][0], rows[0][1], "make missing-target", rows[0][3], rows[0][4])
        self._write(rows)
        errors = check_user_journeys.check(self.root)
        self.assertTrue(any("missing make target" in error for error in errors), errors)

    def test_rejects_broken_markdown_link(self) -> None:
        self._write(self._rows())
        with (self.root / "docs" / "user-journeys.md").open("a", encoding="utf-8") as handle:
            handle.write("\nSee [missing](missing.md).\n")
        errors = check_user_journeys.check(self.root)
        self.assertTrue(any("broken link" in error for error in errors), errors)

    def test_rejects_broken_markdown_anchor(self) -> None:
        self._write(self._rows())
        with (self.root / "docs" / "user-journeys.md").open("a", encoding="utf-8") as handle:
            handle.write("\nSee [missing](guide.md#missing-section).\n")
        errors = check_user_journeys.check(self.root)
        self.assertTrue(any("broken anchor" in error for error in errors), errors)

    def test_accepts_existing_markdown_anchor(self) -> None:
        self._write(self._rows())
        with (self.root / "docs" / "user-journeys.md").open("a", encoding="utf-8") as handle:
            handle.write("\nSee [guide](guide.md#guide).\n")
        self.assertEqual(check_user_journeys.check(self.root), [])

    def test_rejects_same_document_broken_anchor(self) -> None:
        self._write(self._rows())
        with (self.root / "docs" / "user-journeys.md").open("a", encoding="utf-8") as handle:
            handle.write("\nSee [missing](#missing).\n")
        errors = check_user_journeys.check(self.root)
        self.assertTrue(any("broken anchor" in error for error in errors), errors)

    def test_markdown_anchors_handle_duplicates_and_fenced_code(self) -> None:
        (self.root / "docs" / "guide.md").write_text(
            "# Guide\n\n```text\n# Hidden\n```\n\n````md\n```\n# FourHidden\n```\n````\n\n# Guide\n",
            encoding="utf-8",
        )
        self._write(self._rows())
        document = self.root / "docs" / "user-journeys.md"
        base = document.read_text(encoding="utf-8")
        document.write_text(base + "\nSee [second](guide.md#guide-1) and [first](guide.md#guide).\n", encoding="utf-8")
        self.assertEqual(check_user_journeys.check(self.root), [])
        for anchor in ("hidden", "fourhidden"):
            with self.subTest(anchor=anchor):
                document.write_text(base + f"\nSee [bad](guide.md#{anchor}).\n", encoding="utf-8")
                errors = check_user_journeys.check(self.root)
                self.assertTrue(any("broken anchor" in error for error in errors), errors)

    def test_ignores_url_paths_and_make_prose(self) -> None:
        rows = self._rows()
        rows[0] = (
            rows[0][0], rows[0][1], "make sure this works",
            "`tests/unit/example.gd`, https://example.invalid/tests/unit/missing.gd", rows[0][4],
        )
        self._write(rows)
        self.assertEqual(check_user_journeys.check(self.root), [])
        rows[0] = (
            rows[0][0], rows[0][1], "make progress and make changes to make work", rows[0][3], rows[0][4],
        )
        self._write(rows)
        self.assertEqual(check_user_journeys.check(self.root), [])

    def test_backticked_make_target_is_not_suppressed_by_prose_words(self) -> None:
        rows = self._rows()
        rows[0] = (rows[0][0], rows[0][1], "`make all`", rows[0][3], rows[0][4])
        self._write(rows)
        errors = check_user_journeys.check(self.root)
        self.assertTrue(any("missing make target all" in error for error in errors), errors)

    def test_rejects_broken_make_command_in_fenced_block(self) -> None:
        self._write(self._rows())
        document = self.root / "docs" / "user-journeys.md"
        with document.open("a", encoding="utf-8") as handle:
            handle.write("\n```sh\nmake onboarding-smkoe\n```\n")
        errors = check_user_journeys.check(self.root)
        self.assertTrue(any("fenced block" in error and "onboarding-smkoe" in error for error in errors), errors)

    def test_rejects_broken_inline_make_command(self) -> None:
        self._write(self._rows())
        with (self.root / "docs" / "user-journeys.md").open("a", encoding="utf-8") as handle:
            handle.write("\nRun `make product-scorcard` to refresh.\n")
        errors = check_user_journeys.check(self.root)
        self.assertTrue(any("inline code" in error and "product-scorcard" in error for error in errors), errors)

    def test_requires_separator_row(self) -> None:
        lines = [
            "# Developer journeys",
            "",
            "| Journey | Status | Try it | Acceptance evidence | Gap owner |",
        ]
        lines.extend("| " + " | ".join(row) + " |" for row in self._rows())
        (self.root / "docs" / "user-journeys.md").write_text("\n".join(lines) + "\n", encoding="utf-8")
        errors = check_user_journeys.check(self.root)
        self.assertTrue(any("separator row" in error for error in errors), errors)

    def test_accepts_relative_markdown_link_in_row(self) -> None:
        rows = self._rows()
        rows[0] = (rows[0][0], rows[0][1], "[Guide](guide.md)", rows[0][3], rows[0][4])
        self._write(rows)
        self.assertEqual(check_user_journeys.check(self.root), [])

    def test_repository_scorecard_is_valid(self) -> None:
        self.assertEqual(check_user_journeys.check(REPO), [])


if __name__ == "__main__":
    unittest.main()
