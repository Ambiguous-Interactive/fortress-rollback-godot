"""Value: binds real browser claims to selected process versions and alternating peer ownership."""
import copy
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from browser.webrtc_matrix import PAIRS, prepare_webkit, validate_identity, validate_webkit_gtk_inputs, webkit_gtk_inputs, webkit_runtime_version
from fetch import load_manifest
import signalfish_webrtc_probe as probe


class BrowserMatrixIdentity(unittest.TestCase):
    def test_selected_pair_requires_both_pinned_processes_and_each_peer_assignment(self):
        pins = load_manifest()
        versions = {name: pins['browser'][name + '_version'] for name in ('chromium', 'firefox')}
        versions['webkit'] = '27.2'
        for pair in PAIRS.values():
            preferences = {'webgl.force-enabled': True, 'webgl.disabled': False,
                           'toolkit.shutdown.fastShutdownStage': 0} if 'firefox' in pair else None
            original = {'browser': '/'.join(pair), 'firefox_preferences': preferences, 'version': versions[pair[0]],
                        'browsers': [{'name': name, 'version': versions[name]} for name in pair],
                        'records': [{'peers': [{'browser': pair[index % 2], 'display': {'x': index * 80, 'y': 0, 'width': 1280,
                            'height': 720, 'screen_width': 1280, 'screen_height': 1024} if pair[index % 2] == 'firefox' else None}
                            for index in range(count)]} for count in (2, 4, 8)]}
            validate_identity(original, pair, versions)
            if preferences:
                for replacement in (None, False, True, 0.0, 1, 3, '0'):
                    changed = copy.deepcopy(original)
                    if replacement is None:
                        del changed['firefox_preferences']['toolkit.shutdown.fastShutdownStage']
                    else:
                        changed['firefox_preferences']['toolkit.shutdown.fastShutdownStage'] = replacement
                    with self.subTest(pair=pair, shutdown=replacement), self.assertRaisesRegex(ValueError, 'process identities'):
                        validate_identity(changed, pair, versions)
            for field in ('browser', 'version', 'browsers', *(['firefox_preferences'] if preferences else [])):
                changed = copy.deepcopy(original)
                changed[field] = None
                with self.subTest(pair=pair, field=field), self.assertRaises(ValueError):
                    validate_identity(changed, pair, versions)
            changed = copy.deepcopy(original)
            changed['browsers'][1]['version'] = 'unverified'
            with self.assertRaisesRegex(ValueError, 'process identities'):
                validate_identity(changed, pair, versions)
            for room in range(3):
                changed = copy.deepcopy(original)
                changed['records'][room]['peers'][-1]['browser'] = 'firefox' if pair[1] == 'webkit' else 'webkit'
                with self.subTest(pair=pair, room=room), self.assertRaisesRegex(ValueError, 'peer browser'):
                    validate_identity(changed, pair, versions)


class WebKitRuntimeEvidence(unittest.TestCase):
    def test_selects_dedicated_webkit_registry_package_and_executable(self):
        with tempfile.TemporaryDirectory() as temporary:
            cache = Path(temporary)
            module = cache / 'browser/node_modules/playwright-webkit'
            module.mkdir(parents=True)
            registry = module / 'browsers.json'
            registry.write_text(json.dumps({'browsers': [{'name': 'webkit', 'revision': '2388', 'browserVersion': '27.2'}]}))
            expected = {'browser': {'webkit_revision': '2388', 'webkit_registry_sha256': sha256(registry.read_bytes()).hexdigest()}}
            wrapper = cache / 'webkit-2388/pw_run.sh'
            wrapper.parent.mkdir()
            wrapper.touch(mode=0o700)
            (wrapper.parent / 'INSTALLATION_COMPLETE').touch()
            metadata = {'name': 'playwright-core', 'version': '1.65.1'}
            package_manifest = module / 'package.json'
            browser_lock = cache / 'package-lock.json'
            browser_lock.write_text(json.dumps({'packages': {'node_modules/playwright-webkit': metadata}}))
            sources = {'node': 'fixture-node', 'browser_registry': cache / 'primary.json', 'browser_lock': browser_lock}
            environment = {'DISPLAY': ':99', 'FORTRESS_PLAYWRIGHT_PACKAGE': 'primary'}
            read_text = Path.read_text

            def read_with_fixture_release(path, *args, **kwargs):
                if path == Path('/etc/os-release'):
                    return 'ID=ubuntu\nVERSION_ID="24.04"\n'
                return read_text(path, *args, **kwargs)

            with (patch('browser.webrtc_matrix.CACHE', cache), patch.object(Path, 'read_text', read_with_fixture_release),
                  patch('browser.webrtc_matrix.subprocess.check_output', return_value=str(wrapper)) as node):
                for changed in (metadata | {'version': '1.64.1'}, metadata | {'name': 'other-core'}):
                    package_manifest.write_text(json.dumps(changed))
                    with self.subTest(changed=changed), self.assertRaisesRegex(ValueError, 'WebKit package name or version'):
                        prepare_webkit(expected, sources, environment)
                    node.assert_not_called()
                package_manifest.write_text(json.dumps(metadata))
                self.assertEqual(prepare_webkit(expected, sources, environment), '27.2')
                self.assertEqual(sources['webkit_registry'], registry)
                self.assertEqual(sources['webkit_package_manifest'], package_manifest)
                self.assertEqual(sources['browser_lock'], browser_lock)
                self.assertEqual(sources['webkit_executable'], wrapper)
                self.assertEqual(sources['browser_registry'], cache / 'primary.json')
                self.assertEqual(node.call_args.kwargs['env']['FORTRESS_PLAYWRIGHT_PACKAGE'], str(module))
                self.assertEqual(environment['FORTRESS_WEBKIT_EXECUTABLE'], str(wrapper))
                wrong_revision = {'browser': {**expected['browser'], 'webkit_revision': '2370'}}
                with self.assertRaisesRegex(ValueError, 'WebKit registry revision'):
                    prepare_webkit(wrong_revision, sources, environment)
                registry.write_text('{}')
                with self.assertRaisesRegex(ValueError, 'WebKit registry digest'):
                    prepare_webkit(expected, sources, environment)

    def test_published_gtk_inventory_rejects_replacement_and_incomplete_installation(self):
        from browser.webrtc_matrix import validate_webkit_gtk_pin

        runtime = {
            'webkit_executable': 'wrapper', 'webkit_gtk/MiniBrowser': 'launcher',
            'webkit_gtk/bin/MiniBrowser': 'executable', 'webkit_gtk/lib/libwebkitgtk-6.0.so.4': 'library',
        }
        published = (b'{"webkit_executable":"wrapper","webkit_gtk/MiniBrowser":"launcher",'
                     b'"webkit_gtk/bin/MiniBrowser":"executable","webkit_gtk/lib/libwebkitgtk-6.0.so.4":"library"}')
        pins = {'browser': {'webkit_gtk_runtime_sha256': {'arm64': sha256(published).hexdigest()}}}
        validate_webkit_gtk_pin(pins, 'arm64', {**runtime, 'unrelated': 'excluded'})
        alternatives = [runtime | {key: 'changed'} for key in runtime]
        alternatives += [{key: value for key, value in runtime.items() if key != 'webkit_executable'},
                         runtime | {'webkit_gtk/unexpected.so': 'added'}]
        for changed in alternatives:
            with self.subTest(changed=changed), self.assertRaisesRegex(ValueError, 'published WebKit GTK runtime'):
                validate_webkit_gtk_pin(pins, 'arm64', changed)
        actual = load_manifest()['browser']['webkit_gtk_runtime_sha256']
        self.assertEqual(set(actual), {'arm64', 'x86_64'})
        self.assertNotEqual(actual['arm64'], actual['x86_64'])
        for digest in actual.values():
            self.assertRegex(digest, r'^[0-9a-f]{64}$')

    def test_native_gtk_version_is_distinct_from_playwright_compatibility_version(self):
        native = 'WebKitGTK 2.55.0 (unknown)'
        self.assertEqual(webkit_runtime_version('libEGL warning: DRI3 device missing\n' + native + '\n'), native)
        for output in ('27.2', 'WebKitGTK 27.2', native + '\nWebKitGTK 2.55.1 (unknown)'):
            with self.subTest(output=output), self.assertRaisesRegex(ValueError, 'one native version'):
                webkit_runtime_version(output)

    def test_installed_gtk_paths_and_logical_link_targets_are_frozen(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            gtk = root / 'minibrowser-gtk'
            (gtk / 'bin').mkdir(parents=True)
            executable = gtk / 'bin/MiniBrowser'
            executable.touch()
            executable.chmod(0o700)
            for name in ('original', 'replacement'):
                (gtk / name).write_bytes(b'identical library bytes')
            alias = gtk / 'library.so'
            alias.symlink_to('original')
            wrapper = root / 'pw_run.sh'
            expected = webkit_gtk_inputs(wrapper)

            validate_webkit_gtk_inputs(wrapper, expected)
            alias.unlink()
            alias.symlink_to('replacement')
            with self.assertRaisesRegex(ValueError, 'inventory changed'):
                validate_webkit_gtk_inputs(wrapper, expected)
            alias.unlink()
            alias.symlink_to('original')
            validate_webkit_gtk_inputs(wrapper, expected)
            (gtk / 'unrecorded').touch()
            with self.assertRaisesRegex(ValueError, 'inventory changed'):
                validate_webkit_gtk_inputs(wrapper, expected)


class BrowserArgumentReceipts(unittest.TestCase):
    # Value: malformed browser invocations must not retain a previous green receipt or erase the sibling mode's evidence.
    def test_parse_and_post_parse_failures_invalidate_only_selected_mode(self):
        cases = [
            (['--browser-pair', 'unknown'], False, False),
            (['--browser-pair', 'webkit'], False, False),
            (['--browser-pair', 'webkit', '--label', 'clean'], False, False),
            (['--browser-pair', 'webkit', '--label', 'recording-asymmetric', '--label', 'clean'], False, False),
            (['--render-profile', 'unknown'], False, False),
            (['--render-profile', 'implicit-swap', '--label', 'recording-asymmetric'], False, False),
            (['--render-profile', 'pinned', '--label', 'clean'], False, False),
            (['--render-profile', 'pinned'], True, False),
            (['--unknown-option'], False, False),
            (['--help=bogus'], False, False),
            (['-hbogus'], False, False),
            (['--browser-pair', 'unknown', '--help'], False, False),
            ([], False, True),
            (['--version', 'not-pinned'], False, False),
            (['--godot', 'unused'], False, False),
            (['--godot', 'unused', '--version', '4.3', '--version', '4.7.2'], False, False),
            (['--browser-pair', 'firefox'], True, False),
            (['--browser-pair', 'webkit'], True, False),
            (['--unknown-option'], True, False),
            (['--help=bogus'], True, False),
            (['-hbogus'], True, False),
            ([], True, True),
            (['--version', 'not-pinned'], True, False),
            (['--godot', 'unused'], True, False),
        ]
        with tempfile.TemporaryDirectory() as temporary:
            output = Path(temporary)
            for flags, online, missing in cases:
                original = '{"passed": true, "marker": "original"}\n'
                for name in ('online-example.json', 'signalfish-webrtc.json'):
                    (output / name).write_text(original)
                command = [sys.executable, probe.__file__, '--output', str(output)]
                if not missing:
                    command.extend(['--server', 'unused', '--server-source', 'unused', '--build-receipt', 'unused'])
                if online:
                    command.append('--online-example')
                result = subprocess.run(command + flags, capture_output=True, encoding='utf-8', timeout=10)
                chosen = output / ('online-example.json' if online else 'signalfish-webrtc.json')
                sibling = output / ('signalfish-webrtc.json' if online else 'online-example.json')
                with self.subTest(flags=flags, online=online, missing=missing):
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIs(json.loads(chosen.read_text())['passed'], False)
                    self.assertEqual(sibling.read_text(), original)

    def test_help_is_read_only_before_and_after_invalid_options(self):
        with tempfile.TemporaryDirectory() as temporary:
            output = Path(temporary)
            original = '{"passed": true}\n'
            for flags in (['--help'], ['--help', '--browser-pair', 'webkit'], ['--online-example', '--help'], ['-h']):
                for name in ('online-example.json', 'signalfish-webrtc.json'):
                    (output / name).write_text(original)
                result = subprocess.run([sys.executable, probe.__file__, '--output', str(output)] + flags,
                                        capture_output=True, encoding='utf-8', timeout=10)
                self.assertEqual(result.returncode, 0)
                self.assertIn('--browser-pair', result.stdout)
                for name in ('online-example.json', 'signalfish-webrtc.json'):
                    self.assertEqual((output / name).read_text(), original)

    def test_output_preview_matches_full_parser_boundaries(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            first, last = root / 'first', root / 'last'
            for flags, target, online in [
                    (['--output', str(first), '--output', str(last), '--unknown'], last, False),
                    (['--output=' + str(last), '--online-example', '--unknown'], last, True),
                    (['--unknown', '--output', str(last)], last, False),
                    (['--output', '--output', str(last)], last, False),
                    (['--output', str(last), '--output'], last, False)]:
                target.mkdir(exist_ok=True)
                name = 'online-example.json' if online else 'signalfish-webrtc.json'
                (target / name).write_text('{"passed":true}\n')
                result = subprocess.run([sys.executable, probe.__file__] + flags,
                                        capture_output=True, encoding='utf-8', timeout=10)
                self.assertNotEqual(result.returncode, 0)
                self.assertIs(json.loads((target / name).read_text())['passed'], False)


if __name__ == '__main__':
    unittest.main()
