"""Failure receipts for the exported spectator launcher."""
from contextlib import ExitStack
from functools import partial
from hashlib import sha256
import json
from pathlib import Path
import signal
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock

from browser import phase_timings
from fetch import digest, fetch
from signalfish_probe import inventory as inventory_files

import signalfish_spectator_live as launcher
import spectator_browser


class SpectatorFailureReceiptTests(unittest.TestCase):
    # Value: protects=startup failure closes a pending receipt without overwriting a terminal worker verdict;
    # fails_when=an interrupted dispatch leaves its placeholder or replaces worker evidence; why_new=the worker has not necessarily started; seam=standalone CLI
    def test_standalone_dispatch_preserves_worker_evidence(self):
        worker_failure = {'passed': False, 'phase': 'browser', 'failure': 'owned browser cancelled', 'logs': {'browser.log': 'worker-digest'}}
        worker_success = {'passed': True, 'result': {'verified': True}}
        for terminal, interrupted in ((None, True), (None, False), (worker_failure, True), (worker_success, True)):
            with self.subTest(terminal=terminal, interrupted=interrupted), tempfile.TemporaryDirectory() as directory:
                output = Path(directory)
                receipt = output / 'spectator-live.json'
                launcher.publish(receipt, {'passed': True, 'stale': True})
                argv = ['--godot', 'unused', '--browser-viewer', '--server', 'unused', '--server-source', 'unused',
                        '--build-receipt', 'unused', '--output', directory]

                def dispatch(*_args, **_options):
                    self.assertEqual(json.loads(receipt.read_text()), {'passed': False, 'failure': 'in_progress'})
                    if terminal is not None:
                        launcher.publish(receipt, terminal)
                    if interrupted:
                        signal.raise_signal(signal.SIGTERM)
                    raise RuntimeError('executor unavailable')

                with (mock.patch.object(launcher, 'prepare_browser_downloads') as preflight,
                      mock.patch.object(launcher, 'run_waves', side_effect=dispatch)):
                    error, reason = (SystemExit, '143') if interrupted else (RuntimeError, 'executor unavailable')
                    with self.assertRaisesRegex(error, reason):
                        launcher.main(argv)
                preflight.assert_called_once()
                report = json.loads(receipt.read_text())
                if terminal is None:
                    self.assertEqual((report['passed'], report['phase'], report['failure']), (False, 'setup', reason))
                else:
                    self.assertEqual(report, terminal)

    # Value: protects=the first atomic publication has a cancellation owner; fails_when=SIGTERM lands immediately after replace;
    # why_new=the dispatch control interrupts after preflight; seam=standalone receipt publication
    def test_standalone_interrupt_after_pending_publication(self):
        with tempfile.TemporaryDirectory() as directory:
            receipt = Path(directory) / 'spectator-live.json'
            argv = ['--godot', 'unused', '--browser-viewer', '--server', 'unused', '--server-source', 'unused',
                    '--build-receipt', 'unused', '--output', directory]
            publish_original = launcher.publish

            def publish_and_interrupt(path, evidence):
                publish_original(path, evidence)
                if evidence['failure'] == 'in_progress':
                    signal.raise_signal(signal.SIGTERM)

            with (mock.patch.object(launcher, 'publish', side_effect=publish_and_interrupt),
                  mock.patch.object(launcher, 'prepare_browser_downloads') as preflight):
                with self.assertRaisesRegex(SystemExit, '143'):
                    launcher.main(argv)
            preflight.assert_not_called()
            report = json.loads(receipt.read_text())
            self.assertEqual((report['passed'], report['phase'], report['failure']), (False, 'setup', '143'))

    # Value: protects=browser workers never start uncached downloads; fails_when=a missing input reaches HTTP after worker dispatch;
    # why_new=foreground preparation can succeed before a cache entry disappears; seam=real archive fetch
    def test_browser_worker_missing_archive_fails_offline(self):
        with tempfile.TemporaryDirectory() as directory, ExitStack() as stack:
            root = Path(directory)
            args = SimpleNamespace(output=root, offline=False, browser_viewer=True, browser_fault=None,
                                   late_signal=None, departure=None, acceptance_delay_ms=None)
            pin = {'url': 'http://127.0.0.1:1/must-not-connect', 'algorithm': 'sha256', 'digest': 'a' * 64}
            manifest = {'sources': {name: {'archive': pin, 'revision': name} for name in ('sdk', 'server')}}
            stack.enter_context(mock.patch.object(launcher, 'load_manifest', return_value=manifest))
            stack.enter_context(mock.patch.object(launcher, 'fetch', partial(fetch, cache=root)))
            network = stack.enter_context(mock.patch('urllib.request.urlopen', side_effect=AssertionError('worker attempted network I/O')))
            with self.assertRaisesRegex(FileNotFoundError, 'offline cache miss.*sdk.tar.gz'):
                launcher.run(args, launcher.owned_process.CancelHandle(), shared_host=True)
            network.assert_not_called()
            report = json.loads((root / 'spectator-live.json').read_text())
            self.assertFalse(report['passed'])
            self.assertEqual(report['phase'], 'setup')

    # Value: protects=terminal receipts and exact attempt evidence; fails_when=cleanup loses the primary error or stale logs recur;
    # why_new=browser validator tests do not cover launcher publication; seam=pinned setup and browser process outcomes.
    def test_failed_browser_attempt_finalizes_after_cleanup(self):
        cases = [
            ('deadline', False, 'exported spectator browser process deadline'),
            ('malformed', False, 'malformed exported spectator browser report'),
            ('replacement', False, 'seated browser deadline replacement viewer SDK join'),
            ('replacement', True, 'seated browser deadline replacement viewer SDK join'),
            ('browser-cleanup', False, 'browser close failed'),
            ('observer-stderr-and-close', False, 'observer stream error'),
            ('browser-log-write', False, 'observer restart deadline'),
            ('native-log-write', False, 'live spectator process deadline'),
            ('page-and-close', False, 'SDK join failed'),
            ('page-error-and-close', False, 'pageerror: SDK decoding failed'),
            ('admission-and-close', False, 'browser close failed'),
            ('incomplete-phase', False, 'exported spectator observer reported a failure'),
            ('partial-export', False, 'export verification failed'),
            ('control-bind', False, 'control bind failed'),
            ('startup-cancel', False, 'this handle already cancelled its run'),
            ('build-parse', False, 'Expecting property name enclosed in double quotes'),
            ('cleanup', True, 'relay wait failed'),
        ]
        for outcome, cleanup_fails, reason in cases:
            with self.subTest(outcome=outcome, cleanup_fails=cleanup_fails), tempfile.TemporaryDirectory() as directory, ExitStack() as stack:
                root = Path(directory)
                receipt = root / 'spectator-live.json'
                receipt.write_text('{"passed":true}')
                (root / 'native.log').write_text('stale prior native run')
                membership_log = root / 'browser-membership.jsonl'
                membership_log.write_text('stale prior browser run')
                args = SimpleNamespace(output=root, offline=True, godot='editor', server=root / 'relay', server_source=root,
                                       build_receipt=root / 'build.json', browser_viewer=True, browser_fault='viewer-replacement',
                                       late_signal=None, departure=None, acceptance_delay_ms=None)
                if outcome in ['deadline', 'browser-cleanup', 'observer-stderr-and-close', 'native-log-write']:
                    args.browser_fault = None
                if outcome == 'native-log-write':
                    args.browser_viewer = False
                if outcome == 'admission-and-close':
                    args.browser_fault = 'initial-state'
                args.build_receipt.write_text('{' if outcome == 'build-parse' else '{}')
                manifest = {'sources': {name: {'archive': {}, 'revision': name} for name in ('sdk', 'server')},
                            'artifacts': {'Godot_v4.3-stable_export_templates.tpz': {}}}
                owned = []
                clock_ns = [0]
                stack.enter_context(mock.patch.object(phase_timings, 'time', SimpleNamespace(monotonic_ns=lambda: clock_ns[0])))
                cancel = launcher.owned_process.CancelHandle() if outcome == 'startup-cancel' else None

                def still_running():
                    self.assertEqual(json.loads(receipt.read_text())['failure'], 'in_progress')

                def close(name):
                    still_running()
                    owned.append(name)
                    clock_ns[0] += 1_000_000
                    if name == 'relay' and cleanup_fails:
                        raise OSError('relay wait failed')

                def extract(_archive, source, destination):
                    destination.mkdir()
                    if source['revision'] == 'server':
                        (destination / 'config.example.json').write_text(json.dumps({'session': {}, 'security': {'allowed_apps': [{}]}}))
                    return destination

                def close_marker(status):
                    return '\nFORTRESS_SPECTATOR_CLOSE_ERROR ' + json.dumps({'failure': 'browser close failed', 'exit_before_close': status}) + '\n'

                def child(_command, env, log, _timeout):
                    still_running()
                    self.assertFalse(membership_log.exists())
                    if args.browser_fault is not None:
                        self.assertNotIn('FORTRESS_SPECTATOR_MEMBERSHIP_OUTPUT', env)
                    if outcome == 'deadline':
                        self.assertEqual(Path(env['FORTRESS_SPECTATOR_MEMBERSHIP_OUTPUT']), membership_log)
                        membership_log.write_text('{"role":"host","event":"room_joined"}\n')
                        log.write_text('partial observer log')
                        raise subprocess.TimeoutExpired('browser', 80)
                    if outcome == 'malformed':
                        return 0, '{incomplete', ''
                    if outcome == 'replacement':
                        stderr = 'observer traceback'
                        if cleanup_fails:
                            stderr += close_marker(1)
                        return 1, json.dumps({'runnerFailurePhase': 'replacement', 'runnerFailureMessage': reason}), stderr
                    if outcome in ['page-and-close', 'page-error-and-close']:
                        report = ({'result': {'passed': False, 'reason': reason}} if outcome == 'page-and-close'
                                  else {'result': {'passed': True}, 'errors': [reason]})
                        return 1, json.dumps(report), close_marker(1)
                    if outcome in ['browser-cleanup', 'observer-stderr-and-close']:
                        host = {'passed': True, 'frames': 48, 'seated_rows': 48, 'seated_players': 2, 'confirmed': 47, 'host_rollbacks': 1,
                                'seated_relay_receives': 1, 'slot': 0, 'exact_first_row_retry': True, 'exact_first_seated_retry': True}
                        viewer = {'passed': True, 'frames': 48, 'compared': 48, 'viewer_seated': False, 'paused_turns': 12,
                                  'viewer_binary_receives': 1, 'paused_rows': 2, 'catchup_steps': 4}
                        report = {'browser': 'Chromium', 'version': 'test', 'errors': [], 'result': viewer,
                                  'seats': {'host': host, 'remote': {**host, 'slot': 1}, 'socketsClosed': True}}
                        stderr = 'observer stream error\n' if outcome == 'observer-stderr-and-close' else ''
                        return 1, json.dumps(report), stderr + close_marker(0)
                    if outcome == 'browser-log-write':
                        return 1, json.dumps({'runnerFailurePhase': 'replacement', 'runnerFailureMessage': reason}), ''
                    if outcome == 'admission-and-close':
                        report = {'browser': 'Chromium', 'version': 'test', 'errors': ['browser request failed'],
                                  'requestFailures': [{'origin': control.origin, 'path': '/viewer', **spectator_browser.DISPOSAL_ABORT}],
                                  'seats': {'hostLive': True, 'remoteLive': True},
                                  'result': {'passed': False, 'reason': 'browser initial-state binding', 'errors': []},
                                  'state': {'compared': 0, 'frame': 0, 'simulations': 0, 'accept_pending': False, 'accept_delivered': False}}
                        return 1, json.dumps(report), close_marker(1)
                    if outcome == 'incomplete-phase':
                        return 0, '{"runnerFailurePhase":"replacement","result":{"passed":true}}', ''
                    raise AssertionError('unexpected browser child')

                export = mock.Mock(url='http://127.0.0.1:12345')
                export.close.side_effect = lambda: close('export')
                control = mock.Mock(host_token='host', viewer_token='viewer', received=1, done={'complete': True})
                control.start.return_value = 'http://127.0.0.1:12346'
                if outcome == 'admission-and-close':
                    control.origin, control.accepted_once, control.received, control.done = control.start.return_value, False, 0, None
                control.close.side_effect = lambda: close('control')
                relay = mock.Mock()
                relay.poll.return_value = None
                relay.wait.side_effect = lambda timeout: close('relay')
                identity = 'ab' * 32
                staged = {'launcher': identity, 'web_export/index.pck': identity}
                sources = {**staged, 'server': identity, 'build_log': identity}

                def prepare(project, *_arguments, cancel=None):
                    if outcome == 'partial-export':
                        (project / 'export').mkdir()
                        (project / 'export' / 'index.pck').write_text('partial pack')
                        raise ValueError(reason)
                    environment = {'FORTRESS_NODE_EXECUTABLE': 'node', 'FORTRESS_SPECTATOR_MEMBERSHIP_OUTPUT': str(root / 'foreign.jsonl')}
                    return root / 'export', environment, {}

                for name, value in dict(load_manifest=manifest, fetch=root / 'archive', resolve_engine=root / 'editor',
                                        verify_engine=(root / 'archive', '4.3'), build_cargo=root / 'cargo', source_inventory={'input': identity},
                                        validate_build_receipt=None).items():
                    stack.enter_context(mock.patch.object(launcher, name, return_value=value))
                stack.enter_context(mock.patch.object(launcher, 'freeze_after_import', side_effect=lambda _paths, before: before.copy()))
                if outcome == 'startup-cancel':
                    def refuse_connection(*_args, **_options):
                        still_running()
                        self.assertFalse(cancel.cancelled, 'readiness retried the socket after cancellation')
                        cancel.cancel()
                        raise ConnectionRefusedError('the owned relay has not bound yet')
                    stack.enter_context(mock.patch.object(launcher.socket, 'create_connection', side_effect=refuse_connection))
                else:
                    stack.enter_context(mock.patch.object(launcher, 'wait_ready'))
                def inventory(paths):
                    if outcome == 'partial-export' and set(paths) == {'web_export'}:
                        return inventory_files(paths)
                    if set(paths) == {'sdk'}:
                        return {}
                    if 'control' in paths:
                        return {**sources, **{name: identity for name in paths if name.startswith('build_')}}
                    if set(paths) == {'build_cargo', 'build_rustc'}:
                        return dict.fromkeys(paths, identity)
                    return staged

                stack.enter_context(mock.patch.object(launcher, 'inventory', side_effect=inventory))
                stack.enter_context(mock.patch.object(launcher, 'extract', side_effect=extract))
                stack.enter_context(mock.patch.object(launcher, 'CACHE', root))
                stack.enter_context(mock.patch.object(launcher.shutil, 'copytree'))
                stack.enter_context(mock.patch.object(launcher.shutil, 'copyfile'))
                stack.enter_context(mock.patch.object(launcher.host_capacity, 'acquire_when_free', return_value=True))
                stack.enter_context(mock.patch.object(launcher.host_capacity, 'release', side_effect=lambda: close('host_capacity')))
                bind_error = OSError(reason) if outcome == 'control-bind' else None
                stack.enter_context(mock.patch.object(launcher, 'Control', side_effect=bind_error, return_value=control))
                native_relay = stack.enter_context(mock.patch.object(launcher.subprocess, 'Popen', return_value=relay))
                browser_relay = stack.enter_context(mock.patch.object(launcher.owned_process, 'spawn', return_value=(relay, 'token')))
                stack.enter_context(mock.patch.object(launcher.owned_process, 'finish', side_effect=lambda _process, _token: close('relay')))
                stack.enter_context(mock.patch.object(spectator_browser, 'ExportServer', return_value=export))
                stack.enter_context(mock.patch.object(spectator_browser, 'prepare', side_effect=prepare))
                stack.enter_context(mock.patch.object(spectator_browser.owned_process, 'run_split', side_effect=child))
                stack.enter_context(mock.patch.object(launcher, 'digest', side_effect=lambda p: digest(p) if p.parent == root
                                                      and p.name in (*launcher.LOGS, membership_log.name) else identity))
                if outcome == 'cleanup':
                    stack.enter_context(mock.patch.object(spectator_browser, 'execute', return_value={'verified': True}))
                if outcome == 'browser-log-write':
                    write_text = Path.write_text

                    def refuse_browser_log(path, *arguments, **options):
                        if path.name == 'browser.log':
                            raise OSError('diagnostic storage unavailable')
                        return write_text(path, *arguments, **options)

                    stack.enter_context(mock.patch.object(Path, 'write_text', autospec=True, side_effect=refuse_browser_log))
                if outcome == 'native-log-write':
                    timeout = subprocess.TimeoutExpired('editor', 75, output=b'partial')
                    stack.enter_context(mock.patch.object(launcher.subprocess, 'run', side_effect=timeout))
                    stack.enter_context(mock.patch.object(Path, 'write_bytes', side_effect=OSError('diagnostic storage unavailable')))
                with self.assertRaisesRegex((ValueError, OSError), reason):
                    launcher.run(args, cancel)
                failure = json.loads(receipt.read_text())
                owned_resources = {
                    'build-parse': [],
                    'partial-export': [],
                    'control-bind': ['export'],
                    'native-log-write': ['relay', 'control'],
                }.get(outcome, ['relay', 'control', 'export'])
                self.assertEqual(owned, [*owned_resources, 'host_capacity'])
                if args.browser_viewer:
                    phases = failure['cell_phase_us']
                    self.assertEqual(phases['cleanup_us'], 1000 * len(owned))
                    self.assertEqual(sum(phases.values()), failure['witness_wall_us'])
                if 'relay' in owned:
                    self.assertEqual((native_relay.call_count, browser_relay.call_count), (0, 1) if args.browser_viewer else (1, 0))
                    if not args.browser_viewer:
                        self.assertNotIn('start_new_session', native_relay.call_args.kwargs)
                self.assertIs(failure['passed'], False)
                self.assertIn(reason, failure['failure'])
                phase = {'cleanup': 'cleanup', 'partial-export': 'export', 'control-bind': 'startup',
                         'build-parse': 'setup', 'native-log-write': 'native', 'startup-cancel': 'startup'}.get(outcome, 'browser')
                self.assertEqual(failure['phase'], phase)
                self.assertEqual(failure['browser_fault'], args.browser_fault)
                self.assertEqual(failure['engine_version'], '4.3')
                for name, expected in sources.items():
                    self.assertEqual(failure['sources'][name], expected)
                if phase in ['browser', 'cleanup']:
                    self.assertEqual(failure['executed'], staged)
                if outcome == 'control-bind':
                    self.assertEqual(failure['exported'], staged)
                if outcome == 'partial-export':
                    self.assertEqual(failure['exported'], {'web_export/index.pck': sha256(b'partial pack').hexdigest()})
                if outcome in ['browser-log-write', 'native-log-write']:
                    self.assertIn('diagnostic storage unavailable', failure['diagnostics'][0])
                self.assertIs(membership_log.exists(), outcome == 'deadline')
                self.assertEqual(failure['logs'], {name: digest(root / name) for name in
                                                   ['server.log', 'browser.log', membership_log.name] if (root / name).is_file()})
                if outcome in ['replacement', 'incomplete-phase', 'browser-log-write']:
                    self.assertEqual(failure['browser_phase'], 'replacement')
                if outcome in ['page-and-close', 'page-error-and-close', 'observer-stderr-and-close']:
                    self.assertEqual(failure['browser_phase'], 'result')
                expected_cleanup = []
                browser_cleanup = ['browser-cleanup', 'page-and-close', 'page-error-and-close', 'admission-and-close', 'observer-stderr-and-close']
                if outcome in browser_cleanup or (outcome == 'replacement' and cleanup_fails):
                    expected_cleanup.append({'owner': 'browser', 'failure': 'browser close failed'})
                if cleanup_fails:
                    expected_cleanup.append({'owner': 'relay', 'failure': 'relay wait failed'})
                self.assertEqual(failure.get('cleanup_failures', []), expected_cleanup)
                self.assertFalse((root / 'native.log').exists())
