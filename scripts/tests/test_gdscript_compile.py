"""Protect the compile check's verdicts and its reading of Godot's output."""

import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest import mock

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import gdscript_compile  # noqa: E402
from git_test_environment import fixture_environment  # noqa: E402

# A stand-in editor. It logs each path it loads, prints Godot's error format for the paths FAKE_ERRORS names,
# and stops before its summary when FAKE_CRASH names a path it reaches.
FAKE = """#!/usr/bin/env python3
import json, os, sys
errors = json.loads(os.environ.get("FAKE_ERRORS", "{}"))
skipped = os.environ["COMPILE_SKIP"].split(",")
failed = []
with open(os.environ["FAKE_LOG"], "a", encoding="utf-8") as log:
    for path in open(os.environ["COMPILE_LIST"], encoding="utf-8").read().split("\\n"):
        if path in skipped:
            continue
        log.write(path + "\\n")
        if path == os.environ.get("FAKE_CRASH"):
            print("handle_crash: Program crashed with signal 11", file=sys.stderr)
            sys.exit(134)
        for message in errors.get(path, []):
            print(f"SCRIPT ERROR: {message}\\n          at: GDScript::reload (res://{path}:3)", file=sys.stderr)
        if path in errors:
            failed.append(path)
for path in failed:
    print("COMPILE-FAILED " + path)
print(f"COMPILE-DONE {len(failed)}")
"""
DEPENDENCY = 'Parse Error: Identifier "FortressBench" not declared in the current scope.'
SYNTAX = 'Parse Error: Expected ":" after "if" condition.'
KNOWN = "experiments/gdextension/bench.gd"
FIXTURE = next(iter(gdscript_compile.UNPARSEABLE))


def expected_failures() -> dict[str, list[str]]:
    return {**{name: [DEPENDENCY] for name in gdscript_compile.KNOWN_FAILURES}, FIXTURE: ["Parse Error: Expected parameter name."]}


class GDScriptCompileTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.files = sorted({*gdscript_compile.KNOWN_FAILURES, *gdscript_compile.UNPARSEABLE, *gdscript_compile.SKIPPED["4.3"],
                             "addons/core.gd", "tests/unit/test_core.gd"})

    def sweep(self, errors: dict[str, list[str]], skipped=(), crash: str = "", files=None) -> tuple[set[str], dict, list[str]]:
        fake = self.root / "fake-godot"
        fake.write_text(FAKE, encoding="utf-8")
        fake.chmod(0o755)
        log = self.root / "loaded.log"
        log.write_text("", encoding="utf-8")
        with mock.patch.dict(os.environ, {"FAKE_ERRORS": json.dumps(errors), "FAKE_LOG": str(log), "FAKE_CRASH": crash}):
            failed, found = gdscript_compile.sweep(fake, self.root, self.files if files is None else files, list(skipped))
        return failed, found, log.read_text(encoding="utf-8").split()

    # Value: protects=the verdict on every script; fails_when=a new failure, a hidden syntax error or a stale entry passes;
    # why_new=the formatter broke eight scripts; seam=fake editor
    def test_unexpected_failures_and_stale_entries_fail(self):
        failed, errors, loaded = self.sweep(expected_failures())
        self.assertEqual(gdscript_compile.problems(failed, errors, self.files, "4.7.2"), [])
        self.assertEqual(loaded, self.files)
        cases = (
            ("new failure", {"addons/core.gd": [SYNTAX]}, "addons/core.gd no longer compiles: " + SYNTAX),
            ("known failure with broken syntax", {KNOWN: [SYNTAX]}, f"{KNOWN} fails without a dependency error"),
            ("known failure now compiles", {KNOWN: None}, f"{KNOWN} now compiles; remove it from KNOWN_FAILURES"),
            ("fixture now parses", {FIXTURE: None}, f"{FIXTURE} now compiles, but"),
        )
        for label, change, message in cases:
            with self.subTest(label):
                errors_in = {name: value for name, value in {**expected_failures(), **change}.items() if value is not None}
                failed, errors, _ = self.sweep(errors_in)
                found = gdscript_compile.problems(failed, errors, self.files, "4.7.2")
                self.assertEqual(len(found), 1, found)
                self.assertIn(message, found[0])
                self.assertTrue(found[0].startswith("Godot 4.7.2: "))
        failed, errors, _ = self.sweep({"host.gd": [SYNTAX]}, files=["clock_fixture.gd", "host.gd"])
        self.assertEqual(gdscript_compile.probe_problems(failed, errors, gdscript_compile.PROBE_ALIASES, "4.3"),
                         [f"Godot 4.3: scripts/reference/signalfish_webrtc_probe.gd does not compile in a probe project: {SYNTAX}"])

    # Value: protects=a crash or a skip cannot pass as clean; fails_when=a partial run counts or a skip loads;
    # why_new=Godot 4.3 crashes on one probe; seam=fake editor
    def test_skips_are_not_loaded_and_a_crash_fails(self):
        skipped = sorted(gdscript_compile.SKIPPED["4.3"])
        failed, errors, loaded = self.sweep(expected_failures(), skipped=skipped)
        self.assertFalse(set(skipped) & set(loaded))
        self.assertEqual(gdscript_compile.problems(failed, errors, self.files, "4.3"), [])
        with self.assertRaisesRegex(RuntimeError, "(?s)stopped before loading every script.*signal 11"):
            self.sweep(expected_failures(), crash="tests/unit/test_core.gd")

    # Value: protects=every probe compiles under the name its project preloads; fails_when=two scripts share a staged name or an
    # alias, a list entry outlives its file, or the SDK root is not checked; why_new=a probe hid a broken await; seam=fake SDK
    def test_probe_layout_matches_the_probes_and_rejects_collisions(self):
        files = gdscript_compile.gdscript_files(SCRIPTS.parent)
        self.assertEqual(gdscript_compile.stale_entries(files), [])
        layout = gdscript_compile.probe_layout(files)
        self.assertLessEqual({Path(name).name for name in gdscript_compile.PROBE_SCRIPTS}, layout.keys())
        self.assertLessEqual(gdscript_compile.PROBE_ALIASES.items(), layout.items())
        self.assertIn("scripts/reference/signalfish_live_probe.gd is not in the project",
                      "\n".join(gdscript_compile.stale_entries([name for name in files if not name.endswith("signalfish_live_probe.gd")])))
        for clash in ("scripts/reference/browser/signalfish_probe.gd", "scripts/reference/host.gd"):
            with self.subTest(clash), self.assertRaisesRegex(RuntimeError, "would both be res://"):
                gdscript_compile.probe_layout([*files, clash])
        root = self.root / "repo"
        for name in ("addons/fortress_rollback/core.gd", "scripts/reference/probe.gd", *gdscript_compile.PROBE_ALIASES.values()):
            (root / name).parent.mkdir(parents=True, exist_ok=True)
            (root / name).write_text(f"# {name}\n", encoding="utf-8")
        for sdk_root, expected in (("signal-fish", None), ("elsewhere", "unexpected root")):
            archive = self.root / f"{sdk_root}.tar.gz"
            with tarfile.open(archive, "w:gz") as package:
                data = b"extends Node\n"
                member = tarfile.TarInfo(f"{sdk_root}/addons/signal_fish/client.gd")
                member.size = len(data)
                package.addfile(member, io.BytesIO(data))
            project = self.root / f"project-{sdk_root}"
            manifest = {"sources": {"sdk": {"archive": {}, "root": "signal-fish"}}}
            with self.subTest(sdk_root), mock.patch("reference.fetch.load_manifest", return_value=manifest), \
                    mock.patch("reference.fetch.fetch", return_value=archive):
                if expected:
                    with self.assertRaisesRegex(RuntimeError, expected):
                        gdscript_compile.stage_probe_project(root, project, ["scripts/reference/probe.gd"])
                    continue
                gdscript_compile.stage_probe_project(root, project, ["scripts/reference/probe.gd"])
                staged = sorted(path.relative_to(project).as_posix() for path in project.rglob("*") if path.is_file())
                self.assertEqual(staged, ["addons/fortress_rollback/core.gd", "addons/signal_fish/client.gd", "clock_fixture.gd",
                                          "host.gd", "probe.gd", "project.godot"])
                self.assertEqual((project / "host.gd").read_text(encoding="utf-8"), f"# {gdscript_compile.PROBE_ALIASES['host.gd']}\n")

    # Value: protects=the working tree from the check's import; fails_when=ignored files are copied or new ones skipped; why_new=the
    # import wrote .uid files into the tree; seam=none
    def test_project_copy_takes_tracked_and_new_files_but_not_ignored_ones(self):
        root = self.root / "repo"
        root.mkdir()
        git = lambda *arguments: subprocess.run(["git", "-C", str(root), *arguments], check=True, capture_output=True,
                                                env=fixture_environment(), timeout=30)
        git("init", "-q")
        for name, text in ((".gitignore", ".godot/\n"), ("a.gd", "extends Node\n"), ("gone.gd", "extends Node\n")):
            (root / name).write_text(text, encoding="utf-8")
        git("add", ".")
        (root / "gone.gd").unlink()
        (root / ".godot").mkdir()
        (root / ".godot/cache.cfg").write_text("x\n", encoding="utf-8")
        (root / "new.gd").write_text("extends Node\n", encoding="utf-8")
        self.assertEqual(gdscript_compile.gdscript_files(root), ["a.gd", "new.gd"])
        copy = self.root / "copy"
        gdscript_compile.copy_project(root, copy)
        self.assertEqual(sorted(path.relative_to(copy).as_posix() for path in copy.rglob("*") if path.is_file()), [".gitignore", "a.gd", "new.gd"])


if __name__ == "__main__":
    unittest.main()
