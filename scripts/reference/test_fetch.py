"""Value: corrupt/missing/hostile pins must not become trusted oracle sources."""
from contextlib import chdir
import copy
import hashlib
import io
import json
from pathlib import Path
import shutil
import tempfile
import tarfile
import os
import sys
import unittest
from unittest.mock import patch
import subprocess
import zipfile
import urllib.error
import run as rust_runner
import godot_smoke as godot_runner
from browser import local_stun as stun_fixture
import native_online_probe as native_online_runner
from package_addon import snapshot as runtime_snapshot
from test_native_archive import native_members

from fetch import MANIFEST, fetch, load_manifest, sources
from run import semantic
from godot_smoke import run as engine_command
from signalfish_probe import inventory


class ReferenceContracts(unittest.TestCase):
    def test_manifest_rejects_missing_sha_and_digest(self):
        original = json.loads(MANIFEST.read_text())
        for field, value in [('revision', ''), ('revision', 'main'), ('digest', 'bad')]:
            with self.subTest(field=field, value=value), tempfile.TemporaryDirectory() as folder:
                data = copy.deepcopy(original)
                target = data['sources']['fortress']
                if field == 'digest':
                    target = target['archive']
                target[field] = value
                path = Path(folder) / 'pins.json'
                path.write_text(json.dumps(data))
                with self.assertRaises(ValueError):
                    load_manifest(path)

    def test_offline_missing_corrupt_and_valid_cache(self):
        with tempfile.TemporaryDirectory() as folder:
            cache = Path(folder)
            pin = {'algorithm': 'sha256', 'digest': hashlib.sha256(b'valid').hexdigest(),
                   'url': 'https://invalid.example/never-contacted'}
            with self.assertRaises(FileNotFoundError):
                fetch(pin, 'artifact', offline=True, cache=cache)
            path = cache / 'downloads/artifact'
            path.write_bytes(b'corrupt')
            with self.assertRaisesRegex(ValueError, 'digest mismatch'):
                fetch(pin, 'artifact', offline=True, cache=cache)
            path.write_bytes(b'valid')
            self.assertEqual(fetch(pin, 'artifact', offline=True, cache=cache), path)

    def test_repository_artifact_is_authoritative_even_with_warm_cache(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            fixture = root / 'reviewed.jar'
            fixture.write_bytes(b'reviewed')
            pin = {'algorithm': 'sha256', 'digest': hashlib.sha256(b'reviewed').hexdigest(),
                   'url': 'https://invalid.example/provenance-only', 'repository_path': 'reviewed.jar'}
            with patch('fetch.ROOT', root), patch('urllib.request.urlopen') as network:
                cached = fetch(pin, 'artifact', offline=True, cache=root / 'cache')
                self.assertEqual(cached.read_bytes(), b'reviewed')
                fixture.write_bytes(b'changed')
                with self.assertRaisesRegex(ValueError, 'digest mismatch'):
                    fetch(pin, 'artifact', cache=root / 'cache')
                fixture.unlink()
                with self.assertRaises(FileNotFoundError):
                    fetch(pin, 'artifact', offline=True, cache=root / 'cache')
                network.assert_not_called()

    # Value: protects=reference availability under transient runner network failures; fails_when=a dropped
    # connection fails a pinned download a retry would complete, retries mask a deterministic digest mismatch,
    # or exhaustion never surfaces the original error; seam=fetch.py urlopen and backoff sleep
    def test_transient_download_failures_are_retried_and_deterministic_ones_are_not(self):
        payload = b'pinned artifact'
        pin = {'algorithm': 'sha256', 'digest': hashlib.sha256(payload).hexdigest(), 'url': 'https://invalid.example/artifact'}
        with tempfile.TemporaryDirectory() as folder:
            responses = [urllib.error.URLError(OSError(101, 'Network is unreachable')), ConnectionResetError('dropped'), io.BytesIO(payload)]
            with patch('fetch.ROOT', Path(folder)), patch('fetch.time.sleep') as paused, \
                    patch('urllib.request.urlopen', side_effect=responses) as network:
                cached = fetch(pin, 'artifact', cache=Path(folder) / 'cache')
            self.assertEqual(cached.read_bytes(), payload)
            self.assertEqual(network.call_count, 3)
            self.assertEqual([call.args[0] for call in paused.call_args_list], [10, 20])
        bad = {'algorithm': 'sha256', 'digest': hashlib.sha256(b'other').hexdigest(), 'url': pin['url']}
        with tempfile.TemporaryDirectory() as folder:
            with patch('fetch.ROOT', Path(folder)), patch('fetch.time.sleep') as paused, \
                    patch('urllib.request.urlopen', return_value=io.BytesIO(payload)) as network:
                with self.assertRaisesRegex(ValueError, 'digest mismatch'):
                    fetch(bad, 'artifact', cache=Path(folder) / 'cache')
            network.assert_called_once()
            paused.assert_not_called()
        with tempfile.TemporaryDirectory() as folder:
            with patch('fetch.ROOT', Path(folder)), patch('fetch.time.sleep') as paused, \
                    patch('urllib.request.urlopen', side_effect=urllib.error.URLError('unreachable')) as network:
                with self.assertRaises(urllib.error.URLError):
                    fetch(pin, 'artifact', cache=Path(folder) / 'cache')
            self.assertEqual(network.call_count, 4)
            self.assertEqual([call.args[0] for call in paused.call_args_list], [10, 20, 30])

    def test_download_limit_rejects_oversized_stream_before_completion(self):
        payload = b'x' * 64
        pin = {'algorithm': 'sha256', 'digest': hashlib.sha256(payload).hexdigest(),
               'url': 'https://invalid.example/artifact'}

        class TrackingResponse:
            def __init__(self):
                self.reads = 0

            def __enter__(self):
                return self

            def __exit__(self, *_args):
                return False

            def read(self, size=-1):
                self.reads += 1
                if self.reads > 1:
                    raise AssertionError('fetch read past the bounded chunk')
                return b'x' * size

        with tempfile.TemporaryDirectory() as folder:
            cache = Path(folder) / 'cache'
            response = TrackingResponse()
            with patch('fetch.ROOT', Path(folder)), patch('urllib.request.urlopen', return_value=response) as network:
                with self.assertRaisesRegex(ValueError, 'exceeds the 16-byte limit'):
                    fetch(pin, 'artifact', cache=cache, max_bytes=16)
            self.assertEqual(response.reads, 1)
            self.assertEqual(network.call_count, 1)
            self.assertEqual(list((cache / 'downloads').iterdir()), [])
            with patch('fetch.ROOT', Path(folder)), patch('urllib.request.urlopen', return_value=io.BytesIO(payload)):
                cached = fetch(pin, 'exact', cache=cache, max_bytes=len(payload))
            self.assertEqual(cached.read_bytes(), payload)

    def test_verified_extraction_retains_mtimes_and_repairs_all_cache_mutations(self):
        # Value: verified warm sources avoid rebuilds; byte, mode, extra/missing and symlink mutations still repair.
        with tempfile.TemporaryDirectory() as folder:
            cache = Path(folder)
            seed = cache / 'seed'
            seed.mkdir()
            (seed / 'Cargo.lock').write_bytes(b'lock')
            (seed / 'source.rs').write_bytes(b'original')
            archive = cache / 'downloads/fortress.tar.gz'
            archive.parent.mkdir()
            with tarfile.open(archive, 'w:gz') as package:
                package.add(seed, arcname='pinned')
            data = {'sources': {'fortress': {'root': 'pinned', 'revision': '0' * 40,
                    'archive': {'algorithm': 'sha256', 'digest': hashlib.sha256(archive.read_bytes()).hexdigest()}}},
                    'rust': {'lockfile_sha256': hashlib.sha256(b'lock').hexdigest()}}
            tree = sources(data, True, cache)['fortress']
            original = (tree / 'source.rs').stat().st_mtime_ns
            sources(data, True, cache)
            self.assertEqual((tree / 'source.rs').stat().st_mtime_ns, original)
            for mutation in ('bytes', 'mode', 'extra', 'missing', 'symlink'):
                with self.subTest(mutation=mutation):
                    source = tree / 'source.rs'
                    if mutation == 'bytes':
                        source.write_bytes(b'corrupt!')
                    elif mutation == 'mode':
                        source.chmod(0o755)
                    elif mutation == 'extra':
                        (tree / 'injected.rs').write_bytes(b'hostile')
                    elif mutation == 'missing':
                        source.unlink()
                    else:
                        source.unlink()
                        source.symlink_to(seed / 'source.rs')
                    sources(data, True, cache)
                    self.assertEqual(source.read_bytes(), b'original')
                    self.assertEqual(source.stat().st_mode, (seed / 'source.rs').stat().st_mode)
                    self.assertFalse(source.is_symlink())
                    self.assertFalse((tree / 'injected.rs').exists())

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux executable-in-use regression')
    def test_engine_preparation_preserves_live_process_and_repairs_corruption(self):
        # Value: protects=shared editor preparation; fails_when=extract truncates executing inode; why_new=only source caches tested; seam=launcher I/O.
        class Prepared(Exception):
            pass

        for corrupt in (False, True):
            with self.subTest(corrupt=corrupt), tempfile.TemporaryDirectory() as folder:
                cache = Path(folder)
                arch = {'aarch64': 'arm64', 'x86_64': 'x86_64'}[godot_runner.platform.machine()]
                name = f'Godot_v4.3-stable_linux.{arch}'
                editor = cache / 'editors/4.3' / name
                editor.parent.mkdir(parents=True)
                payload = Path(shutil.which('sleep')).read_bytes()
                expected = payload + b'verified-extension' if corrupt else payload
                editor.write_bytes(payload)
                editor.chmod(0o755)
                archive = cache / 'editor.zip'
                with zipfile.ZipFile(archive, 'w') as package:
                    package.writestr(name, expected)
                manifest = load_manifest()
                pin = {'algorithm': 'sha256', 'digest': hashlib.sha256(archive.read_bytes()).hexdigest()}
                manifest['artifacts'][name + '.zip'] = pin
                original = editor.stat()
                process = subprocess.Popen([str(editor), '1'])
                try:
                    self.assertIsNone(process.poll())
                    with patch.object(godot_runner, 'CACHE', cache), patch.object(godot_runner, 'load_manifest', return_value=manifest), \
                            patch.object(godot_runner, 'fetch', return_value=archive), patch.object(godot_runner, 'run', side_effect=Prepared), \
                            patch.object(sys, 'argv', ['smoke', '--offline', '--version', '4.3']):
                        with self.assertRaises(Prepared):
                            godot_runner.main()
                    self.assertEqual(editor.read_bytes(), expected)
                    prepared = editor.stat()
                    self.assertEqual(prepared.st_mode & 0o7777, 0o755)
                    self.assertEqual(prepared.st_ino == original.st_ino, not corrupt)
                    if not corrupt:
                        self.assertEqual(prepared.st_ctime_ns, original.st_ctime_ns)
                    self.assertEqual(process.wait(timeout=5), 0)
                    self.assertEqual(subprocess.run([str(editor), '0'], timeout=5).returncode, 0)
                finally:
                    if process.poll() is None:
                        process.terminate()
                        process.wait(timeout=5)

    def test_zip_preparation_checks_members_modes_and_concurrent_publication(self):
        # Value: protects=immutable shared tool cache; fails_when=trust uses timestamps or writes live inodes; why_new=source cache is a separate path; seam=none.
        from concurrent.futures import ThreadPoolExecutor
        from fetch import prepare_zip

        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            archive, installation = root / 'tools.zip', root / 'installed'
            member = zipfile.ZipInfo('nested/tool')
            member.external_attr = 0o100755 << 16
            with zipfile.ZipFile(archive, 'w') as package:
                package.writestr(member, b'verified')
            with ThreadPoolExecutor(max_workers=2) as workers:
                list(workers.map(lambda _: prepare_zip(archive, installation), range(2)))
            tool = installation / member.filename
            self.assertEqual(tool.read_bytes(), b'verified')
            self.assertEqual(tool.stat().st_mode & 0o777, 0o755)
            original = tool.stat()
            prepare_zip(archive, installation)
            self.assertEqual((tool.stat().st_ino, tool.stat().st_mtime_ns), (original.st_ino, original.st_mtime_ns))
            for altered_mode in (0o644, 0o4755, 0o2755, 0o1755):
                tool.chmod(altered_mode)
                prepare_zip(archive, installation)
                self.assertEqual(tool.stat().st_mode & 0o7777, 0o755)
            tool.write_bytes(b'corrupt!')
            tool.chmod(0o644)
            prepare_zip(archive, installation)
            self.assertEqual(tool.read_bytes(), b'verified')
            self.assertEqual(tool.stat().st_mode & 0o777, 0o755)
            tool.unlink()
            tool.symlink_to(archive)
            with self.assertRaisesRegex(ValueError, 'symlinked'):
                prepare_zip(archive, installation)
            tool.unlink()
            self.assertEqual(list(tool.parent.iterdir()), [])
            for name in ('../escape', '/absolute'):
                with self.subTest(name=name):
                    with zipfile.ZipFile(archive, 'w') as package:
                        package.writestr(name, b'hostile')
                    with self.assertRaisesRegex(ValueError, 'unsafe'):
                        prepare_zip(archive, installation)

    def test_runner_rejects_empty_failed_or_ignored_selection(self):
        for output in ('running 0 tests', 'test regression ... FAILED', 'test regression ... ignored', 'test partial ... ok',
                       'running 2 tests\ntest partial ... ok\ntest result: ok. 1 passed; 0 failed; 0 ignored; 0 measured;'):
            with self.subTest(output=output), self.assertRaises(ValueError):
                semantic(output)
        output = 'running 1 test\ntest real_contract ... ok\ntest result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out;\n'
        self.assertEqual(semantic(output), [('real_contract', 'ok')])

    def test_expected_panic_is_a_completed_passing_test(self):
        output = 'running 1 test\ntest panic_contract - should panic ... ok\ntest result: ok. 1 passed; 0 failed; 0 ignored; 0 measured;\n'
        self.assertEqual(semantic(output), [('panic_contract', 'ok')])

    def test_engine_rejects_zero_exit_script_error_and_nonzero_tool(self):
        # Godot can print a script/export failure while exiting zero.
        with tempfile.TemporaryDirectory() as folder:
            log = Path(folder) / 'engine.log'
            for script in ["print('SCRIPT ERROR: invalid script')", "print('ERROR: failed export'); raise SystemExit(0)", "raise SystemExit(7)"]:
                with self.subTest(script=script), self.assertRaises(RuntimeError):
                    engine_command([sys.executable, '-c', script], os.environ.copy(), log)
            output = engine_command([sys.executable, '-c', "print('FORTRESS_BASELINE_SMOKE_OK:78563412')"], os.environ.copy(), log)
            self.assertIn('FORTRESS_BASELINE_SMOKE_OK:78563412', output)

    def test_failed_rerun_invalidates_prior_report_and_only_owned_logs(self):
        for module, report_name, owned_log, other_log in [
            (rust_runner, 'rust-baseline.json', 'queue-2.log', 'godot-4.3-browser.log'),
            (godot_runner, 'godot-baseline.json', 'godot-4.3-browser.log', 'queue-2.log'),
        ]:
            for stage in ('manifest', 'tool', 'later'):
                with self.subTest(runner=module.__name__, stage=stage), tempfile.TemporaryDirectory() as folder:
                    cache = Path(folder)
                    results = cache / 'results'
                    results.mkdir()
                    (results / report_name).write_text('{"status":"passed"}')
                    (results / owned_log).write_text('OLD_SUCCESS')
                    (results / other_log).write_text('OTHER_RUNNER')
                    argv = ['runner', '--offline']
                    if module is rust_runner:
                        argv += ['--output', str(results)]
                    with patch.object(module, 'CACHE', cache), patch.object(sys, 'argv', argv):
                        if stage == 'manifest':
                            with patch.object(module, 'load_manifest', side_effect=ValueError('invalid manifest')):
                                with self.assertRaises(ValueError):
                                    module.main()
                        elif module is rust_runner:
                            cargo = cache / 'cargo/bin/cargo'
                            if stage == 'later':
                                cargo.parent.mkdir(parents=True)
                                cargo.write_text('#!/bin/sh\ncase "$*" in *--version*) echo "cargo 1.99.1";; *) echo "INJECTED_TOOL_FAILURE"; exit 7;; esac\n')
                                cargo.chmod(0o755)
                            with patch.object(module, 'sources', return_value={'fortress': cache}):
                                with self.assertRaises(RuntimeError if stage == 'later' else FileNotFoundError):
                                    module.main()
                            if stage == 'later':
                                self.assertIn('INJECTED_TOOL_FAILURE', (results / 'queue-1.log').read_text())
                        elif stage == 'tool':
                            with patch.object(module, 'fetch', side_effect=FileNotFoundError('tool unavailable')):
                                with self.assertRaises(FileNotFoundError):
                                    module.main()
                        else:
                            # A real process passes --version/import, then fails its first probe.
                            archive = cache / 'editor.zip'
                            arch = {'aarch64': 'arm64', 'x86_64': 'x86_64'}[godot_runner.platform.machine()]
                            with zipfile.ZipFile(archive, 'w') as package:
                                package.writestr(
                                    f'Godot_v4.3-stable_linux.{arch}',
                                    '#!/bin/sh\ncase "$*" in *--version*) echo "4.3.stable.fake";; *) echo "INJECTED_MISSING_MARKER";; esac\n')
                            with patch.object(module, 'fetch', return_value=archive):
                                with self.assertRaises(ValueError):
                                    module.main()
                            self.assertIn('INJECTED_MISSING_MARKER', (results / 'godot-4.3-headless-1.log').read_text())
                    self.assertFalse((results / report_name).exists(), 'prior success survived failed rerun')
                    self.assertFalse((results / owned_log).exists(), 'prior runner log survived failed rerun')
                    self.assertEqual((results / other_log).read_text(), 'OTHER_RUNNER')

    def test_native_online_installs_complete_addon_from_archive(self):
        # Value: protects=Web export installs the distributed runtime; fails_when=checkout masks an incomplete archive; why_new=previous staging copied scripts; seam=archive
        runtime = runtime_snapshot(native_online_runner.ROOT)
        script = 'addons/fortress_rollback/core/native_driver.gd'
        faults = (
            ('none', None),
            ('binary-only', 'native archive runtime differs'),
            ('missing-script', 'native archive runtime differs'),
            ('changed-script', 'native archive runtime differs'),
            ('extra-file', 'native archive runtime differs'),
            ('extra-directory', 'unsupported native archive directory'),
            ('leaked-source', 'unsupported native addon file'),
            ('missing-notice', 'missing required file: NOTICE.txt'),
            ('stale-notice', 'does not name the pinned Fortress revision'),
            ('missing-library', 'missing library'),
        )
        for fault, message in faults:
            with self.subTest(fault=fault), tempfile.TemporaryDirectory() as folder:
                root = Path(folder)
                project = root / 'project'
                project.mkdir()
                addon = root / 'addon.zip'
                members = native_members(native_online_runner.ROOT, 'web')
                if fault == 'binary-only':
                    members = {name: data for name, data in members.items() if not name.startswith('addons/fortress_rollback/')}
                elif fault == 'missing-script':
                    del members[script]
                elif fault == 'changed-script':
                    members[script] = b'changed'
                elif fault == 'extra-file':
                    members['addons/fortress_rollback/dev.gd'] = b'development only'
                elif fault == 'extra-directory':
                    members['addons/fortress_rollback/dev-only/'] = b''
                elif fault == 'leaked-source':
                    members['addons/fortress_native/src/extension.rs'] = b'fn main() {}'
                elif fault == 'missing-notice':
                    del members['addons/fortress_native/NOTICE.txt']
                elif fault == 'stale-notice':
                    members['addons/fortress_native/NOTICE.txt'] = members['addons/fortress_native/NOTICE.txt'].replace(
                        b'25e8020d1a5fd40c4f16b37f97b5ec5329a8566d', b'0' * 40)
                elif fault == 'missing-library':
                    del members['addons/fortress_native/fortress_gdextension_experiment.wasm']
                with zipfile.ZipFile(addon, 'w') as archive:
                    for name, data in members.items():
                        archive.writestr(name, data)
                if fault == 'none':
                    native_online_runner.install_addon(project, addon)
                    self.assertEqual((project / script).read_bytes(), runtime[script])
                    with self.assertRaisesRegex(ValueError, 'native addon directories must be absent'):
                        native_online_runner.install_addon(project, addon)
                else:
                    with self.assertRaisesRegex(ValueError, message):
                        native_online_runner.install_addon(project, addon)
                    self.assertFalse((project / 'addons').exists())

    def test_native_online_prepares_pinned_editor_from_archive(self):
        # Value: protects=cold Web workers start Godot; fails_when=runner assumes the editor is unpacked; why_new=local cache hides it; seam=editor version subprocess
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            cache, output = root / 'cache', root / 'results'
            downloads = cache / 'downloads'
            downloads.mkdir(parents=True)
            arch = {'aarch64': 'arm64', 'x86_64': 'x86_64'}[godot_runner.platform.machine()]
            editor = f'Godot_v4.3-stable_linux.{arch}'
            archive = downloads / (editor + '.zip')
            with zipfile.ZipFile(archive, 'w') as package:
                package.writestr(editor, '#!/bin/sh\necho 4.3.stable.cold-test\n')
            templates = downloads / 'Godot_v4.3-stable_export_templates.tpz'
            templates.write_bytes(b'template fixture')
            manifest = load_manifest()
            for artifact in (archive, templates):
                pin = manifest['artifacts'][artifact.name]
                pin['digest'] = hashlib.new(pin['algorithm'], artifact.read_bytes()).hexdigest()
            pins = root / 'pins.json'
            pins.write_text(json.dumps(manifest), encoding='utf-8')

            def run_tool(command, environment, log):
                if command[0] != 'openssl':
                    return engine_command(command, environment, log)

            def inventory_cold_inputs(files, **options):
                return inventory({key: files[key] for key in ('editor', 'pins')}, **options)

            argv = ['runner', '--version', '4.3', '--cache', str(cache), '--addon', str(root / 'addon.zip'), '--output', str(output)]
            with (patch.object(sys, 'argv', argv),
                  patch.dict(os.environ, FORTRESS_PLAYWRIGHT_PACKAGE='unused', FORTRESS_CHROMIUM_EXECUTABLE='unused'),
                  patch.object(native_online_runner, 'MANIFEST', pins),
                  patch.object(native_online_runner, 'inventory', side_effect=inventory_cold_inputs),
                  patch.object(native_online_runner, 'run', side_effect=run_tool),
                  patch.object(native_online_runner, 'stage_export', side_effect=RuntimeError('editor ready'))):
                self.assertFalse((cache / 'editors').exists())
                with self.assertRaisesRegex(RuntimeError, 'editor ready'):
                    native_online_runner.main()
            self.assertIn('4.3.stable.cold-test', (output / 'version.log').read_text())

    def test_native_online_requires_the_post_fault_history_and_all_peers(self):
        # Value: protects=receipt covers each peer's post-fault samples; fails_when=short prefix, duplicate peer or excess accepted; why_new=variable prefix; seam=receipt
        for frames, indices, count, expected in (
                ([36, 36, 39, 39], [0, 1, 2, 3], 41, None),
                ([36, 36, 39, 39], [0, 1, 2, 3], 40, 'incomplete browser evidence'),
                ([126, 126, 126, 126], [0, 1, 2, 3], 128, None),
                ([126, 126, 126, 127], [0, 1, 2, 3], 129, 'invalid post-fault frame boundary'),
                ([39, 39, 39, 39], [0, 1, 2, 2], 41, 'incomplete post-fault frame boundary')):
            with self.subTest(frames=frames, indices=indices, count=count):
                evidence = {'passed': True, 'route': 'mesh-close', 'players': 4, 'compared_frames': count,
                            'afterClose': [{'index': index, 'frame': frame} for index, frame in zip(indices, frames)],
                            'browser_peers': [{'index': i, 'name': 'chromium', 'version': '1'} for i in range(4)]}
                if expected is None:
                    native_online_runner.validate_cell(evidence, 'mesh-close', 4, ('chromium',))
                else:
                    with self.assertRaisesRegex(ValueError, expected):
                        native_online_runner.validate_cell(evidence, 'mesh-close', 4, ('chromium',))

    def test_native_online_rejects_incomplete_or_wrong_browser_composition(self):
        # Value: protects=mixed room evidence; fails_when=missing, duplicate or wrong peer identity passes; why_new=browser selection; seam=receipt
        pair = ('chromium', 'firefox')
        peers = [{'index': i, 'name': pair[i % 2], 'version': '1'} for i in range(4)]
        evidence = {'passed': True, 'route': 'mesh-startup', 'players': 4, 'compared_frames': 40, 'browser_peers': peers}
        native_online_runner.validate_cell(evidence, 'mesh-startup', 4, pair)
        for wrong in (None, peers[:-1], [None, *peers[1:]], [{**peer, 'name': 'chromium'} for peer in peers],
                      [{**peers[0], 'version': ''}, *peers[1:]], [peers[0], peers[1], peers[1], peers[3]]):
            with self.subTest(peers=wrong), self.assertRaisesRegex(ValueError, 'wrong browser composition'):
                native_online_runner.validate_cell({**evidence, 'browser_peers': wrong}, 'mesh-startup', 4, pair)

    def test_stun_readiness_requires_a_udp_binding(self):
        # Value: protects=STUN evidence; fails_when=TCP-only, delayed UDP startup, silent UDP or fake mapped address qualifies; why_new=browser STUN fixture; seam=actual socket
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            script = f'#!{sys.executable}\n' + r'''
import ipaddress, socket, struct, sys, time
port = int(next(arg.split("=")[1] for arg in sys.argv if arg.startswith("--listening-port=")))
address = ("127.0.0.1", port)
with socket.create_server(address) as server, socket.socket(type=socket.SOCK_DGRAM) as udp:
    if not sys.argv[0].endswith("tcp-only"):
        if sys.argv[0].endswith("delayed-udp"):
            time.sleep(0.5)
        udp.bind(address)
        server.accept()[0].close()
        if sys.argv[0].endswith("silent-udp"):
            while True:
                server.accept()[0].close()
        request, sender = udp.recvfrom(2048)
        mapped = struct.pack("!BBHI", 0, 1, sender[1] ^ 0x2112, int(ipaddress.IPv4Address(sender[0])) ^ 0x2112A442)
        if sys.argv[0].endswith("empty-mapping"):
            mapped = b""
        elif sys.argv[0].endswith("wrong-mapping"):
            mapped = mapped[:-1] + bytes([mapped[-1] ^ 1])
        reply = struct.pack("!HH", 0x0101, 4 + len(mapped)) + request[4:20] + struct.pack("!HH", 0x0020, len(mapped)) + mapped
        udp.sendto(reply, sender)
    while True:
        server.accept()[0].close()
'''
            with patch.object(stun_fixture, 'stun_address', return_value='127.0.0.1'):
                for name in ('tcp-only', 'empty-mapping', 'wrong-mapping', 'valid-mapping', 'delayed-udp', 'silent-udp'):
                    with self.subTest(name=name):
                        tool = root / name
                        tool.write_text(script, encoding='utf-8')
                        tool.chmod(0o700)
                        if name in ('valid-mapping', 'delayed-udp'):
                            search = root / 'search'
                            search.mkdir(exist_ok=True)
                            wrong_tool = search / name
                            wrong_tool.write_text('#!/bin/sh\necho WRONG_STUN_EXECUTABLE\nexit 1\n', encoding='utf-8')
                            wrong_tool.chmod(0o700)
                            with chdir(root), patch.dict(os.environ, {'PATH': str(search)}), \
                                    stun_fixture.local_stun(Path(name), root, root / 'stun.log') as endpoint:
                                self.assertRegex(endpoint, r'^stun:127\.0\.0\.1:[0-9]+$')
                        else:
                            with self.assertRaisesRegex(ValueError, 'STUN Binding'), stun_fixture.local_stun(tool, root, root / 'stun.log'):
                                pass

    def test_native_online_invalidates_receipt_before_manifest_load(self):
        # Value: a missing or malformed pins file cannot leave a stale browser qualification result.
        for error in (FileNotFoundError, json.JSONDecodeError):
            with self.subTest(error=error), tempfile.TemporaryDirectory() as folder:
                root = Path(folder)
                manifest = root / 'pins.json'
                if error is json.JSONDecodeError:
                    manifest.write_text('{', encoding='utf-8')
                report = root / native_online_runner.REPORT
                log = root / 'mesh-2.log'
                other_log = root / 'unrelated.log'
                report.write_text('{"passed": true}', encoding='utf-8')
                log.write_text('old result', encoding='utf-8')
                other_log.write_text('unrelated', encoding='utf-8')
                argv = ['runner', '--addon', str(root / 'addon.zip'), '--output', str(root)]
                with patch.object(sys, 'argv', argv), patch.object(native_online_runner, 'MANIFEST', manifest):
                    with self.assertRaises(error):
                        native_online_runner.main()
                self.assertFalse(report.exists(), 'stale success survived the manifest failure')
                self.assertFalse(log.exists(), 'old browser log survived the manifest failure')
                self.assertEqual(other_log.read_text(encoding='utf-8'), 'unrelated')

    def test_rejected_launcher_arguments_invalidate_only_the_selected_receipt(self):
        # Launcher: receipt, default output under the copied cache, fixed output. The copy keeps real cache receipts untouched.
        launchers = {'reference/package_audit.py': ('package-audit.json', None, False),
                     'reference/signalfish_live_probe.py': ('signalfish-live.json', None, False),
                     'reference/signalfish_probe.py': ('signalfish-sdk.json', None, False),
                     'reference/signalfish_build_server.py': ('build-receipt.json', None, False),
                     'reference/signalfish_webrtc_probe.py': ('signalfish-webrtc.json', None, False),
                     'reference/native_online_probe.py': ('native-online.json', None, False),
                     'reference/run.py': ('rust-baseline.json', 'results', False),
                     'oracle/launch.py': ('receipt.json', 'results/oracle', False),
                     'oracle/p2p_launch.py': ('receipt.json', 'results/p2p-oracle', False),
                     'oracle/queue_launch.py': ('receipt.json', 'results/queue', False),
                     'oracle/handshake_launch.py': ('receipt.json', 'results/handshake-oracle', False),
                     'reference/ownership_probes.py': ('ownership.json', 'results', True),
                     'reference/godot_smoke.py': ('godot-baseline.json', 'results', True)}
        repository = Path(__file__).resolve().parents[2]
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            for pattern in ('scripts/package_addon.py', 'scripts/host_capacity.py', 'scripts/git_test_environment.py',
                            'scripts/reference/*.py', 'scripts/reference/browser/*.py', 'scripts/oracle/*.py',
                            'experiments/gdextension/*.py', 'addons/fortress_rollback/protocol/*.gd',
                            'docs/reference/pins.json', 'docs/reference/licenses/fortress-LICENSE-MIT'):
                for source in repository.glob(pattern):
                    (root / source.relative_to(repository)).parent.mkdir(parents=True, exist_ok=True)
                    shutil.copyfile(source, root / source.relative_to(repository))
            selected, other = root / 'selected', root / 'other'
            webrtc = ['--server', 'x', '--server-source', 'x', '--build-receipt', 'x', '--online-example', '--browser-pair', 'firefox']
            validation = {'oracle/launch.py': (['--godot', 'godot', '--jobs', '9'], 'receipt.json'),
                          'reference/signalfish_webrtc_probe.py': (webrtc, 'online-example.json'),
                          'reference/native_online_probe.py': (['--addon', 'unused.zip', '--version', 'unknown'], 'native-online.json')}
            for launcher, (receipt, default, fixed) in launchers.items():
                default = default and root / '.cache/reference' / default
                chosen = (lambda directory: default) if fixed else (lambda directory: directory)
                forms = [([f'--output={selected}', '--unknown-option'], chosen(selected), receipt, 2),
                         (['--output', str(other), '--output', str(selected), '--unknown-option'], chosen(selected), receipt, 2),
                         (['--output', str(other), '--unknown-option', '--output'], chosen(other), receipt, 2),
                         (['--unknown-option'], default, receipt, 2), (['--output'], chosen(None), receipt, 2),
                         (['--output=', '--unknown-option'], chosen(None), receipt, 2),
                         (['--help=yes', '--output', str(selected)], chosen(selected), receipt, 2),
                         (['--output', str(selected), '--help'], None, receipt, 0), (['--help'], None, receipt, 0)]
                if launcher in validation:
                    forms.append(([*validation[launcher][0], '--output', str(selected)], selected, validation[launcher][1], 2))
                helps = set()
                for arguments, invalidated, name, code in forms:
                    with self.subTest(launcher=launcher, arguments=arguments):
                        directories = [path for path in (selected, other, default) if path]
                        for directory in directories:
                            directory.mkdir(parents=True, exist_ok=True)
                            for stale in (name, 'unrelated.json'):
                                (directory / stale).write_text('{"passed": true}\n')
                        process = subprocess.run([sys.executable, str(root / 'scripts' / launcher), *arguments], capture_output=True, text=True,
                                                 cwd=folder, timeout=60)
                        self.assertEqual(process.returncode, code, process.stderr)
                        if code == 0:
                            helps.add(process.stdout)
                            self.assertTrue(process.stdout.startswith('usage: ') and not process.stderr)
                        for directory in directories:
                            expected = {'passed': directory != invalidated}
                            self.assertEqual({'passed': json.loads((directory / name).read_text())['passed']}, expected, directory)
                            self.assertEqual((directory / 'unrelated.json').read_text(), '{"passed": true}\n')
                self.assertEqual(len(helps), 1, launcher)

    def test_timeout_replaces_old_log_with_partial_diagnostics(self):
        # The owned launcher must replace a stale success log with the output the
        # command actually flushed before its deadline killed the whole tree.
        script = ("import sys, time\nprint('partial stdout', flush=True)\n"
                  "print('partial stderr', file=sys.stderr)\ntime.sleep(30)")
        for command in (rust_runner.capture, godot_runner.run):
            with self.subTest(command=command.__module__ + ':' + command.__name__), \
                    tempfile.TemporaryDirectory() as folder:
                log = Path(folder) / 'command.log'
                log.write_text('OLD_SUCCESS')
                with self.assertRaises(subprocess.TimeoutExpired):
                    command([sys.executable, '-c', script], os.environ.copy(), log, timeout=2)
                output = log.read_text()
                self.assertIn('partial stdout', output)
                self.assertIn('partial stderr', output)
                self.assertIn('TIMEOUT', output)
                self.assertNotIn('OLD_SUCCESS', output)


if __name__ == '__main__':
    unittest.main()
