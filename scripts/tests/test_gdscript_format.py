"""Protect GDScript file selection, the check's exit status and the editor's agreement with the CLI."""

import contextlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import gdscript_format  # noqa: E402
from git_test_environment import fixture_environment  # noqa: E402

# A stand-in formatter. It logs each argument list and fails --check when a file it reads from its
# working directory contains BAD, TWO, ONE or NEVER, or when FAKE_FAIL names the mode. Each format
# pass turns TWO into ONE and ONE into OK, and leaves NEVER alone. Excluded files fail the --stdout
# probe unless FAKE_HANDLES_EXCLUDED is set.
FAKE = """#!/usr/bin/env python3
import json, os, sys
arguments = sys.argv[1:]
files = arguments[arguments.index("--") + 1:]
with open(os.environ["FAKE_LOG"], "a", encoding="utf-8") as log:
    log.write(json.dumps(arguments) + "\\n")
if arguments[0] == "--stdout":
    sys.exit(0 if os.environ.get("FAKE_HANDLES_EXCLUDED") else 1)
if arguments[0] == "--verify-structure":
    for name in files:
        text = open(name, encoding="utf-8").read()
        open(name, "w", encoding="utf-8").write(text.replace("ONE", "OK").replace("TWO", "ONE"))
marks = ("BAD", "TWO", "ONE", "NEVER")
bad = arguments[0] == "--check" and any(mark in open(name, encoding="utf-8").read() for name in files for mark in marks)
sys.exit(1 if bad or arguments[0] in os.environ.get("FAKE_FAIL", "").split(",") else 0)
"""
FILES = ["-v.gd", "a.gd", "nested/b.gd", "new.gd"]


def git(root: Path, *arguments: str) -> None:
    subprocess.run(["git", "-C", str(root), *arguments], check=True, capture_output=True, env=fixture_environment(), timeout=30)


class GDScriptFormatTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        git(self.root, "init", "-q")
        for name in ("-v.gd", "a.gd", "nested/b.gd", "gone.gd", "notes.txt", "ignored/c.gd", ".editorconfig", *gdscript_format.EXCLUDED):
            self.write(name, "extends Node\n")
        self.write(".gitignore", "ignored/\n")
        git(self.root, "add", ".")
        git(self.root, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-qm", "fixture")
        (self.root / "gone.gd").unlink()
        self.write("new.gd", "extends Node\n")
        self.environment = mock.patch.dict(os.environ, fixture_environment(), clear=True)
        self.environment.start()
        self.addCleanup(self.environment.stop)

    def write(self, name: str, text: str) -> None:
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    # Value: protects=the files format and check see; fails_when=new, nested, staged or requested selection drifts or an excluded file leaks; why_new=new tool; seam=none
    def test_selection_covers_new_staged_and_requested_files_and_skips_exclusions(self):
        self.assertEqual(gdscript_format.selected(self.root), FILES)
        self.assertEqual(gdscript_format.selected(self.root, staged=True), [])
        for name in ("a.gd", "nested/b.gd", *gdscript_format.EXCLUDED):
            self.write(name, "extends Node2D\n")
        git(self.root, "add", "a.gd", "nested/b.gd", "new.gd", "gone.gd", *gdscript_format.EXCLUDED)
        (self.root / "nested/b.gd").unlink()
        self.assertEqual(gdscript_format.selected(self.root, staged=True), ["a.gd", "nested/b.gd", "new.gd"])
        requested = [str(self.root / "a.gd"), str(self.root / sorted(gdscript_format.EXCLUDED)[0])]
        self.assertEqual(gdscript_format.selected(self.root, requested=requested), ["a.gd"])
        git(self.root, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-qm", "staged")
        (self.root / "link.gd").symlink_to("a.gd")
        git(self.root, "add", "link.gd")
        git(self.root, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-qm", "link")
        (self.root / "link.gd").unlink()
        self.write("link.gd", "extends Node\n")
        git(self.root, "add", "link.gd")
        self.assertEqual(gdscript_format.selected(self.root, staged=True), ["link.gd"])
        self.write(".editorconfig", "root = true\n")
        git(self.root, "add", ".editorconfig")
        self.assertEqual(gdscript_format.selected(self.root, staged=True), ["-v.gd", "a.gd", "link.gd", "nested/b.gd", "new.gd"])

    def run_main(self, *arguments: str, downloaded: bool = True, **fake_environment: str) -> tuple[int, list[list[str]], str]:
        fake = self.root / "fake-formatter"
        fake.write_text(FAKE, encoding="utf-8")
        fake.chmod(0o755)
        log = self.root / "fake.log"
        log.write_text("", encoding="utf-8")
        stderr = io.StringIO()

        def build(offline: bool = False) -> Path:
            # reference.fetch raises FileNotFoundError on an offline cache miss.
            if offline and not downloaded:
                raise FileNotFoundError("offline cache miss")
            return fake
        with mock.patch.object(gdscript_format, "binary", side_effect=build) as binary, mock.patch.object(gdscript_format, "ROOT", self.root), \
                mock.patch.dict(os.environ, {"FAKE_LOG": str(log), **fake_environment}), contextlib.redirect_stderr(stderr):
            status = gdscript_format.main(list(arguments))
        self.fetched = binary.called
        self.offline = [call.kwargs.get("offline", False) for call in binary.call_args_list]
        return status, [json.loads(line) for line in log.read_text(encoding="utf-8").splitlines()], stderr.getvalue()

    # Value: protects=check exit status and formatter arguments; fails_when=findings or stale exclusions pass, or rules leak; why_new=new tool; seam=fake formatter
    def test_check_fails_on_findings_and_stale_exclusions(self):
        status, calls, _ = self.run_main("check")
        self.assertEqual(status, 0)
        self.assertEqual(calls[:2], [["--check", "--", *FILES], ["lint", "--disable", "private-access", "--", *FILES]])
        self.assertEqual(calls[2:], [["--stdout", "--verify-structure", "--", name] for name in sorted(gdscript_format.EXCLUDED)])
        self.assertEqual(self.run_main("check", str(self.root / "a.gd"))[:2], (0, [["--check", "--", "a.gd"], ["lint", "--disable", "private-access", "--", "a.gd"]]))
        cases = (("lint findings", {"FAKE_FAIL": "lint"}, "make format-gd"), ("unformatted", {"FAKE_FAIL": "--check"}, "make format-gd"),
                 ("stale exclusion", {"FAKE_HANDLES_EXCLUDED": "1"}, "from EXCLUDED"))
        for label, environment, message in cases:
            with self.subTest(label):
                status, _, stderr = self.run_main("check", **environment)
                self.assertEqual(status, 1)
                self.assertIn(message, stderr)
        (self.root / sorted(gdscript_format.EXCLUDED)[0]).unlink()
        status, _, stderr = self.run_main("check")
        self.assertEqual(status, 1)
        self.assertIn(f"remove {sorted(gdscript_format.EXCLUDED)[0]} from EXCLUDED", stderr)

    # Value: protects=the pre-commit check judges what will be committed; fails_when=staged mode reads the working tree; why_new=partial staging is common; seam=fake formatter
    def test_staged_check_reads_the_index_not_the_working_tree(self):
        self.write("notes.txt", "changed\n")
        git(self.root, "add", "notes.txt", "gone.gd")
        self.assertEqual((*self.run_main("check", "--staged")[:2], self.fetched), (0, [], False))
        self.write("a.gd", "BAD\n")
        git(self.root, "add", "a.gd")
        self.write("a.gd", "extends Node2D\n")
        self.assertEqual(self.run_main("check", "--staged")[0], 1)
        git(self.root, "add", "a.gd")
        self.write("a.gd", "BAD\n")
        status, calls, _ = self.run_main("check", "--staged")
        self.assertEqual((status, calls[0]), (0, ["--check", "--", "a.gd"]))

    # Value: protects=no condition is awaited whole; fails_when=`await (` passes in the tree or the index, or strings and comments
    # trip it; why_new=the formatter wrapped an `or` inside an await; seam=fake formatter
    def test_check_rejects_an_awaited_group(self):
        self.write("a.gd", 'func f() -> void:\n\tif not await (\n\t\tg()\n\t\tor h()\n\t):\n\t\treturn\n')
        status, _, stderr = self.run_main("check")
        self.assertEqual(status, 1)
        self.assertIn("a.gd:2: `await (` awaits the whole group", stderr)
        self.write("a.gd", 'func f() -> void:\n\tvar done: bool = await g()  # await (x)\n\tprint("await (x)", """\nawait (\n""")\n')
        self.assertEqual(self.run_main("check")[0], 0)
        # Godot reads a backslash before a newline inside a string as part of the string.
        continued = 'func f() -> void:\n\tprint("one \\\n\tawait (two)")\n\tprint(\'one \\\n\tawait (two)\')\n\tawait (g())\n'
        self.assertEqual(gdscript_format.awaited_groups(continued), [6])
        git(self.root, "add", "a.gd")
        self.write("a.gd", "func f() -> void:\n\tawait (g())\n")
        self.assertEqual(self.run_main("check", "--staged")[0], 0)
        git(self.root, "add", "a.gd")
        self.write("a.gd", "extends Node\n")
        status, _, stderr = self.run_main("check", "--staged")
        self.assertEqual(status, 1)
        self.assertIn("a.gd:2: `await (`", stderr)

    # Value: protects=a commit never needs the network; fails_when=the hook fetches, skips the `await (` scan, or the hooks drop the
    # flag; why_new=an uncached formatter stalled offline commits; seam=fake formatter
    def test_if_cached_skips_only_the_formatter_when_it_was_never_downloaded(self):
        self.write("a.gd", "extends Node2D\n")
        git(self.root, "add", "a.gd")
        status, calls, stderr = self.run_main("check", "--staged", "--if-cached", downloaded=False)
        self.assertEqual((status, calls, self.offline), (0, [], [True]))
        self.assertIn("the pinned formatter is not downloaded", stderr)
        self.assertEqual(self.run_main("check", "--if-cached", downloaded=False)[:2], (0, []))
        status, calls, _ = self.run_main("check", "--staged", "--if-cached")
        self.assertEqual((status, calls[0], self.offline), (0, ["--check", "--", "a.gd"], [True]))
        self.run_main("check", "--staged")
        self.assertEqual(self.offline, [False])
        self.write("a.gd", "func f() -> void:\n\tawait (g())\n")
        git(self.root, "add", "a.gd")
        status, _, stderr = self.run_main("check", "--staged", "--if-cached", downloaded=False)
        self.assertEqual(status, 1)
        self.assertIn("a.gd:2: `await (`", stderr)
        root = SCRIPTS.parent
        self.assertIn("gdscript_format.py check --staged --if-cached\n", (root / ".githooks/pre-commit").read_text(encoding="utf-8"))
        self.assertIn("entry: python3 scripts/gdscript_format.py check --if-cached\n", (root / ".pre-commit-config.yaml").read_text(encoding="utf-8"))

    # Value: protects=format checks structure and settles; fails_when=--verify-structure is dropped or one pass is trusted; why_new=31 files need two passes; seam=fake formatter
    def test_format_verifies_structure_and_repeats_until_check_passes(self):
        status, calls, _ = self.run_main("format")
        self.assertEqual((status, calls), (0, [["--verify-structure", "--", *FILES], ["--check", "--", *FILES]]))
        self.write("a.gd", "TWO\n")
        status, calls, _ = self.run_main("format")
        self.assertEqual((status, (self.root / "a.gd").read_text(encoding="utf-8")), (0, "OK\n"))
        self.assertEqual([call[0] for call in calls], ["--verify-structure", "--check"] * 2)
        self.write("a.gd", "NEVER\n")
        status, calls, stderr = self.run_main("format")
        self.assertEqual((status, len(calls)), (1, 2 * gdscript_format.FORMAT_PASSES))
        self.assertIn("did not settle", stderr)

    # Value: protects=hosts without a pinned build stop with a reason; fails_when=macOS picks a Linux build; why_new=new tool; seam=none
    def test_only_linux_builds_are_pinned(self):
        self.assertEqual(gdscript_format.artifact_name("Linux", "x86_64"), "gdscript-formatter-0.28.0-linux-x86_64.zip")
        for system, machine in (("Darwin", "x86_64"), ("Darwin", "arm64"), ("Linux", "riscv64")):
            with self.subTest(system=system, machine=machine), self.assertRaises(SystemExit):
                gdscript_format.artifact_name(system, machine)


class EditorAgreementTest(unittest.TestCase):
    # Value: protects=format-on-save matching CI; fails_when=the editor uses its bundled build, skips structure checks or lints other rules; why_new=they disagreed; seam=none
    def test_editor_uses_the_pinned_formatter_and_lint_rules(self):
        root = SCRIPTS.parent
        container = json.loads((root / ".devcontainer/devcontainer.json").read_text(encoding="utf-8"))
        settings = container["customizations"]["vscode"]["settings"]
        self.assertIs(settings["godotFormatter.useBuiltInBinary"], False)
        link = f"/home/{container['remoteUser']}/.local/bin/gdscript-formatter"
        self.assertEqual(settings["godotFormatter.gdscriptFormatterPath"], link)
        self.assertIs(settings["godotFormatter.verifyStructure"], True)
        # Godot Format 0.5.8 reads linterIgnoredRules; it declares but never reads argsLinter.
        self.assertEqual(settings["godotFormatter.linterIgnoredRules"], ",".join(gdscript_format.DISABLED_RULES))
        self.assertIn('install --link "$HOME/.local/bin"', (root / ".devcontainer/post-create.sh").read_text(encoding="utf-8"))
        pins = json.loads((root / "docs/reference/pins.json").read_text(encoding="utf-8"))["artifacts"]
        for machine in gdscript_format.TARGETS:
            self.assertIn(gdscript_format.artifact_name("Linux", machine), pins)


if __name__ == "__main__":
    unittest.main()
