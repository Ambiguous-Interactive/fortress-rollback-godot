"""Controls for the clean-project onboarding smoke."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import tempfile
import unittest

import onboarding_smoke

ROOT = Path(__file__).resolve().parents[2]
GODOT: Path | None = None


FAKE_ENGINE = """#!/usr/bin/env python3
import pathlib
import sys

args = sys.argv[1:]
if "--path" not in args:
    print("ERROR: missing project path")
    sys.exit(2)
project = pathlib.Path(args[args.index("--path") + 1])
if "--editor" in args:
    if not (project / "addons/fortress_rollback/core/driver.gd").is_file():
        print("ERROR: driver missing from clean project")
        sys.exit(3)
    if not (project / "examples/integration/loop.gd").is_file():
        print("ERROR: integration example missing from clean project")
        sys.exit(4)
    if (project / "tests").exists() or (project / "scripts").exists():
        print("ERROR: development files leaked into clean project")
        sys.exit(5)
    print("import complete")
else:
    mode = %r
    if mode == "pass":
        print("FORTRESS_ONBOARDING_OK engine=fake frames=30")
    elif mode == "error":
        print("FORTRESS_ONBOARDING_OK engine=fake frames=30")
        print("ERROR: simulated engine failure")
    elif mode == "missing":
        print("nothing happened")
    elif mode == "nonzero":
        print("FORTRESS_ONBOARDING_OK engine=fake frames=30")
        sys.exit(1)
"""


def fake_engine(directory: Path, mode: str = "pass") -> Path:
    path = directory / f"fake-godot-{mode}"
    path.write_text(FAKE_ENGINE % mode, encoding="utf-8")
    path.chmod(0o755)
    return path


class FakeEngineOnboardingTest(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)

    def test_clean_project_passes_and_records_two_commands(self) -> None:
        receipt = self.root / "receipts" / "onboarding.json"
        report = onboarding_smoke.run(ROOT, fake_engine(self.root), output=receipt)
        self.assertTrue(report["passed"])
        self.assertEqual(report["commands"], 2)
        self.assertEqual(report["engine"], "fake")
        self.assertGreater(report["files"], 0)
        stored = json.loads(receipt.read_text(encoding="utf-8"))
        self.assertTrue(stored["passed"])
        self.assertEqual(stored["commands"], 2)
        self.assertNotIn("failure", stored)

    def test_engine_error_output_fails_closed(self) -> None:
        receipt = self.root / "error.json"
        with self.assertRaisesRegex(ValueError, "engine error"):
            onboarding_smoke.run(ROOT, fake_engine(self.root, "error"), output=receipt)
        self.assertFalse(json.loads(receipt.read_text(encoding="utf-8"))["passed"])

    def test_missing_marker_fails_closed(self) -> None:
        receipt = self.root / "missing.json"
        with self.assertRaisesRegex(ValueError, "marker"):
            onboarding_smoke.run(ROOT, fake_engine(self.root, "missing"), output=receipt)
        self.assertFalse(json.loads(receipt.read_text(encoding="utf-8"))["passed"])

    def test_nonzero_exit_fails_closed(self) -> None:
        receipt = self.root / "nonzero.json"
        with self.assertRaisesRegex(ValueError, "failed"):
            onboarding_smoke.run(ROOT, fake_engine(self.root, "nonzero"), output=receipt)
        self.assertFalse(json.loads(receipt.read_text(encoding="utf-8"))["passed"])


class RealGodotOnboardingTest(unittest.TestCase):
    def test_pinned_engine_clean_project_passes(self) -> None:
        if GODOT is None:
            self.skipTest("pass --godot to execute the real clean-project onboarding smoke")
        with tempfile.TemporaryDirectory() as temporary:
            receipt = Path(temporary) / "onboarding.json"
            report = onboarding_smoke.run(ROOT, GODOT, output=receipt)
            self.assertTrue(report["passed"])
            self.assertEqual(report["commands"], 2)
            self.assertRegex(report["engine"], r"^4\.[0-9]")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--godot", type=Path)
    args, remaining = parser.parse_known_args()
    GODOT = args.godot.resolve() if args.godot else None
    unittest.main(argv=[__file__, *remaining])
