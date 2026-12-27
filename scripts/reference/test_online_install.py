"""Value: protects=one-command clean native and SDK installation; fails_when=a mismatched archive is accepted or update leaves stale files; seam=online_install."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

import online_install as installer
from test_native_archive import library_bytes, native_members, write_archive

ROOT = installer.ROOT
ARCH = installer.ARCH
HOST = installer.HOST
CLI = ROOT / 'scripts/reference/online_install.py'


def make_sdk(root):
    source = root / 'sdk/addons/signal_fish'
    (source / 'webrtc').mkdir(parents=True)
    for filename in ('LICENSE', 'signal_fish_client.gd', 'signal_fish_config.gd', 'webrtc/sf_webrtc_mesh.gd'):
        (source / filename).write_text('signal fish\n', encoding='utf-8')
    return root / 'sdk'


def native_archive(root, target='web'):
    archive = root / f'{target}-addon.zip'
    write_archive(archive, native_members(ROOT, target, ARCH, HOST))
    return archive


class OnlineInstallerTests(unittest.TestCase):
    def test_web_archive_install_and_update_enable_browser_extension(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            archive = native_archive(root)
            members = native_members(ROOT, 'web', ARCH, HOST)
            project = root / 'game'
            installer.create_project(project, include_runtime=False)
            installed = installer.install_native_addon(project, archive)
            self.assertEqual(set(installed), set(members))
            for name, data in members.items():
                self.assertEqual((project / name).read_bytes(), data, name)
            preset = (project / 'export_presets.cfg').read_text(encoding='utf-8')
            self.assertIn('variant/extensions_support=true', preset)
            self.assertIn('variant/thread_support=false', preset)
            self.assertEqual((project / '.godot/extension_list.cfg').read_text(encoding='utf-8').splitlines(), [installer.EXTENSION])
            self.assertTrue((project / 'examples/online/online.tscn').is_file())
            self.assertTrue((project / 'examples/offline/offline.tscn').is_file())
            (project / 'addons/fortress_native/stale.txt').write_text('stale', encoding='utf-8')
            runtime = 'addons/fortress_rollback/core/native_driver.gd'
            (project / runtime).write_bytes(b'changed')
            with self.assertRaisesRegex(ValueError, 'native addon directories must be absent'):
                installer.install_native_addon(project, archive)
            installer.install_native_addon(project, archive, replace=True)
            self.assertEqual((project / runtime).read_bytes(), members[runtime])
            self.assertFalse((project / 'addons/fortress_native/stale.txt').exists())

    def test_desktop_archive_keeps_web_export_setting_and_rejects_bad_targets(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            project = root / 'game'
            installer.create_project(project, include_runtime=False)
            installer.install_native_addon(project, native_archive(root, HOST), target=HOST)
            preset = (project / 'export_presets.cfg').read_text(encoding='utf-8')
            self.assertIn('variant/extensions_support=false', preset)
            web = native_archive(root, 'web')
            with self.assertRaisesRegex(ValueError, 'native addon archive target is web, not linux'):
                installer.validate_native_addon(web, target='linux')
            android = root / 'android-addon.zip'
            write_archive(android, native_members(ROOT, 'android', ARCH, HOST))
            with self.assertRaisesRegex(ValueError, 'native addon archive target is not supported'):
                installer.validate_native_addon(android)
            other_host = 'macos' if HOST != 'macos' else 'linux'
            foreign = root / 'foreign-addon.zip'
            write_archive(foreign, native_members(ROOT, other_host, ARCH, HOST))
            with self.assertRaisesRegex(ValueError, f'native addon archive target {other_host} cannot run in the {HOST} editor'):
                installer.validate_native_addon(foreign)
            if HOST in ('linux', 'windows'):
                other = 'x86_64' if ARCH == 'arm64' else 'arm64'
                wrong = root / 'wrong-arch.zip'
                write_archive(wrong, native_members(ROOT, HOST, other, HOST))
                with self.assertRaisesRegex(ValueError, 'native archive .* library set differs'):
                    installer.validate_native_addon(wrong)
            if HOST != 'windows':
                cross = native_members(ROOT, 'windows', 'x86_64', 'windows')
                host_tag = f'{HOST}.{ARCH}'
                host_relative = {'linux': 'libfortress_gdextension_experiment.so', 'macos': 'libfortress_gdextension_experiment.dylib'}[HOST]
                cross[f'addons/fortress_native/{host_relative}'] = library_bytes(host_tag)
                manifest = cross['addons/fortress_native/fortress.gdextension'].decode('utf-8')
                cross['addons/fortress_native/fortress.gdextension'] = (manifest + f'{host_tag} = "res://addons/fortress_native/{host_relative}"\n').encode('utf-8')
                cross_archive = root / 'cross-windows.zip'
                write_archive(cross_archive, cross)
                _, detected = installer.validate_native_addon(cross_archive)
                self.assertEqual(detected, 'windows')

    def test_command_line_installs_native_and_sdk_together_and_fails_before_writing(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            archive = native_archive(root)
            sdk = make_sdk(root)
            project = root / 'clean'
            result = subprocess.run([sys.executable, str(CLI), '--project', str(project), '--native-addon', str(archive), '--sdk', str(sdk)],
                                    capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertTrue((project / 'addons/fortress_native/fortress.gdextension').is_file())
            self.assertTrue((project / 'addons/signal_fish/signal_fish_client.gd').is_file())
            self.assertIn('variant/extensions_support=true', (project / 'export_presets.cfg').read_text(encoding='utf-8'))
            plain = root / 'plain'
            result = subprocess.run([sys.executable, str(CLI), '--project', str(plain), '--sdk', str(sdk)],
                                    capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertTrue((plain / 'addons/fortress_rollback/core/driver.gd').is_file())
            self.assertTrue((plain / 'addons/signal_fish/signal_fish_client.gd').is_file())
            self.assertFalse((plain / 'addons/fortress_native').exists())
            (project / 'addons/fortress_native/stale.txt').write_text('stale', encoding='utf-8')
            result = subprocess.run([sys.executable, str(CLI), '--project', str(project), '--native-addon', str(archive)],
                                    capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse((project / 'addons/fortress_native/stale.txt').exists())
            (project / 'addons/fortress_native/stale.txt').write_text('keep', encoding='utf-8')
            result = subprocess.run([sys.executable, str(CLI), '--project', str(project), '--native-addon', str(archive), '--sdk', str(sdk)],
                                    capture_output=True, text=True, timeout=30)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('SDK destination already exists', result.stderr)
            self.assertEqual((project / 'addons/fortress_native/stale.txt').read_text(encoding='utf-8'), 'keep')
            members = native_members(ROOT, 'web', ARCH, HOST)
            members['addons/fortress_rollback/core/native_driver.gd'] = b'changed'
            bad = root / 'bad-addon.zip'
            write_archive(bad, members)
            fresh = root / 'fresh'
            result = subprocess.run([sys.executable, str(CLI), '--project', str(fresh), '--native-addon', str(bad)],
                                    capture_output=True, text=True, timeout=30)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('native archive runtime differs', result.stderr)
            self.assertFalse(fresh.exists())

    def test_invalid_preset_fails_before_replacing_addons(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            project = root / 'game'
            project.mkdir()
            addon = project / 'addons/fortress_rollback'
            addon.mkdir(parents=True)
            marker = addon / 'old.txt'
            marker.write_text('old', encoding='utf-8')
            (project / 'export_presets.cfg').write_text(
                '[preset.0]\nname="Web"\nplatform="Web"\nrunnable=true\n\n[preset.0.options]\nvariant/thread_support=false\n',
                encoding='utf-8',
            )
            with self.assertRaisesRegex(ValueError, 'lacks the extensions support setting'):
                installer.install_native_addon(project, native_archive(root), replace=True)
            self.assertEqual(marker.read_text(encoding='utf-8'), 'old')
            self.assertFalse((project / '.godot').exists())

    @unittest.skipIf(os.name == 'nt', 'symlink permissions differ on Windows')
    def test_fresh_symlinked_project_path_is_rejected_before_writing(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            real = root / 'real'
            real.mkdir()
            link = root / 'link'
            link.symlink_to(real, target_is_directory=True)
            result = subprocess.run([sys.executable, str(CLI), '--project', str(link), '--native-addon', str(native_archive(root))],
                                    capture_output=True, text=True, timeout=30)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('symlink', result.stderr)
            self.assertEqual(list(real.iterdir()), [])
            self.assertTrue(link.is_symlink())

    @unittest.skipIf(os.name == 'nt', 'symlink permissions differ on Windows')
    def test_sdk_refuses_symlinked_project_root_and_ancestors(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            sdk = make_sdk(root)
            for ancestor in (False, True):
                with self.subTest(ancestor=ancestor):
                    real = root / ('real-' + str(ancestor))
                    real.mkdir()
                    project = root / ('linked-project-' + str(ancestor))
                    project.symlink_to(real, target_is_directory=True)
                    requested = project / 'nested/game' if ancestor else project
                    result = subprocess.run([sys.executable, str(CLI), '--project', str(requested), '--sdk', str(sdk)],
                                            capture_output=True, text=True, timeout=30)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn('symlink', result.stderr)
                    self.assertEqual(list(real.iterdir()), [])
                    self.assertTrue(project.is_symlink())

    @unittest.skipIf(os.name == 'nt', 'symlink permissions differ on Windows')
    def test_sdk_refuses_symlinked_destination_components(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            sdk = make_sdk(root)
            for link_name in ('addons', 'addons/signal_fish'):
                with self.subTest(link=link_name):
                    project = root / ('game-' + link_name.replace('/', '-'))
                    installer.create_project(project, include_runtime=False)
                    outside = root / ('outside-' + link_name.replace('/', '-'))
                    outside.mkdir()
                    if '/' in link_name:
                        (project / 'addons').mkdir()
                    (project / link_name).symlink_to(outside, target_is_directory=True)
                    result = subprocess.run([sys.executable, str(CLI), '--project', str(project), '--sdk', str(sdk)],
                                            capture_output=True, text=True, timeout=30)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn('symlink', result.stderr)
                    self.assertEqual(list(outside.iterdir()), [])

    @unittest.skipIf(os.name == 'nt', 'symlink permissions differ on Windows')
    def test_installer_refuses_symlinked_preset_write(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            project = root / 'game'
            installer.create_project(project, include_runtime=False)
            outside = root / 'outside.cfg'
            outside.write_text('[preset.0.options]\nvariant/extensions_support=false\n', encoding='utf-8')
            (project / 'export_presets.cfg').unlink()
            (project / 'export_presets.cfg').symlink_to(outside)
            with self.assertRaisesRegex(ValueError, 'symlink'):
                installer.install_native_addon(project, native_archive(root))
            self.assertIn('variant/extensions_support=false', outside.read_text(encoding='utf-8'))
            self.assertFalse((project / '.godot').exists())

    def test_other_enabled_preset_does_not_mask_disabled_web_preset(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            project = root / 'game'
            installer.create_project(project, include_runtime=False)
            preset = project / 'export_presets.cfg'
            preset.write_text(
                '[preset.0]\nname="Enabled Web"\nplatform="Web"\n\n[preset.0.options]\nvariant/extensions_support=true\nvariant/thread_support=false\n\n'
                '[preset.1]\nname="Other Web"\nplatform="Web"\n\n[preset.1.options]\nvariant/extensions_support=false\nvariant/thread_support=true\n',
                encoding='utf-8',
            )
            installer.install_native_addon(project, native_archive(root))
            text = preset.read_text(encoding='utf-8')
            self.assertNotIn('variant/extensions_support=false', text)
            self.assertNotIn('variant/thread_support=true', text)
            self.assertEqual(text.count('variant/extensions_support=true'), 2)
            self.assertEqual(text.count('variant/thread_support=false'), 2)

    @unittest.skipIf(os.name == 'nt', 'POSIX mode bits differ on Windows')
    def test_existing_metadata_modes_are_preserved(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            project = root / 'game'
            installer.create_project(project, include_runtime=False)
            preset = project / 'export_presets.cfg'
            preset.chmod(0o600)
            extension = project / '.godot/extension_list.cfg'
            extension.parent.mkdir()
            extension.write_text('res://existing.gdextension\n', encoding='utf-8')
            extension.chmod(0o640)
            installer.install_native_addon(project, native_archive(root))
            self.assertEqual(preset.stat().st_mode & 0o777, 0o600)
            self.assertEqual(extension.stat().st_mode & 0o777, 0o640)
            self.assertIn(installer.EXTENSION, extension.read_text(encoding='utf-8').splitlines())
            self.assertIn('variant/extensions_support=true', preset.read_text(encoding='utf-8'))

    @unittest.skipIf(os.name == 'nt', 'read-only file replacement differs on Windows')
    def test_read_only_preset_is_replaced_with_native_metadata(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            project = root / 'game'
            installer.create_project(project, include_runtime=False)
            preset = project / 'export_presets.cfg'
            preset.chmod(0o444)
            try:
                installer.install_native_addon(project, native_archive(root))
            finally:
                preset.chmod(0o644)
            self.assertIn('variant/extensions_support=true', preset.read_text(encoding='utf-8'))
            self.assertEqual((project / '.godot/extension_list.cfg').read_text(encoding='utf-8').splitlines(), [installer.EXTENSION])


if __name__ == '__main__':
    unittest.main()
