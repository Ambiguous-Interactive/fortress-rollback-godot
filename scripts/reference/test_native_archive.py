"""Value: native addon archives reject development files, stale attribution and unsafe entries; seam=archive bytes."""
import json
import os
from pathlib import Path
import shutil
import stat
import sys
import tempfile
import unittest
from unittest import mock
import warnings
import zipfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "experiments/gdextension"))
import export
import native_archive
from native_archive import validate_archive
from package_addon import snapshot as runtime_snapshot


def native_members(root=ROOT, target="web"):
    runtime = runtime_snapshot(root)
    license_bytes = (root / "docs/reference/licenses/fortress-LICENSE-MIT").read_bytes()
    notice = (root / "experiments/gdextension/project/addons/fortress_native/NOTICE.txt").read_bytes()
    library = "fortress_gdextension_experiment.wasm" if target == "web" else "libfortress_gdextension_experiment.so"
    tag = "web.wasm32" if target == "web" else "linux.arm64"
    manifest = (
        '[configuration]\nentry_symbol = "gdext_rust_init"\ncompatibility_minimum = "4.3"\n\n'
        f'[libraries]\n{tag} = "res://addons/fortress_native/{library}"\n'
    )
    members = dict(runtime)
    members.update({
        "addons/fortress_native/fortress.gdextension": manifest.encode("utf-8"),
        "addons/fortress_native/NOTICE.txt": notice,
        "addons/fortress_native/Fortress-LICENSE-MIT.txt": license_bytes,
        f"addons/fortress_native/{library}": b"library-bytes",
    })
    return members


def write_archive(path, members):
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as archive:
        for name, data in members.items():
            archive.writestr(name, data)


class NativeArchiveTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.archive = self.root / "addon.zip"

    def validate(self, members, target="web"):
        write_archive(self.archive, members)
        return validate_archive(self.archive, root=ROOT, target=target)

    def test_valid_web_and_linux_archives_pass(self):
        for target in ("web", "linux"):
            with self.subTest(target=target):
                files = self.validate(native_members(ROOT, target), target)
                self.assertIn("addons/fortress_native/fortress.gdextension", files)
                self.assertIn("addons/fortress_rollback/core/native_driver.gd", files)

    def test_normal_directory_entries_pass(self):
        members = native_members(ROOT)
        for directory in ("addons/", "addons/fortress_rollback/", "addons/fortress_rollback/core/", "addons/fortress_native/"):
            members[directory] = b""
        files = self.validate(members)
        self.assertIn("addons/fortress_native/NOTICE.txt", files)

    def test_target_mismatch_fails(self):
        with self.assertRaisesRegex(ValueError, "has no web library"):
            self.validate(native_members(ROOT, "linux"), "web")

    def test_runtime_drift_fails(self):
        for defect in ("missing", "changed", "extra"):
            with self.subTest(defect=defect):
                members = native_members(ROOT)
                script = "addons/fortress_rollback/core/native_driver.gd"
                if defect == "missing":
                    del members[script]
                elif defect == "changed":
                    members[script] = b"changed"
                else:
                    members["addons/fortress_rollback/dev.gd"] = b"development only"
                with self.assertRaisesRegex(ValueError, "native archive runtime differs"):
                    self.validate(members)

    def test_native_development_files_and_directories_fail(self):
        for defect in ("source", "test", "tool", "directory", "runtime-directory"):
            with self.subTest(defect=defect):
                members = native_members(ROOT)
                if defect == "source":
                    members["addons/fortress_native/src/extension.rs"] = b"fn main() {}"
                elif defect == "test":
                    members["addons/fortress_native/tests/test_peer.py"] = b"pass"
                elif defect == "tool":
                    members["addons/fortress_native/Cargo.toml"] = b"[package]"
                elif defect == "directory":
                    members["addons/fortress_native/src/"] = b""
                else:
                    members["addons/fortress_rollback/dev-only/"] = b""
                with self.assertRaisesRegex(ValueError, "unsupported native (addon file|archive directory)"):
                    self.validate(members)

    def test_required_native_files_and_attribution_fail(self):
        for defect, message in (
            ("missing-notice", "missing required file: NOTICE.txt"),
            ("empty-notice", "empty required file: NOTICE.txt"),
            ("missing-license", "missing required file: Fortress-LICENSE-MIT.txt"),
            ("missing-manifest", "missing required file: fortress.gdextension"),
            ("stale-revision", "does not name the pinned Fortress revision"),
            ("missing-godot-rust", "lacks godot-rust attribution"),
            ("stale-godot-version", "lacks godot-rust attribution"),
            ("garbage-notice", "differs from canonical notice"),
            ("extra-old-revision", "differs from canonical notice"),
            ("wrong-license", "differs from canonical notice"),
        ):
            with self.subTest(defect=defect):
                members = native_members(ROOT)
                notice = members["addons/fortress_native/NOTICE.txt"]
                if defect == "missing-notice":
                    del members["addons/fortress_native/NOTICE.txt"]
                elif defect == "empty-notice":
                    members["addons/fortress_native/NOTICE.txt"] = b" \n"
                elif defect == "missing-license":
                    del members["addons/fortress_native/Fortress-LICENSE-MIT.txt"]
                elif defect == "missing-manifest":
                    del members["addons/fortress_native/fortress.gdextension"]
                elif defect == "stale-revision":
                    members["addons/fortress_native/NOTICE.txt"] = notice.replace(
                        b"25e8020d1a5fd40c4f16b37f97b5ec5329a8566d", b"0" * 40)
                elif defect == "missing-godot-rust":
                    members["addons/fortress_native/NOTICE.txt"] = notice.replace(b"godot-rust", b"other-binding")
                elif defect == "stale-godot-version":
                    members["addons/fortress_native/NOTICE.txt"] = notice.replace(b"godot-rust 0.5.5", b"godot-rust 0.0.1")
                elif defect == "garbage-notice":
                    members["addons/fortress_native/NOTICE.txt"] = (
                        b"https://github.com/wallstop/fortress-rollback/tree/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d "
                        b"godot-rust 0.5.5 Mozilla Public License 2.0\n"
                    )
                elif defect == "extra-old-revision":
                    members["addons/fortress_native/NOTICE.txt"] = notice + (
                        b"\nhttps://github.com/wallstop/fortress-rollback/tree/d124c89080004d96971a629bb0427056ee1805e3\n"
                    )
                else:
                    members["addons/fortress_native/Fortress-LICENSE-MIT.txt"] = b"invented notice\n"
                with self.assertRaisesRegex(ValueError, message):
                    self.validate(members)

    def test_manifest_and_library_checks_fail(self):
        for defect, message in (
            ("missing-library", "missing library"),
            ("empty-library", "empty library"),
            ("entry-symbol", "entry_symbol differs"),
            ("compatibility", "compatibility_minimum differs"),
            ("outside-addon", "library path differs"),
            ("traversal", "unsafe native archive entry"),
            ("no-libraries", "has no libraries"),
            ("extra-tag", "library tag differs"),
            ("wrong-library", "library path differs"),
        ):
            with self.subTest(defect=defect):
                members = native_members(ROOT)
                manifest = members["addons/fortress_native/fortress.gdextension"].decode("utf-8")
                library = "addons/fortress_native/fortress_gdextension_experiment.wasm"
                if defect == "missing-library":
                    del members[library]
                elif defect == "empty-library":
                    members[library] = b""
                elif defect == "entry-symbol":
                    members["addons/fortress_native/fortress.gdextension"] = manifest.replace(
                        'entry_symbol = "gdext_rust_init"', 'entry_symbol = "other"').encode("utf-8")
                elif defect == "compatibility":
                    members["addons/fortress_native/fortress.gdextension"] = manifest.replace(
                        'compatibility_minimum = "4.3"', 'compatibility_minimum = "4.2"').encode("utf-8")
                elif defect == "outside-addon":
                    members["addons/fortress_native/fortress.gdextension"] = manifest.replace(
                        "res://addons/fortress_native/", "res://addons/other/").encode("utf-8")
                elif defect == "traversal":
                    members["addons/fortress_native/fortress.gdextension"] = manifest.replace(
                        "res://addons/fortress_native/", "res://addons/fortress_native/../").encode("utf-8")
                elif defect == "extra-tag":
                    members["addons/fortress_native/fortress.gdextension"] = manifest.replace(
                        "[libraries]\n", '[libraries]\ndev = "res://addons/fortress_native/src"\n').encode("utf-8")
                    members["addons/fortress_native/src/extension.rs"] = b"fn main() {}"
                elif defect == "wrong-library":
                    members["addons/fortress_native/fortress_gdextension_experiment.so"] = members.pop(library)
                    members["addons/fortress_native/fortress.gdextension"] = manifest.replace(
                        "fortress_gdextension_experiment.wasm", "fortress_gdextension_experiment.so").encode("utf-8")
                else:
                    members["addons/fortress_native/fortress.gdextension"] = (
                        '[configuration]\nentry_symbol = "gdext_rust_init"\ncompatibility_minimum = "4.3"\n'
                    ).encode("utf-8")
                with self.assertRaisesRegex(ValueError, message):
                    self.validate(members)

    def test_unsafe_duplicate_and_symlink_entries_fail(self):
        for defect, message in (
            ("duplicate", "duplicate entries"),
            ("file-directory-conflict", "duplicate entries"),
            ("traversal", "unsafe native archive entry"),
            ("absolute", "unsafe native archive entry"),
            ("backslash", "unsafe native archive entry"),
            ("dot-notice", "unsafe native archive entry"),
            ("dot-manifest", "unsafe native archive entry"),
            ("dot-runtime", "unsafe native archive entry"),
            ("empty-segment", "unsafe native archive entry"),
            ("unsupported-root", "unsupported native archive entry"),
            ("symlink", "symlink"),
            ("nonregular", "nonregular entry"),
        ):
            with self.subTest(defect=defect):
                members = native_members(ROOT)
                if defect == "duplicate":
                    with warnings.catch_warnings():
                        warnings.simplefilter("ignore", UserWarning)
                        with zipfile.ZipFile(self.archive, "w", zipfile.ZIP_DEFLATED) as archive:
                            for name, data in members.items():
                                archive.writestr(name, data)
                            archive.writestr("addons/fortress_native/NOTICE.txt", b"duplicate")
                elif defect == "file-directory-conflict":
                    members["addons/fortress_native/NOTICE.txt/"] = b""
                    write_archive(self.archive, members)
                elif defect == "traversal":
                    members["../evil"] = b"evil"
                    write_archive(self.archive, members)
                elif defect == "absolute":
                    members["/evil"] = b"evil"
                    write_archive(self.archive, members)
                elif defect == "backslash":
                    members["addons\\fortress_native\\evil"] = b"evil"
                    write_archive(self.archive, members)
                elif defect == "dot-notice":
                    members["addons/fortress_native/./NOTICE.txt"] = b"evil"
                    write_archive(self.archive, members)
                elif defect == "dot-manifest":
                    members["addons/fortress_native/./fortress.gdextension"] = b"evil"
                    write_archive(self.archive, members)
                elif defect == "dot-runtime":
                    members["addons/fortress_rollback/./core/config.gd"] = b"evil"
                    write_archive(self.archive, members)
                elif defect == "empty-segment":
                    members["addons/fortress_native//NOTICE.txt"] = b"evil"
                    write_archive(self.archive, members)
                elif defect == "unsupported-root":
                    members["scripts/evil.py"] = b"evil"
                    write_archive(self.archive, members)
                elif defect == "symlink":
                    with zipfile.ZipFile(self.archive, "w", zipfile.ZIP_DEFLATED) as archive:
                        for name, data in members.items():
                            archive.writestr(name, data)
                        info = zipfile.ZipInfo("addons/fortress_native/link")
                        info.external_attr = (stat.S_IFLNK | 0o777) << 16
                        archive.writestr(info, b"target")
                else:
                    with zipfile.ZipFile(self.archive, "w", zipfile.ZIP_DEFLATED) as archive:
                        for name, data in members.items():
                            archive.writestr(name, data)
                        info = zipfile.ZipInfo("addons/fortress_native/pipe")
                        info.external_attr = (stat.S_IFIFO | 0o644) << 16
                        archive.writestr(info, b"")
                with self.assertRaisesRegex(ValueError, message):
                    validate_archive(self.archive, root=ROOT, target="web")

    def test_archive_size_limits_fail(self):
        members = native_members(ROOT)
        with mock.patch.object(native_archive, "MAX_ENTRIES", 2):
            with self.assertRaisesRegex(ValueError, "too many entries"):
                self.validate(members)
        with mock.patch.object(native_archive, "MAX_MEMBER_BYTES", 4):
            with self.assertRaisesRegex(ValueError, "member exceeds the size limit"):
                self.validate(members)
        with mock.patch.object(native_archive, "MAX_UNCOMPRESSED_BYTES", 100):
            with self.assertRaisesRegex(ValueError, "exceeds the uncompressed size limit"):
                self.validate(members)


class NativePackageBuilderTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        shutil.copytree(ROOT / "addons/fortress_rollback", self.root / "addons/fortress_rollback")
        shutil.copyfile(ROOT / "LICENSE", self.root / "LICENSE")
        canonical = self.root / "docs/reference/licenses/fortress-LICENSE-MIT"
        canonical.parent.mkdir(parents=True)
        shutil.copyfile(ROOT / "docs/reference/licenses/fortress-LICENSE-MIT", canonical)
        shutil.copyfile(ROOT / "docs/reference/pins.json", self.root / "docs/reference/pins.json")
        shutil.copytree(ROOT / "experiments/gdextension/project", self.root / "experiments/gdextension/project")
        shutil.copyfile(ROOT / "experiments/gdextension/Cargo.toml", self.root / "experiments/gdextension/Cargo.toml")
        library = self.root / "cache/target/gdextension/release/libfortress_gdextension_experiment.so"
        library.parent.mkdir(parents=True)
        library.write_bytes(b"native-library")

    def project(self, name):
        project = self.root / name
        shutil.copytree(self.root / "experiments/gdextension/project", project)
        return project

    def test_archive_is_reproducible_and_rejects_extra_native_files(self):
        with mock.patch.object(export, "ROOT", self.root), mock.patch.object(export, "CACHE", self.root / "cache"), \
                mock.patch.object(export, "HOST", "linux"), mock.patch.object(export, "ARCH", "arm64"), \
                mock.patch.object(export, "LIB", "libfortress_gdextension_experiment.so"):
            first, second = self.root / "first.zip", self.root / "second.zip"
            export.install_package(self.project("first"), first, "linux")
            project = self.project("second")
            for path in project.rglob("*"):
                if path.is_file():
                    os.utime(path, (123456789, 123456789))
                    path.chmod(0o755)
            export.install_package(project, second, "linux")
            self.assertEqual(first.read_bytes(), second.read_bytes())
            with zipfile.ZipFile(first) as archive:
                self.assertTrue(all(info.date_time == (1980, 1, 1, 0, 0, 0) for info in archive.infolist()))
                self.assertIn("addons/fortress_native/fortress.gdextension", archive.namelist())
            rejected = self.root / "rejected.zip"
            project = self.project("rejected")
            (project / "addons/fortress_native/src").mkdir()
            (project / "addons/fortress_native/src/extension.rs").write_text("fn main() {}\n", encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "unsupported native addon file"):
                export.install_package(project, rejected, "linux")
            self.assertFalse(rejected.exists())


if __name__ == "__main__":
    unittest.main()
