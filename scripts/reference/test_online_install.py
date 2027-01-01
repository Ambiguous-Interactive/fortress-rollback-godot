"""Value: protects=one-command clean native and SDK installation; fails_when=a mismatched archive is accepted or update leaves stale files; seam=online_install."""
from contextlib import ExitStack, redirect_stderr
import gzip
import hashlib
import io
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
from unittest import mock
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


def sdk_archive(root, *, root_name='sdk-root', symlink=False, duplicate=False, unsafe=False, missing=None, extra=None, pax_headers=None):
    archive = root / f'{root_name}-sdk.tar.gz'
    files = {
        'addons/signal_fish/LICENSE': b'license\n',
        'addons/signal_fish/signal_fish_client.gd': b'client\n',
        'addons/signal_fish/signal_fish_config.gd': b'config\n',
        'addons/signal_fish/webrtc/sf_webrtc_mesh.gd': b'mesh\n',
    }
    if missing is not None:
        del files[missing]
    archive_format = tarfile.PAX_FORMAT if pax_headers else tarfile.DEFAULT_FORMAT
    with tarfile.open(archive, 'w:gz', format=archive_format) as package:
        for index, (relative, data) in enumerate(files.items()):
            entry = tarfile.TarInfo(f'{root_name}/{relative}')
            entry.size = len(data)
            if pax_headers and index == 0:
                entry.pax_headers = pax_headers
            package.addfile(entry, io.BytesIO(data))
        if duplicate:
            relative, data = next(iter(files.items()))
            entry = tarfile.TarInfo(f'{root_name}/{relative}')
            entry.size = len(data)
            package.addfile(entry, io.BytesIO(data))
        if symlink:
            entry = tarfile.TarInfo(f'{root_name}/addons/signal_fish/escape.gd')
            entry.type = tarfile.SYMTYPE
            entry.linkname = '/etc/passwd'
            package.addfile(entry)
        if unsafe:
            entry = tarfile.TarInfo(f'{root_name}/../escape.gd')
            entry.size = 1
            package.addfile(entry, io.BytesIO(b'x'))
        if extra is not None:
            kind, name, data = extra
            entry = tarfile.TarInfo(name)
            if kind == 'file':
                entry.size = len(data)
                package.addfile(entry, io.BytesIO(data))
            elif kind == 'symlink':
                entry.type = tarfile.SYMTYPE
                entry.linkname = data
                package.addfile(entry)
            elif kind == 'hardlink':
                entry.type = tarfile.LNKTYPE
                entry.linkname = data
                package.addfile(entry)
            elif kind == 'fifo':
                entry.type = tarfile.FIFOTYPE
                package.addfile(entry)
            elif kind == 'sparse':
                entry.type = tarfile.GNUTYPE_SPARSE
                package.addfile(entry)
            else:
                raise ValueError('unknown SDK archive member kind: ' + kind)
    return archive


def sdk_manifest(archive, root_name='sdk-root'):
    return {
        'sources': {
            'sdk': {
                'root': root_name,
                'archive': {
                    'algorithm': 'sha256',
                    'digest': hashlib.sha256(archive.read_bytes()).hexdigest(),
                    'url': 'https://invalid.example/sdk.tar.gz',
                },
            },
        },
    }


def tree_snapshot(root):
    entries = {}
    for path in sorted(root.rglob('*')):
        relative = path.relative_to(root).as_posix()
        if path.is_symlink():
            entries[relative] = ('link', str(path.readlink()))
        elif path.is_dir():
            entries[relative] = ('dir',)
        elif path.is_file():
            entries[relative] = ('file', path.read_bytes())
        else:
            entries[relative] = ('other',)
    return entries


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

    def test_fetch_sdk_installs_verified_pinned_archive_into_fresh_or_existing_project(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            archive = sdk_archive(root)
            manifest = sdk_manifest(archive)
            fresh = root / 'fresh'
            with mock.patch.object(installer.fetch, 'load_manifest', return_value=manifest), \
                    mock.patch.object(installer.fetch, 'fetch', return_value=archive) as download:
                installer.main(['--project', str(fresh), '--fetch-sdk'])
            download.assert_called_once_with(
                manifest['sources']['sdk']['archive'], 'sdk.tar.gz', False,
                cache=installer.fetch.CACHE, max_bytes=installer.MAX_ARCHIVE_BYTES,
            )
            sdk = fresh / 'addons/signal_fish'
            self.assertEqual((sdk / 'LICENSE').read_text(encoding='utf-8'), 'license\n')
            self.assertEqual((sdk / 'signal_fish_client.gd').read_text(encoding='utf-8'), 'client\n')
            self.assertEqual((sdk / 'webrtc/sf_webrtc_mesh.gd').read_text(encoding='utf-8'), 'mesh\n')
            self.assertFalse((fresh / 'sdk-root').exists())
            existing = root / 'existing'
            installer.create_project(existing, include_runtime=False)
            with mock.patch.object(installer.fetch, 'load_manifest', return_value=manifest), \
                    mock.patch.object(installer.fetch, 'fetch', return_value=archive):
                installer.main(['--project', str(existing), '--fetch-sdk'])
            self.assertTrue((existing / 'addons/signal_fish/LICENSE').is_file())

    def test_sdk_archive_controls_fail_before_writing(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            cases = []
            valid = sdk_archive(root)
            wrong_digest = sdk_manifest(valid)
            wrong_digest['sources']['sdk']['archive']['digest'] = '0' * 64
            cases.append(('digest', valid, wrong_digest, 'digest mismatch'))
            wrong_root = sdk_archive(root, root_name='other')
            cases.append(('root', wrong_root, sdk_manifest(wrong_root), 'unexpected root'))
            linked = sdk_archive(root, root_name='linked', symlink=True)
            cases.append(('symlink', linked, sdk_manifest(linked, 'linked'), 'nonregular entry'))
            duplicated = sdk_archive(root, root_name='duplicate', duplicate=True)
            cases.append(('duplicate', duplicated, sdk_manifest(duplicated, 'duplicate'), 'duplicate entry'))
            unsafe = sdk_archive(root, root_name='unsafe', unsafe=True)
            cases.append(('unsafe', unsafe, sdk_manifest(unsafe, 'unsafe'), 'unsafe native archive entry'))
            incomplete = sdk_archive(root, root_name='incomplete', missing='addons/signal_fish/LICENSE')
            cases.append(('incomplete', incomplete, sdk_manifest(incomplete, 'incomplete'), 'SDK installation is incomplete'))
            corrupt = root / 'corrupt-sdk.tar.gz'
            corrupt.write_bytes(b'not a tar archive')
            cases.append(('corrupt', corrupt, sdk_manifest(corrupt), 'invalid tar stream'))
            valid_bytes = valid.read_bytes()
            raw = gzip.decompress(valid_bytes)
            end = (len(raw.rstrip(b'\0')) + 511) & ~511
            bad_end = root / 'bad-end-sdk.tar.gz'
            bad_end.write_bytes(gzip.compress(raw[:end] + b'X' * 1024 + raw[end + 1024:], mtime=0))
            cases.append(('bad-end', bad_end, sdk_manifest(bad_end), 'invalid tar header'))
            truncated = root / 'truncated-sdk.tar.gz'
            truncated.write_bytes(valid_bytes[:-5])
            cases.append(('truncated-gzip', truncated, sdk_manifest(truncated), 'not readable'))
            trailing_gzip = root / 'trailing-sdk.tar.gz'
            trailing_gzip.write_bytes(valid_bytes + b'JUNK')
            cases.append(('trailing-gzip', trailing_gzip, sdk_manifest(trailing_gzip), 'not readable'))
            for root_name, kind, extra_name, payload, message in (
                ('hardlink', 'hardlink', 'hardlink/addons/signal_fish/link.gd', 'hardlink/addons/signal_fish/LICENSE', 'nonregular entry'),
                ('fifo', 'fifo', 'fifo/addons/signal_fish/fifo.gd', None, 'nonregular entry'),
                ('sparse-entry', 'sparse', 'sparse-entry/addons/signal_fish/sparse.gd', None, 'nonregular entry'),
                ('backslash', 'file', 'backslash\\escape.gd', b'x', 'unsafe native archive entry'),
                ('absolute', 'file', '/escape.gd', b'x', 'unsafe native archive entry'),
                ('case-alias', 'file', 'case-alias/Addons/signal_fish/LICENSE', b'other\n', 'duplicate entry'),
                ('trailing-space', 'file', 'trailing-space/addons/signal_fish/LICENSE ', b'x', 'unsafe native archive entry'),
            ):
                archive = sdk_archive(root, root_name=root_name, extra=(kind, extra_name, payload))
                cases.append((root_name, archive, sdk_manifest(archive, root_name), message))
            sparse_map = sdk_archive(root, root_name='sparse-map', pax_headers={'GNU.sparse.map': '0,5000000'})
            cases.append(('sparse-map', sparse_map, sdk_manifest(sparse_map, 'sparse-map'), 'unsupported metadata'))
            native = native_archive(root)
            for label, archive, manifest, message in cases:
                with self.subTest(label=label):
                    project = root / f'game-{label}'
                    installer.create_project(project, include_runtime=False)
                    marker = project / 'marker.txt'
                    marker.write_text('keep', encoding='utf-8')
                    for directory in ('addons/fortress_rollback', 'addons/fortress_native'):
                        target = project / directory
                        target.mkdir(parents=True, exist_ok=True)
                        (target / 'stale.txt').write_text('keep', encoding='utf-8')
                    before = tree_snapshot(project)
                    with mock.patch.object(installer.fetch, 'load_manifest', return_value=manifest), \
                            mock.patch.object(installer.fetch, 'fetch', return_value=archive):
                        with self.assertRaisesRegex(ValueError, message):
                            installer.main(['--project', str(project), '--native-addon', str(native), '--fetch-sdk'])
                    self.assertEqual(tree_snapshot(project), before)
                    fresh = root / f'fresh-{label}'
                    with mock.patch.object(installer.fetch, 'load_manifest', return_value=manifest), \
                            mock.patch.object(installer.fetch, 'fetch', return_value=archive):
                        with self.assertRaisesRegex(ValueError, message):
                            installer.main(['--project', str(fresh), '--native-addon', str(native), '--fetch-sdk'])
                    self.assertFalse(fresh.exists())

    def test_sdk_archive_size_count_metadata_and_expanded_limits(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            valid = sdk_archive(root)
            manifest = sdk_manifest(valid)
            pax = sdk_archive(root, root_name='pax-limit', pax_headers={'comment': 'x' * 64})
            cases = (
                ('archive-size', {'MAX_ARCHIVE_BYTES': 16}, valid, manifest, 'exceeds the 16-byte limit'),
                ('entries', {'MAX_ENTRIES': 2}, valid, manifest, 'more than 2 entries'),
                ('member-size', {'MAX_MEMBER_BYTES': 4}, valid, manifest, 'entry exceeds the size limit'),
                ('expanded-size', {'MAX_UNCOMPRESSED_BYTES': 512}, valid, manifest, 'expands beyond the 512-byte limit'),
                ('metadata-size', {'MAX_SDK_METADATA_BYTES': 16}, pax, sdk_manifest(pax, 'pax-limit'), 'metadata exceeds the size limit'),
            )
            for label, patches, archive, archive_manifest, message in cases:
                with self.subTest(label=label):
                    project = root / f'limit-{label}'
                    with ExitStack() as stack:
                        stack.enter_context(mock.patch.object(installer.fetch, 'load_manifest', return_value=archive_manifest))
                        stack.enter_context(mock.patch.object(installer.fetch, 'fetch', return_value=archive))
                        for name, value in patches.items():
                            stack.enter_context(mock.patch.object(installer, name, value))
                        with self.assertRaisesRegex(ValueError, message):
                            installer.main(['--project', str(project), '--fetch-sdk'])
                    self.assertFalse(project.exists())

    def test_fetch_sdk_failure_and_invalid_flag_combinations_leave_project_unmodified(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            archive = sdk_archive(root)
            project = root / 'game'
            installer.create_project(project, include_runtime=False)
            marker = project / 'marker.txt'
            marker.write_text('keep', encoding='utf-8')
            for directory in ('addons/fortress_rollback', 'addons/fortress_native'):
                target = project / directory
                target.mkdir(parents=True, exist_ok=True)
                (target / 'stale.txt').write_text('keep', encoding='utf-8')
            before = tree_snapshot(project)
            with mock.patch.object(installer.fetch, 'load_manifest', return_value=sdk_manifest(archive)), \
                    mock.patch.object(installer.fetch, 'fetch', side_effect=OSError('download failed')):
                with self.assertRaisesRegex(OSError, 'download failed'):
                    installer.main(['--project', str(project), '--fetch-sdk'])
            self.assertEqual(tree_snapshot(project), before)
            with mock.patch.object(installer.fetch, 'load_manifest', return_value=sdk_manifest(archive)), \
                    mock.patch.object(installer.fetch, 'fetch', side_effect=OSError('download failed')):
                with self.assertRaisesRegex(OSError, 'download failed'):
                    installer.main(['--project', str(project), '--native-addon', str(native_archive(root)), '--fetch-sdk'])
            self.assertEqual(tree_snapshot(project), before)
            sdk = make_sdk(root)
            with self.assertRaises(SystemExit), redirect_stderr(io.StringIO()):
                installer.main(['--project', str(project), '--sdk', str(sdk), '--fetch-sdk'])
            with self.assertRaises(SystemExit), redirect_stderr(io.StringIO()):
                installer.main(['--server-source', str(root), '--fetch-sdk'])
            self.assertEqual((project / 'addons/signal_fish').exists(), False)
            installed = root / 'installed'
            installer.create_project(installed, include_runtime=False)
            installer.install_sdk(installed, sdk)
            tree = tree_snapshot(installed)
            with mock.patch.object(installer.fetch, 'fetch') as download:
                with self.assertRaisesRegex(ValueError, 'SDK destination already exists'):
                    installer.main(['--project', str(installed), '--fetch-sdk'])
            download.assert_not_called()
            self.assertEqual(tree_snapshot(installed), tree)

    def test_fetch_sdk_reuses_verified_cache_and_rejects_corrupt_cache(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            archive = sdk_archive(root)
            manifest = sdk_manifest(archive)
            cache = root / 'cache'
            with mock.patch.object(installer.fetch, 'CACHE', cache), \
                    mock.patch.object(installer.fetch, 'load_manifest', return_value=manifest), \
                    mock.patch.object(installer.fetch.urllib.request, 'urlopen',
                                      return_value=io.BytesIO(archive.read_bytes())) as network:
                miss = root / 'miss'
                installer.main(['--project', str(miss), '--fetch-sdk'])
                network.assert_called_once()
            self.assertTrue((miss / 'addons/signal_fish/LICENSE').is_file())
            with mock.patch.object(installer.fetch, 'CACHE', cache), \
                    mock.patch.object(installer.fetch, 'load_manifest', return_value=manifest), \
                    mock.patch.object(installer.fetch.urllib.request, 'urlopen',
                                      side_effect=AssertionError('network used on cache hit')):
                hit = root / 'hit'
                installer.main(['--project', str(hit), '--fetch-sdk'])
            self.assertTrue((hit / 'addons/signal_fish/LICENSE').is_file())
            cached = cache / 'downloads/sdk.tar.gz'
            self.assertTrue(cached.is_file())
            cached.write_bytes(b'corrupt')
            with mock.patch.object(installer.fetch, 'CACHE', cache), \
                    mock.patch.object(installer.fetch, 'load_manifest', return_value=manifest), \
                    mock.patch.object(installer.fetch.urllib.request, 'urlopen',
                                      side_effect=AssertionError('network used for corrupt cache')):
                corrupt = root / 'corrupt-cache'
                with self.assertRaisesRegex(ValueError, 'digest mismatch'):
                    installer.main(['--project', str(corrupt), '--fetch-sdk'])
                self.assertFalse(corrupt.exists())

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
