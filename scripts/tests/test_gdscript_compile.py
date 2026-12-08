"""Protect the compile check's verdicts and its reading of Godot's output."""

import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import gdscript_compile  # noqa: E402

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
DEPENDENCY = 'Parse Error: Preload file "res://addons/signal_fish/signal_fish_client.gd" does not exist.'
SYNTAX = 'Parse Error: Expected ":" after "if" condition.'
PROBE = "scripts/reference/signalfish_live_probe.gd"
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

    def sweep(self, errors: dict[str, list[str]], skipped=(), crash: str = "") -> tuple[set[str], dict, list[str]]:
        fake = self.root / "fake-godot"
        fake.write_text(FAKE, encoding="utf-8")
        fake.chmod(0o755)
        log = self.root / "loaded.log"
        log.write_text("", encoding="utf-8")
        with mock.patch.dict(os.environ, {"FAKE_ERRORS": json.dumps(errors), "FAKE_LOG": str(log), "FAKE_CRASH": crash}):
            failed, found = gdscript_compile.sweep(fake, self.root, self.files, list(skipped))
        return failed, found, log.read_text(encoding="utf-8").split()

    # Value: protects=the verdict on every script; fails_when=a new failure, a hidden syntax error or a stale entry passes;
    # why_new=the formatter broke eight scripts; seam=fake editor
    def test_unexpected_failures_and_stale_entries_fail(self):
        failed, errors, loaded = self.sweep(expected_failures())
        self.assertEqual(gdscript_compile.problems(failed, errors, self.files, "4.7.2"), [])
        self.assertEqual(loaded, self.files)
        cases = (
            ("new failure", {"addons/core.gd": [SYNTAX]}, "addons/core.gd no longer compiles: " + SYNTAX),
            ("known failure with broken syntax", {PROBE: [SYNTAX]}, f"{PROBE} fails without a dependency error"),
            ("known failure now compiles", {PROBE: None}, f"{PROBE} now compiles; remove it from KNOWN_FAILURES"),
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
        self.files.remove(PROBE)
        failed, errors, _ = self.sweep(expected_failures())
        self.assertIn(f"Godot 4.3: {PROBE} is not tracked", "\n".join(gdscript_compile.problems(failed, errors, self.files, "4.3")))

    # Value: protects=a crash or a skip cannot pass as clean; fails_when=a partial run counts or a skip loads;
    # why_new=Godot 4.3 crashes on one probe; seam=fake editor
    def test_skips_are_not_loaded_and_a_crash_fails(self):
        skipped = sorted(gdscript_compile.SKIPPED["4.3"])
        failed, errors, loaded = self.sweep(expected_failures(), skipped=skipped)
        self.assertFalse(set(skipped) & set(loaded))
        self.assertEqual(gdscript_compile.problems(failed, errors, self.files, "4.3"), [])
        with self.assertRaisesRegex(RuntimeError, "(?s)stopped before loading every script.*signal 11"):
            self.sweep(expected_failures(), crash="tests/unit/test_core.gd")

    # Value: protects=the lists name real scripts with stated reasons; fails_when=an entry outlives its file; why_new=new check; seam=none
    def test_listed_scripts_are_tracked(self):
        tracked = set(gdscript_compile.tracked(SCRIPTS.parent))
        listed = {*gdscript_compile.KNOWN_FAILURES, *gdscript_compile.UNPARSEABLE, *gdscript_compile.SKIPPED["4.3"]}
        self.assertEqual(listed - tracked, set())


if __name__ == "__main__":
    unittest.main()
