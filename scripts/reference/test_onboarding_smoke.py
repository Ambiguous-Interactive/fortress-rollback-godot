"""Controls for the clean-project onboarding smoke."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import sys
import tempfile
import unittest
from unittest import mock

import clean_project
import onboarding_smoke

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
from package_addon import build_archive  # noqa: E402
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
    if not (project / "examples/spectator/spectator.tscn").is_file():
        print("ERROR: spectator example missing from clean project")
        sys.exit(4)
    if not (project / "examples/online/online.tscn").is_file():
        print("ERROR: online example missing from clean project")
        sys.exit(4)
    if not (project / "export_presets.cfg").is_file():
        print("ERROR: Web export preset missing from clean project")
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

    def test_smoke_covers_every_staged_example(self) -> None:
        script = onboarding_smoke.SMOKE_SCRIPT
        scenes = re.search(r"const SCENES: Array\[String\] = \[(.*?)\n\]", script, re.DOTALL)
        self.assertIsNotNone(scenes)
        started = script.index("func _started(")
        advanced = script.index("func _advanced(")
        started_body = script[started:advanced]
        advanced_body = script[advanced:]
        for name in clean_project.EXAMPLES:
            staged = sorted((ROOT / "examples" / name).rglob("*.tscn"))
            self.assertTrue(staged, name)
            for scene in staged:
                path = f"res://{scene.relative_to(ROOT).as_posix()}"
                self.assertIn(f'"{path}"', scenes.group(1))
                self.assertIn(f'if path == "{path}":', started_body)
                self.assertIn(f'if path == "{path}":', advanced_body)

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
        self.assertNotIn("archive_sha256", stored)

    def test_engine_error_output_fails_closed(self) -> None:
        receipt = self.root / "error.json"
        with self.assertRaisesRegex(ValueError, "engine error"):
            onboarding_smoke.run(ROOT, fake_engine(self.root, "error"), output=receipt)
        self.assertFalse(json.loads(receipt.read_text(encoding="utf-8"))["passed"])

    def test_failure_supersedes_prior_success_receipt(self) -> None:
        receipt = self.root / "stale.json"
        receipt.write_text(json.dumps({"passed": True}) + "\n", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "engine error"):
            onboarding_smoke.run(ROOT, fake_engine(self.root, "error"), output=receipt)
        stored = json.loads(receipt.read_text(encoding="utf-8"))
        self.assertFalse(stored["passed"])
        self.assertIn("engine error", stored["failure"])

    def test_bare_engine_name_resolves_on_path(self) -> None:
        engine = fake_engine(self.root, "pass")
        with mock.patch.dict(os.environ, {"PATH": f"{self.root}{os.pathsep}{os.environ.get('PATH', '')}"}):
            report = onboarding_smoke.run(ROOT, engine.name)
        self.assertTrue(report["passed"])

    def test_archive_backed_clean_project_reports_archive_digest(self) -> None:
        archive = self.root / "fortress-addon-candidate.tar"
        build_archive(ROOT, archive)
        report = onboarding_smoke.run(ROOT, fake_engine(self.root), archive=archive)
        self.assertTrue(report["passed"])
        self.assertEqual(report["files"], 157)
        self.assertEqual(report["archive_sha256"], hashlib.sha256(archive.read_bytes()).hexdigest())

    def test_archive_receipt_digest_comes_from_staged_bytes_not_later_replacement(self) -> None:
        archive = self.root / "fortress-addon-candidate.tar"
        build_archive(ROOT, archive)
        original_digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        engine = self.root / "replace-archive-engine"
        engine.write_text(
            "#!/usr/bin/env python3\n"
            "from pathlib import Path\n"
            f"Path({str(archive)!r}).write_bytes(b'replaced after staging')\n"
            "import sys\n"
            "if '--editor' in sys.argv:\n"
            "    print('import complete')\n"
            "else:\n"
            "    print('FORTRESS_ONBOARDING_OK engine=fake frames=30')\n",
            encoding="utf-8",
        )
        engine.chmod(0o755)
        report = onboarding_smoke.run(ROOT, engine, archive=archive)
        self.assertEqual(report["archive_sha256"], original_digest)

    def test_bad_archive_fails_before_engine_runs_and_invalidates_receipt(self) -> None:
        archive = self.root / "bad.tar"
        archive.write_bytes(b"not a tar archive")
        receipt = self.root / "bad.json"
        invoked = self.root / "engine-ran"
        engine = self.root / "recording-engine"
        engine.write_text(
            f"#!/usr/bin/env python3\nfrom pathlib import Path\nPath({str(invoked)!r}).write_text('ran')\n",
            encoding="utf-8",
        )
        engine.chmod(0o755)
        with self.assertRaisesRegex(ValueError, "addon archive"):
            onboarding_smoke.run(ROOT, engine, output=receipt, archive=archive)
        self.assertFalse(invoked.exists())
        self.assertFalse(json.loads(receipt.read_text(encoding="utf-8"))["passed"])

    def test_product_scorecard_target_preinvalidates_both_receipts(self) -> None:
        makefile = (ROOT / "Makefile").read_text(encoding="utf-8")
        start = makefile.index("product-scorecard:")
        end = makefile.index("\n\n", start)
        block = makefile[start:end]
        lines = block.splitlines()
        invalidations = [index for index, line in enumerate(lines) if '"failure": "in_progress"' in line]
        commands = [index for index, line in enumerate(lines) if "onboarding_smoke.py" in line or "hot_path_scorecard.py" in line]
        self.assertGreaterEqual(len(invalidations), 2)
        self.assertTrue(commands)
        self.assertTrue(all(index < min(commands) for index in invalidations))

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
    parser.add_argument("--godot")
    args, remaining = parser.parse_known_args()
    GODOT = args.godot if args.godot else None
    unittest.main(argv=[__file__, *remaining])
