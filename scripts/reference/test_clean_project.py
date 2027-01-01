"""Value: protects=clean-project addon and example staging; fails_when=staging leaks files or accepts a changed archive; seam=clean_project."""

from __future__ import annotations

import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile
from unittest import mock
import unittest

import clean_project
from package_addon import build_archive, snapshot

ROOT = Path(__file__).resolve().parents[2]
CLI = ROOT / "scripts/reference/clean_project.py"


def example_inventory() -> set[str]:
    names = set()
    for name in clean_project.EXAMPLES:
        directory = ROOT / "examples" / name
        names.update(f"examples/{name}/{path.relative_to(directory).as_posix()}" for path in directory.rglob("*") if path.is_file())
    return names


class CleanProjectTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)

    def test_stages_only_runtime_addon_local_examples_and_project(self) -> None:
        project = self.root / "game"
        runtime = snapshot(ROOT)
        report = clean_project.stage_project(project)
        expected = set(runtime) | example_inventory() | {"project.godot", "export_presets.cfg"}
        actual = {path.relative_to(project).as_posix() for path in project.rglob("*") if path.is_file()}
        self.assertEqual(actual, expected)
        self.assertIn("examples/spectator/spectator.tscn", actual)
        for scene in ("examples/online/online.tscn", "examples/online/replay.tscn", "examples/online/diagnostic.tscn"):
            self.assertIn(scene, actual)
        self.assertEqual(report["runtime_files"], len(runtime))
        self.assertEqual(report["example_files"], len(example_inventory()))
        self.assertEqual(report["files"], len(expected))
        for name, data in runtime.items():
            self.assertEqual((project / name).read_bytes(), data, name)
        text = (project / "project.godot").read_text(encoding="utf-8")
        self.assertIn('run/main_scene="res://examples/offline/offline.tscn"', text)
        self.assertIn("physics_ticks_per_second=60", text)
        preset = (project / "export_presets.cfg").read_text(encoding="utf-8")
        self.assertEqual(preset, clean_project.WEB_EXPORT_PRESET)
        self.assertIn('name="Web"', preset)
        self.assertIn('platform="Web"', preset)
        self.assertIn("variant/extensions_support=false", preset)
        self.assertIn("variant/thread_support=false", preset)
        for directory in ("tests", "scripts", "addons/fortress_native", ".cache"):
            self.assertFalse((project / directory).exists())

    def test_main_scene_option_selects_online_and_rejects_unstaged_scene(self) -> None:
        project = self.root / "online-game"
        clean_project.stage_project(project, main_scene="res://examples/online/online.tscn")
        text = (project / "project.godot").read_text(encoding="utf-8")
        self.assertIn('run/main_scene="res://examples/online/online.tscn"', text)
        self.assertTrue((project / "export_presets.cfg").is_file())
        rejected = self.root / "bad-game"
        for scene in (
            "res://examples/missing/missing.tscn",
            "res://../../outside.tscn",
            "res://examples/offline/../online/online.tscn",
            "res://examples/online/lobby.gd",
            "",
        ):
            with self.subTest(scene=scene), self.assertRaisesRegex(ValueError, "main scene must be a staged example scene"):
                clean_project.stage_project(rejected, main_scene=scene)
            self.assertFalse(rejected.exists())

    def test_archive_stages_identical_runtime_bytes_and_is_reported(self) -> None:
        archive = self.root / "fortress-addon-candidate.tar"
        built = build_archive(ROOT, archive)
        project = self.root / "game"
        report = clean_project.stage_project(project, archive=archive)
        self.assertEqual(report["runtime_files"], len(built))
        self.assertEqual(report["archive_sha256"], hashlib.sha256(archive.read_bytes()).hexdigest())
        for name, data in built.items():
            self.assertEqual((project / name).read_bytes(), data, name)

    def _write_tar(self, path: Path, entries: list[tuple[str, bytes | None]], *, symlink: str | None = None) -> None:
        with tarfile.open(path, "w") as package:
            for name, data in entries:
                entry = tarfile.TarInfo(name)
                if symlink is not None and name == symlink:
                    entry.type = tarfile.SYMTYPE
                    entry.linkname = "/etc/passwd"
                    package.addfile(entry)
                    continue
                assert data is not None
                entry.size = len(data)
                package.addfile(entry, fileobj=io.BytesIO(data))

    def test_changed_or_malformed_archive_fails_before_writing(self) -> None:
        expected = snapshot(ROOT)
        cases: dict[str, tuple[Path, str]] = {}
        changed = self.root / "changed.tar"
        self._write_tar(changed, [
            (name, data + b"\n# changed\n" if name == "addons/fortress_rollback/core/driver.gd" else data)
            for name, data in expected.items()
        ])
        cases["differs"] = (changed, "differs from the checkout")
        oversized = self.root / "oversized.tar"
        self._write_tar(oversized, [
            (name, data + b"x" * 1_000_000 if name == "addons/fortress_rollback/core/driver.gd" else data)
            for name, data in expected.items()
        ])
        cases["oversized"] = (oversized, "expands beyond")
        extra = self.root / "extra.tar"
        self._write_tar(extra, [(name, data) for name, data in expected.items()] + [("../escape.txt", b"escape")])
        cases["extra entry"] = (extra, "differs from the checkout")
        symlink = self.root / "symlink.tar"
        self._write_tar(symlink, list(expected.items()), symlink=next(iter(expected)))
        cases["nonregular"] = (symlink, "nonregular entry")
        missing_data = next(iter(expected))
        missing = self.root / "missing.tar"
        self._write_tar(missing, [(name, data) for name, data in expected.items() if name != missing_data])
        cases["missing"] = (missing, "differs from the checkout")
        unreadable = self.root / "unreadable.tar"
        unreadable.write_bytes(b"not a tar archive")
        cases["unreadable"] = (unreadable, "not readable")
        valid = self.root / "valid-for-gzip.tar"
        build_archive(ROOT, valid)
        raw = valid.read_bytes()
        compressed = bytearray(gzip.compress(raw))
        compressed[len(compressed) // 2] ^= 0xFF
        corrupt_gzip = self.root / "corrupt.tar.gz"
        corrupt_gzip.write_bytes(bytes(compressed))
        cases["corrupt gzip"] = (corrupt_gzip, "not readable")
        bad_trailer = bytearray(gzip.compress(raw))
        bad_trailer[-1] ^= 0xFF
        corrupt_trailer = self.root / "trailer.tar.gz"
        corrupt_trailer.write_bytes(bytes(bad_trailer))
        cases["corrupt trailer"] = (corrupt_trailer, "not readable")
        truncated = self.root / "truncated.tar.gz"
        truncated.write_bytes(gzip.compress(raw)[:-4])
        cases["truncated gzip"] = (truncated, "not readable")
        bomb = self.root / "expanded-limit.tar.gz"
        bomb.write_bytes(gzip.compress(b"0" * (2 * 1024 * 1024)))
        cases["expanded limit"] = (bomb, "expands beyond")
        for label, (archive, message) in cases.items():
            with self.subTest(label=label):
                project = self.root / f"game-{label.replace(' ', '-')}"
                with self.assertRaisesRegex(ValueError, message):
                    clean_project.stage_project(project, archive=archive)
                self.assertFalse(project.exists())

    def test_nonempty_destination_and_symlinked_path_are_rejected_without_writes(self) -> None:
        project = self.root / "game"
        project.mkdir()
        marker = project / "keep.txt"
        marker.write_text("keep", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "empty directory"):
            clean_project.stage_project(project)
        self.assertEqual(marker.read_text(encoding="utf-8"), "keep")
        self.assertEqual(sorted(path.name for path in project.iterdir()), ["keep.txt"])
        file_destination = self.root / "file"
        file_destination.write_text("keep", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "empty directory"):
            clean_project.stage_project(file_destination)
        self.assertEqual(file_destination.read_text(encoding="utf-8"), "keep")
        if os.name == "nt":
            return
        real = self.root / "real"
        real.mkdir()
        link = self.root / "link"
        link.symlink_to(real, target_is_directory=True)
        with self.assertRaisesRegex(ValueError, "symlink"):
            clean_project.stage_project(link)
        self.assertEqual(list(real.iterdir()), [])
        self.assertTrue(link.is_symlink())
        resolved = link / "nested" / "game"
        report = clean_project.stage_project(resolved)
        self.assertTrue(report["files"] > 0)
        self.assertTrue((real / "nested" / "game" / "project.godot").is_file())

    def _copy_source(self) -> Path:
        source = self.root / "source"
        shutil.copytree(ROOT / "addons/fortress_rollback", source / "addons/fortress_rollback")
        for name in clean_project.EXAMPLES:
            shutil.copytree(ROOT / "examples" / name, source / "examples" / name)
        (source / "docs/reference/licenses").mkdir(parents=True)
        shutil.copyfile(ROOT / "docs/reference/licenses/fortress-LICENSE-MIT", source / "docs/reference/licenses/fortress-LICENSE-MIT")
        shutil.copyfile(ROOT / "LICENSE", source / "LICENSE")
        return source

    @unittest.skipIf(os.name == "nt", "symlink permissions differ on Windows")
    def test_example_symlink_is_rejected_before_writing(self) -> None:
        source = self._copy_source()
        outside = self.root / "outside.gd"
        outside.write_text("outside\n", encoding="utf-8")
        (source / "examples/peer/escape.gd").symlink_to(outside)
        project = self.root / "game"
        with self.assertRaisesRegex(ValueError, "example contains a symlink"):
            clean_project.stage_project(project, source=source)
        self.assertFalse(project.exists())

    def test_nested_example_junction_is_rejected_before_writing(self) -> None:
        source = self._copy_source()
        nested = source / "examples/peer/nested"
        nested.mkdir()
        project = self.root / "game-junction"
        with mock.patch.object(clean_project, "_is_link", side_effect=lambda path: Path(path) == nested):
            with self.assertRaisesRegex(ValueError, "example contains a symlink or junction"):
                clean_project.stage_project(project, source=source)
        self.assertFalse(project.exists())

    @unittest.skipIf(os.name == "nt", "symlink permissions differ on Windows")
    def test_symlinked_examples_parent_is_rejected_before_writing(self) -> None:
        source = self.root / "source-parent-link"
        shutil.copytree(ROOT / "addons/fortress_rollback", source / "addons/fortress_rollback")
        (source / "docs/reference/licenses").mkdir(parents=True)
        shutil.copyfile(ROOT / "docs/reference/licenses/fortress-LICENSE-MIT", source / "docs/reference/licenses/fortress-LICENSE-MIT")
        shutil.copyfile(ROOT / "LICENSE", source / "LICENSE")
        outside = self.root / "outside-examples"
        for name in clean_project.EXAMPLES:
            shutil.copytree(ROOT / "examples" / name, outside / name)
        (source / "examples").symlink_to(outside, target_is_directory=True)
        project = self.root / "game-parent-link"
        with self.assertRaisesRegex(ValueError, "examples directory missing or symlinked"):
            clean_project.stage_project(project, source=source)
        self.assertFalse(project.exists())

    def test_cli_stages_from_source_and_archive_and_rejects_nonempty_destination(self) -> None:
        project = self.root / "from-source"
        result = subprocess.run([sys.executable, str(CLI), "--project", str(project)], capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stderr)
        report = json.loads(result.stdout)
        self.assertTrue(report["files"] > report["runtime_files"] + report["example_files"])
        self.assertTrue((project / "examples/peer/peer.tscn").is_file())
        archive = self.root / "fortress-addon-candidate.tar"
        build_archive(ROOT, archive)
        from_archive = self.root / "from-archive"
        result = subprocess.run(
            [sys.executable, str(CLI), "--project", str(from_archive), "--addon-archive", str(archive)],
            capture_output=True,
            text=True,
            timeout=30,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        archive_report = json.loads(result.stdout)
        self.assertEqual(archive_report.pop("archive_sha256"), hashlib.sha256(archive.read_bytes()).hexdigest())
        self.assertEqual(archive_report, report)
        result = subprocess.run([sys.executable, str(CLI), "--project", str(project)], capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 1)
        self.assertIn("empty directory", result.stderr)
        online_cli = self.root / "from-cli-online"
        result = subprocess.run(
            [sys.executable, str(CLI), "--project", str(online_cli), "--main-scene", "res://examples/online/online.tscn"],
            capture_output=True,
            text=True,
            timeout=30,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('run/main_scene="res://examples/online/online.tscn"', (online_cli / "project.godot").read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
