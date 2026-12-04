"""Value: reject partial browser meshes, missing rollback evidence and unaudited channel claims."""
import ast
import copy
import inspect
import json
import hashlib
import io
import os
from pathlib import Path
import re
import signal
import struct
import sys
import tempfile
import threading
import time
from unittest.mock import patch
from browser import webrtc_runner
from fetch import ROOT
import owned_process
import unittest

import signalfish_webrtc_probe as probe
from wire import INPUT_HEADER, VERSION
from test_webrtc_recording import recording

PYTHON = sys.executable


def gameplay_diagnostic():
    samples = [{'elapsed_ms': 19900, 'frame': frame, 'done': False,
                'progress': {'confirmed': frame - 1, 'received': [frame - 1], 'acked': [frame - 2]}} for frame in (5, 4)]
    return {'round_started_ms': 20000, 'elapsed_ms': 20000, 'deadline_ms': 20000,
            'peers': [{'frame': frame, 'changed_ms': 0, 'final_ms': None, 'frontier': None, 'done': False} for frame in (5, 4)],
            'evaluations': copy.deepcopy(samples), 'last_samples': samples,
            'attempts': [{'started_ms': 19800, 'completed_ms': 19900} for unused in range(2)]}


def evidence(faults):
    records = []
    for count in (2, 4, 8):
        peers = []
        for _ in range(count):
            channels = []
            for _ in range(count - 1):
                for channel_id in (1, 2, 3):
                    channels.append({'id': channel_id, 'ordered': channel_id == 1, 'negotiated': True,
                                     'maxPacketLifeTime': 1 if channel_id == 3 else None, 'maxRetransmits': None,
                                     'sent': 40 if channel_id == 3 else 0, 'received': 40 if channel_id == 3 else 0})
            peers.append({'result': {'passed': True, 'binary_receives': 0, 'records': [
                {'players': count, 'frames_submitted': 40, 'canonical_comparisons': 38, 'minimum_confirmed': 38,
                 'direct': {'sent': 40, 'received': 40}, 'rollback_loads': 20, 'active_comparisons': 37}]},
                'rtc': {'teardown': {'channels': 3 * (count - 1), 'connections': count - 1, 'connections_created': count - 1}, 'channels': channels, 'sent': 40, 'received': 40,
                        'dropped': 2 if faults else 0, 'reordered': 1 if faults else 0}})
        records.append({'players': count, 'peers': peers})
    if not faults:
        uuids = [f'00000000-0000-0000-0000-{index:012x}' for index in range(2)]
        joined = '00000000-0000-0000-0000-000000000002'
        generation_body = struct.pack('<iiHBBB', 40, 38, 1, 1, 0, 2) + struct.pack('<BiH', 0, 38, 0) * 2
        generation_body += struct.pack('<IB', 1, (40 * 17 + 1) & 255)
        generation_packet = (INPUT_HEADER + bytes([2]) * 16 + hashlib.sha256(uuids[0].encode()).digest()[:8]
                             + struct.pack('<QI', 1, len(generation_body)) + generation_body).hex()
        for index, peer in enumerate(records[0]['peers']):
            peer['result']['records'][0]['repeat_polls'] = {'closed_codes': [2, 2, 2], 'uuid': uuids[index]}
            source = 1 - index
            body = struct.pack('<iiHBBB', 0, -1, 1, 1, source, 2) + struct.pack('<BiH', 0, -1, 0) * 2
            body += struct.pack('<IB', 1, source * 31 + 1)
            payload = (INPUT_HEADER + bytes([2]) * 16 + hashlib.sha256(uuids[source].encode()).digest()[:8]
                       + struct.pack('<QI', source + 1, len(body)) + body).hex()
            live = payload if index == 1 else None
            peer['rtc']['lateInput'] = {'original': payload, 'live': live, 'liveHandler': live, 'afterClose': payload}
            if index == 1:
                peer['result']['records'][0]['repeat_polls'].update(frame=1, sent=[1, 0, 0], received=[1, 0, 0], consumed=[1, 0, 0],
                                                                  admitted=[{'sender': uuids[source], 'payload': payload, 'code': 0}])
            generation_frame = 41 - index
            peer['result']['records'][0]['repeat_polls']['generation'] = {
                'room': '10000000-0000-0000-0000-000000000000',
                'initial': '20000000-0000-0000-0000-000000000000',
                'replacement': '30000000-0000-0000-0000-000000000000',
                'roster': [*uuids, joined], 'joined': joined, 'plan_peers': [uuids[source], joined],
                'retired_codes': [2, 2, 2], 'signaling_open': True, 'initial_revision': 2, 'retired_revision': 3,
                'frame': generation_frame, 'confirmed': 38, 'latest_remote': 39, 'state': struct.pack('<III', generation_frame, 0, 0).hex(),
            }
            peer['rtc']['generationInput'] = {'sent': [generation_packet] if index == 0 else [],
                                              'held': generation_packet if index == 1 else None,
                                              'released': generation_packet if index == 1 else None, 'handlerFence': index == 1}
            peer['rtc']['teardown'].update(websockets_created=2 - index, websockets=2 - index)
            peer['rtc']['channels'][2]['maximumBuffered'] = 76
    return {'passed': True, 'browser': 'chromium/chromium', 'version': '141', 'browser_instances': 2, 'faults': faults, 'corrupt': False, 'records': records, 'errors': []}


def mixed_evidence():
    result = evidence(False)
    result['mixed'] = True
    for record in result['records']:
        count = record['players']
        body = struct.pack('<iiH', 2, 1, 1) + bytes([1, 0, count]) + struct.pack('<BiH', 0, 1, 0) * count + struct.pack('<I', 1) + bytes([35])
        payload = (INPUT_HEADER + bytes([count]) * 16
                   + hashlib.sha256(b'00000000-0000-0000-0000-000000000000').digest()[:8]
                   + bytes([1]) + bytes(7) + struct.pack('<I', len(body)) + body).hex()
        for index, peer in enumerate(record['peers']):
            peer['result']['records'][0]['recording'] = recording(count)
            peer['result']['binary_receives'] = 5 if index != 0 else 0
            peer['result']['records'][0]['mixed'] = {
                'switched': index == 0, 'restored': index == 0, 'relay_peers': 0, 'maximum_pending': 7,
                'maximum_relay_pending': 7, 'maximum_relay_received': 7, 'accepted_binary': 5 if index == 1 else 0,
                'overlap_packets': 1 if index == 0 else 0, 'caller_pending': 0, 'route_budget': 8,
                'send_budget': 32, 'receive_budget': 32, 'uuid': f'00000000-0000-0000-0000-{index:012x}',
                'pressured_peer': '00000000-0000-0000-0000-000000000001' if index == 0 else '',
                'relay_payloads': [payload] if index == 1 else [],
                'overlap': {'recipient': '00000000-0000-0000-0000-000000000001', 'payload': payload} if index == 0 else {}}
            peer['rtc']['binarySent'] = 5 if index == 0 else 0
            peer['rtc']['maximumRelayBuffered'] = 100
            peer['rtc']['captureError'] = False
            for slot, channel in enumerate(channel for channel in peer['rtc']['channels'] if channel['id'] == 3):
                blocked = index == 0 and slot == 0
                channel.update(blockedLink=blocked, blockedReads=5 if blocked else 0,
                               mixedSent=0 if blocked else 5, restoredSent=5, maximumBuffered=100,
                               earlySent=[payload] if index == 0 else [], earlyReceived=[payload] if index == 1 else [])
    return result


class BrowserWebRtcEvidenceControls(unittest.TestCase):
    def test_turn_witness_clears_every_mode_before_input_preparation(self):
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory)
            names = [f'4.3-online-turn-mesh-{mode}{suffix}' for mode in ('healthy', 'cut', 'watch-disabled')
                     for suffix in ('.log', '-events.log', '-events.log.turn')]
            for name in names:
                (out / name).write_text('prior run\n')
            keep = out / 'unrelated.log'
            keep.write_text('other tool\n')
            argv = ['probe', '--online-turn-mesh', '--version', '4.3', '--offline', '--output', directory,
                    '--server', 'owned-server', '--server-source', 'owned-source', '--build-receipt', 'owned-receipt']
            with patch.object(sys, 'argv', argv), patch.object(probe.shutil, 'which', return_value='turnserver'), \
                    patch.object(probe, 'fetch', side_effect=InterruptedError('input preparation')):
                with self.assertRaisesRegex(InterruptedError, 'input preparation'):
                    probe.main()
            self.assertEqual([name for name in names if (out / name).exists()], [])
            self.assertEqual(keep.read_text(), 'other tool\n')

    def test_focused_receipts_cannot_replace_the_full_online_receipt(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory)
            full = output / 'online-example.json'
            full.write_text('{"passed": true}\n')
            for mode in ('online-replans', 'online-promotion', 'online-wide-mesh', 'online-replay-interruption',
                         'online-mixed-browser', 'online-wide-mixed-browser'):
                for flags in ([f'--{mode}'], ['--online-example', f'--{mode}']):
                    with self.subTest(flags=flags), patch.object(sys, 'argv', ['probe', '--output', directory, *flags]), patch('sys.stderr', new=io.StringIO()):
                        with self.assertRaises(SystemExit) as exit_error:
                            probe.main()
                        self.assertEqual(exit_error.exception.code, 2)
                        self.assertEqual(json.loads(full.read_text()), {'passed': True})
                        focused = output / f'{mode}.json'
                        self.assertEqual(json.loads(focused.read_text())['failure'], 'invalid_arguments')
                        focused.unlink()

    # Value: protects=the shared Firefox install; fails_when=blocked startup reaches shared input preparation; seam=launcher host lease
    def test_mixed_online_preparation_starts_only_after_host_acquisition(self):
        with tempfile.TemporaryDirectory() as directory:
            argv = ['probe', '--online-mixed-browser', '--version', '4.3', '--offline', '--output', directory,
                    '--server', 'owned-server', '--server-source', 'owned-source', '--build-receipt', 'owned-receipt']
            with patch.object(sys, 'argv', argv), patch.object(probe.shutil, 'which', return_value='turnserver'), \
                    patch.object(probe.host_capacity, 'acquire_when_free', return_value=False) as acquire, \
                    patch.object(probe, 'fetch', side_effect=AssertionError('shared preparation began without the host')) as fetch, \
                    patch.object(probe.host_capacity, 'release') as release:
                with self.assertRaisesRegex(ValueError, 'development host stayed busy'):
                    probe.main()
            acquire.assert_called_once()
            fetch.assert_not_called()
            release.assert_not_called()

    def test_online_preparation_failure_releases_only_owned_early_lease(self):
        for mode in ('--online-example', '--online-mixed-browser', '--online-wide-mixed-browser'):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as directory:
                argv = ['probe', mode, '--version', '4.3', '--offline', '--output', directory,
                        '--server', 'owned-server', '--server-source', 'owned-source', '--build-receipt', 'owned-receipt']
                with patch.object(sys, 'argv', argv), patch.object(probe.shutil, 'which', return_value='turnserver'), \
                        patch.object(probe.host_capacity, 'acquire_when_free', return_value=True) as acquire, \
                        patch.object(probe, 'fetch', side_effect=InterruptedError('input preparation')), \
                        patch.object(probe.host_capacity, 'release') as release:
                    with self.assertRaisesRegex(InterruptedError, 'input preparation'):
                        probe.main()
                early_leases = int(mode != '--online-example')
                self.assertEqual(acquire.call_count, early_leases)
                self.assertEqual(release.call_count, early_leases)

    def test_physical_qualification_requires_the_held_and_unthrottled_pair(self):
        with tempfile.TemporaryDirectory() as directory:
            arguments = ['probe', '--server', 'server', '--server-source', 'source',
                         '--build-receipt', 'build.json', '--output', directory]
            for label in probe.PHYSICAL_LABELS:
                with patch.object(sys, 'argv', arguments + ['--label', label]), patch.object(sys, 'stderr', io.StringIO()) as errors:
                    with self.assertRaises(SystemExit) as stopped:
                        probe.main()
                    self.assertEqual(stopped.exception.code, 2)
                    self.assertIn('requires held and unthrottled labels together', errors.getvalue())

    def test_mixed_pressure_requires_a_remote_seated_identity(self):
        for attributed_peer in ('', '00000000-0000-0000-0000-000000000000', '00000000-0000-0000-0000-000000000009'):
            result = mixed_evidence()
            result['records'][0]['peers'][0]['result']['records'][0]['mixed']['pressured_peer'] = attributed_peer
            with self.subTest(attributed_peer=attributed_peer), self.assertRaisesRegex(ValueError, 'pressured direct channel'):
                probe.validate_browser(result, False, mixed=True)

    def test_mixed_delivery_requires_real_paths_restoration_healthy_links_and_bounded_ownership(self):
        original = mixed_evidence()
        self.assertEqual(probe.validate_browser(original, False, mixed=True), original)
        changes = [
            (('result', 'records', 0, 'recording'), None),
            (('result', 'records', 0, 'recording', 'after_frame'), 41),
            (('result', 'records', 0, 'mixed', 'switched'), False),
            (('result', 'records', 0, 'mixed', 'restored'), False),
            (('result', 'records', 0, 'mixed', 'route_budget'), True),
            (('result', 'records', 0, 'mixed', 'send_budget'), 8),
            (('result', 'records', 0, 'mixed', 'maximum_pending'), 129),
            (('result', 'records', 0, 'mixed', 'maximum_relay_pending'), -1),
            (('result', 'records', 0, 'mixed', 'maximum_relay_received'), 129),
            (('result', 'records', 0, 'mixed', 'caller_pending'), 1),
            (('result', 'records', 0, 'mixed', 'overlap_packets'), 0),
            (('result', 'records', 0, 'mixed', 'relay_peers'), 1),
            (('rtc', 'binarySent'), 0),
            (('rtc', 'channels', 2, 'blockedReads'), 0),
            (('rtc', 'channels', 2, 'mixedSent'), 1),
            (('rtc', 'channels', 2, 'restoredSent'), 0),
            (('rtc', 'channels', 5, 'mixedSent'), 0),
        ]
        for fields, value in changes:
            changed = copy.deepcopy(original)
            target = changed['records'][1]['peers'][0]
            for field in fields[:-1]: target = target[field]
            target[fields[-1]] = value
            with self.subTest(fields=fields), self.assertRaises(ValueError):
                probe.validate_browser(changed, False, mixed=True)
        changed = copy.deepcopy(original)
        changed['records'][0]['peers'][1]['result']['records'][0]['mixed']['accepted_binary'] = 0
        changed['records'][0]['peers'][1]['result']['records'][0]['mixed']['relay_payloads'] = []
        with self.assertRaisesRegex(ValueError, 'addressed relay'):
            probe.validate_browser(changed, False, mixed=True)

    def test_mixed_addressed_receipts_need_remote_physical_delivery(self):
        original = mixed_evidence()
        for missing_physical in (True, False):
            changed = copy.deepcopy(original)
            for record in changed['records']:
                if missing_physical:
                    for peer in record['peers']: peer['result']['binary_receives'] = 0
                else:
                    for peer in record['peers']:
                        peer['result']['records'][0]['mixed']['accepted_binary'] = 0
                        peer['result']['records'][0]['mixed']['relay_payloads'] = []
                    record['peers'][0]['result']['binary_receives'] = 5
                    record['peers'][0]['result']['records'][0]['mixed']['accepted_binary'] = 5
            with self.subTest(missing_physical=missing_physical), self.assertRaisesRegex(ValueError, 'physical binary' if missing_physical else 'own broadcast'):
                probe.validate_browser(changed, False, mixed=True)

    def test_mixed_overlap_needs_the_same_bytes_on_both_physical_paths(self):
        original = mixed_evidence()
        for index, fields, value in [
                (0, ('rtc', 'channels', 2, 'earlySent'), []),
                (1, ('rtc', 'channels', 2, 'earlyReceived'), []),
                (1, ('result', 'records', 0, 'mixed', 'relay_payloads'), []),
                (1, ('result', 'records', 0, 'mixed', 'relay_payloads'), ['0304']),
                (0, ('result', 'records', 0, 'mixed', 'overlap', 'recipient'), 'unknown'),
                (0, ('result', 'records', 0, 'mixed', 'overlap', 'payload'), 'zz'),
                (0, ('rtc', 'maximumRelayBuffered'), 262145),
                (0, ('rtc', 'channels', 2, 'maximumBuffered'), 262145)]:
            changed = copy.deepcopy(original)
            target = changed['records'][0]['peers'][index]
            for field in fields[:-1]: target = target[field]
            target[fields[-1]] = value
            with self.subTest(fields=fields), self.assertRaises(ValueError):
                probe.validate_browser(changed, False, mixed=True)

    def test_overlap_accepts_original_inputs_retransmitted_before_pressure(self):
        sender = '00000000-0000-0000-0000-000000000000'
        for start, end in [(0, 1), (1, 2), (0, 2), (2, 3), (0, 3)]:
            raw = bytes.fromhex(mixed_evidence()['records'][0]['peers'][0]['result']['records'][0]['mixed']['overlap']['payload'])
            body = (struct.pack('<iiH', start, 1, end - start) + raw[54:71]
                    + struct.pack('<I', end - start) + bytes((frame * 17 + 1) & 255 for frame in range(start, end)))
            packet = raw[:40] + struct.pack('<I', len(body)) + body
            with self.subTest(start=start, end=end):
                probe.validate_overlap_input(packet, 2, sender, 0)
                corrupted = packet[:-1] + bytes([packet[-1] ^ 1])
                with self.assertRaisesRegex(ValueError, 'original input bytes'):
                    probe.validate_overlap_input(corrupted, 2, sender, 0)

    def test_disabled_fallback_requires_observed_pressure_at_the_gameplay_stall(self):
        failed = {'failure': 'Error: page evaluation exceeded active progress deadline ' + json.dumps(gameplay_diagnostic()), 'errors': [], 'records': [],
                  'failed_rooms': [{'players': 2, 'peers': [
                      {'index': 0, 'frame': '5', 'rtc': {'channels': [
                          {'id': 3, 'blocked_reads': 10, 'buffered_amount': 262144}]}},
                      {'index': 1, 'frame': '4', 'rtc': {'channels': []}}]}]}
        output = json.dumps(failed) + '\nError: peer 1 gameplay stalled\n'
        self.assertEqual(probe.validate_disabled_control(1, output), failed)
        for code, text in [(0, output), (1, ''), (1, output + output), (True, output)]:
            with self.subTest(code=code), self.assertRaises(ValueError):
                probe.validate_disabled_control(code, text)
        for fields, value in [
                (('failure',), 'Error: setup timeout'),
                (('errors',), ['script error']),
                (('failed_rooms', 0, 'peers', 0, 'frame'), '16'),
                (('failed_rooms', 0, 'peers', 0, 'rtc', 'channels', 0, 'blocked_reads'), 0),
                (('failed_rooms', 0, 'peers', 0, 'rtc', 'channels', 0, 'buffered_amount'), 0)]:
            changed = copy.deepcopy(failed)
            target = changed
            for field in fields[:-1]: target = target[field]
            target[fields[-1]] = value
            with self.subTest(fields=fields), self.assertRaises(ValueError):
                probe.validate_disabled_control(1, json.dumps(changed))

    # Value: protects=actual deadline evidence; fails_when=bare errors or impossible attempt records pass; why_new=old gate ignores attempts; seam=none.
    def test_disabled_control_reconciles_all_emitted_observation_fields(self):
        captured = [{'frame': '5'}, {'frame': '4'}]
        original = gameplay_diagnostic()
        probe.validate_gameplay_diagnostic(json.dumps(original), captured)
        pending = copy.deepcopy(original)
        pending['attempts'][0] = {'started_ms': 19950, 'completed_ms': None}
        pending['evaluations'][0] = None
        pending['round_started_ms'] = 19950
        probe.validate_gameplay_diagnostic(json.dumps(pending), captured)
        late = copy.deepcopy(original)
        late['attempts'][0] = {'started_ms': 19950, 'completed_ms': 20000}
        late['evaluations'][0] = {'elapsed_ms': 20000, 'frame': 39, 'done': True, 'progress': None}
        probe.validate_gameplay_diagnostic(json.dumps(late), captured, expired_peer=0)
        for fields, value in [(('round_started_ms',), 19949), (('evaluations', 0), original['evaluations'][0]),
                              (('attempts', 0, 'started_ms'), 19899)]:
            changed = copy.deepcopy(pending)
            target = changed
            for field in fields[:-1]: target = target[field]
            target[fields[-1]] = value
            with self.subTest(pending=fields), self.assertRaisesRegex(ValueError, 'watchdog diagnostic'):
                probe.validate_gameplay_diagnostic(json.dumps(changed), captured)
        mutations = [
            (('evaluations',), []), (('attempts',), []), (('round_started_ms',), -1),
            (('round_started_ms',), 20001), (('round_started_ms',), 19000),
            (('evaluations', 0, 'elapsed_ms'), -1), (('evaluations', 0, 'elapsed_ms'), 20001),
            (('evaluations', 0, 'frame'), 39), (('evaluations', 0, 'done'), True),
            (('evaluations', 0, 'progress', 'acked'), [40]), (('last_samples', 0, 'frame'), 5.0),
            (('last_samples', 0, 'progress', 'received'), [True]),
            (('attempts', 0, 'started_ms'), 20001), (('attempts', 0, 'started_ms'), 19901),
            (('attempts', 0, 'completed_ms'), 20001), (('attempts', 0, 'completed_ms'), None),
            (('attempts', 0, 'completed_ms'), 19899), (('attempts', 0, 'started_ms'), None),
        ]
        for fields, value in mutations:
            changed = copy.deepcopy(original)
            target = changed
            for field in fields[:-1]: target = target[field]
            target[fields[-1]] = value
            with self.subTest(fields=fields, value=value), self.assertRaisesRegex(ValueError, 'watchdog diagnostic'):
                probe.validate_gameplay_diagnostic(json.dumps(changed), captured)
        for fields in [('evaluations',), ('attempts',), ('round_started_ms',), ('attempts', 0, 'completed_ms')]:
            changed = copy.deepcopy(original)
            target = changed
            for field in fields[:-1]: target = target[field]
            del target[fields[-1]]
            with self.subTest(missing=fields), self.assertRaisesRegex(ValueError, 'watchdog diagnostic'):
                probe.validate_gameplay_diagnostic(json.dumps(changed), captured)
        failed = {'failure': 'Error: peer 1 gameplay stalled', 'errors': [], 'records': [],
                  'failed_rooms': [{'players': 2, 'peers': [
                      {'index': 0, 'frame': '5', 'rtc': {'channels': [{'id': 3, 'blocked_reads': 10, 'buffered_amount': 262144}]}},
                      {'index': 1, 'frame': '4'}]}]}
        with self.assertRaisesRegex(ValueError, 'gameplay watchdog'):
            probe.validate_disabled_control(1, json.dumps(failed))
        failed['failure'] = 'Error: peer 0 gameplay stalled ' + json.dumps(late)
        self.assertEqual(probe.validate_disabled_control(1, json.dumps(failed)), failed)
        for index in (0, 1):
            changed = copy.deepcopy(original)
            changed['peers'][index]['changed_ms'] = 100
            failed['failure'] = f'Error: peer {index} gameplay stalled ' + json.dumps(changed)
            with self.subTest(named=index), self.assertRaisesRegex(ValueError, 'named peer'):
                probe.validate_disabled_control(1, json.dumps(failed))

    # Value: protects=single failure ordering; fails_when=accepted expiry or two rejected siblings pass; why_new=old schema checks only bounds; seam=none.
    def test_disabled_diagnostic_requires_the_actual_timer_or_sample_failure_order(self):
        original = gameplay_diagnostic()
        captured = [{'frame': '5'}, {'frame': '4'}]
        timely = copy.deepcopy(original)
        timely['last_samples'][0]['elapsed_ms'] = 19999.999
        timely['evaluations'][0] = copy.deepcopy(timely['last_samples'][0])
        timely['attempts'][0]['completed_ms'] = 19999.999
        probe.validate_gameplay_diagnostic(json.dumps(timely), captured)
        asymmetric = copy.deepcopy(original)
        asymmetric['peers'][1]['changed_ms'] = 100
        asymmetric['last_samples'][1]['elapsed_ms'] = 20000
        asymmetric['evaluations'][1] = copy.deepcopy(asymmetric['last_samples'][1])
        asymmetric['attempts'][1]['completed_ms'] = 20000
        probe.validate_gameplay_diagnostic(json.dumps(asymmetric), captured)
        mutants = []
        for elapsed in (20000, 20001):
            changed = copy.deepcopy(original)
            changed['elapsed_ms'] = changed['round_started_ms'] = elapsed
            changed['last_samples'][0]['elapsed_ms'] = elapsed
            changed['evaluations'][0] = copy.deepcopy(changed['last_samples'][0])
            changed['attempts'][0]['completed_ms'] = elapsed
            mutants.append((f'accepted_{elapsed}', changed))
        changed = copy.deepcopy(original)
        changed['round_started_ms'] = 19950
        mutants.append(('stale_round', changed))
        late = copy.deepcopy(original)
        late['evaluations'][0] = {'elapsed_ms': 20000, 'frame': 39, 'done': True, 'progress': None}
        late['attempts'][0] = {'started_ms': 19950, 'completed_ms': 20000}
        mutants.append(('timer_after_sample_failure', late))
        both = copy.deepcopy(late)
        both['evaluations'][1] = copy.deepcopy(both['evaluations'][0])
        both['attempts'][1] = copy.deepcopy(both['attempts'][0])
        mutants.append(('two_failed_samples', both))
        older = copy.deepcopy(late)
        older['elapsed_ms'] = older['round_started_ms'] = 20001
        mutants.append(('sample_failure_then_later_diagnostic', older))
        rejected_pair = copy.deepcopy(late)
        rejected_pair['evaluations'][1] = copy.deepcopy(rejected_pair['evaluations'][0])
        rejected_pair['attempts'][1] = copy.deepcopy(rejected_pair['attempts'][0])
        with self.assertRaisesRegex(ValueError, 'watchdog diagnostic'):
            probe.validate_gameplay_diagnostic(json.dumps(rejected_pair), captured, expired_peer=0)
        with self.assertRaisesRegex(ValueError, 'watchdog diagnostic'):
            probe.validate_gameplay_diagnostic(json.dumps(older), captured, expired_peer=0)
        asymmetric['evaluations'][0] = copy.deepcopy(late['evaluations'][0])
        asymmetric['attempts'][0] = copy.deepcopy(late['attempts'][0])
        probe.validate_gameplay_diagnostic(json.dumps(asymmetric), captured, expired_peer=0)
        for label, changed in mutants:
            with self.subTest(label=label), self.assertRaisesRegex(ValueError, 'watchdog diagnostic'):
                probe.validate_gameplay_diagnostic(json.dumps(changed), captured)
        failed = {'failure': '', 'errors': [], 'records': [], 'failed_rooms': [{'players': 2, 'peers': [
            {'index': 0, 'frame': '5', 'rtc': {'channels': [{'id': 3, 'blocked_reads': 10, 'buffered_amount': 262144}]}},
            {'index': 1, 'frame': '4'}]}]}
        for label, changed, index in [('accepted_named_peer', original, 0), ('wrong_named_peer', late, 1),
                                      ('two_failed_samples', both, 0), ('late_diagnostic', older, 0)]:
            failed['failure'] = f'Error: peer {index} gameplay stalled ' + json.dumps(changed)
            with self.subTest(path=label), self.assertRaisesRegex(ValueError, 'watchdog diagnostic'):
                probe.validate_disabled_control(1, json.dumps(failed))
        absolute = copy.deepcopy(late)
        absolute['elapsed_ms'] = absolute['round_started_ms'] = 240000
        absolute['evaluations'][0]['elapsed_ms'] = absolute['attempts'][0]['completed_ms'] = 240000
        failed['failure'] = 'Error: peer 0 gameplay stalled ' + json.dumps(absolute)
        with self.assertRaisesRegex(ValueError, 'watchdog diagnostic'):
            probe.validate_disabled_control(1, json.dumps(failed))

    def test_correlated_overlap_rejects_malformed_protocol_and_changed_original_inputs(self):
        original = mixed_evidence()
        payload = original['records'][0]['peers'][0]['result']['records'][0]['mixed']['overlap']['payload']
        raw = bytes.fromhex(payload)
        mutants = [('truncated', b'\x00')]
        for offset, value in [(0, 0), (4, VERSION + 1), (6, 4), (7, 1), (32, 0), (33, 2), (40, 0), (len(raw) - 1, 0)]:
            changed = bytearray(raw)
            changed[offset] = value
            mutants.append((str(offset), bytes(changed)))
        for label, changed in mutants:
            result = copy.deepcopy(original)
            for peer in result['records'][0]['peers']:
                state = peer['result']['records'][0]['mixed']
                if state['overlap']: state['overlap']['payload'] = changed.hex()
                state['relay_payloads'] = [changed.hex() if value == payload else value for value in state['relay_payloads']]
                for channel in peer['rtc']['channels']:
                    for field in ('earlySent', 'earlyReceived'):
                        if field in channel:
                            channel[field] = [changed.hex() if value == payload else value for value in channel[field]]
            with self.subTest(label=label), self.assertRaisesRegex(ValueError, 'overlap protocol|original input'):
                probe.validate_browser(result, False, mixed=True)

    def test_disabled_control_requires_a_real_gameplay_diagnostic_not_a_prefix(self):
        failure = {'failure': '', 'errors': [], 'records': [], 'failed_rooms': [{'players': 2, 'peers': [
            {'index': 0, 'frame': '5', 'rtc': {'channels': [{'id': 3, 'blocked_reads': 10, 'buffered_amount': 262144}]}},
            {'index': 1, 'frame': '4', 'rtc': {'channels': []}}]}]}
        for suffix in ['not-json', json.dumps({'peers': [{'frame': 39, 'final_ms': 10, 'done': False}]})]:
            failure['failure'] = 'Error: page evaluation exceeded active progress deadline ' + suffix
            with self.subTest(suffix=suffix), self.assertRaisesRegex(ValueError, 'watchdog diagnostic'):
                probe.validate_disabled_control(1, json.dumps(failure))

    def test_engine_pin_rejects_appended_bytes_despite_unchanged_version_text(self):
        with tempfile.TemporaryDirectory() as directory:
            engine = Path(directory) / "godot"
            engine.write_bytes(b"pinned editor executable version4.3")
            expected = probe.digest(engine)
            probe.validate_engine(engine, expected)
            engine.write_bytes(engine.read_bytes() + b"appended mutant")
            with self.assertRaisesRegex(ValueError, "differs from pinned editor archive"):
                probe.validate_engine(engine, expected)

    def test_import_metadata_is_frozen_while_authored_file_mutations_fail(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            script, icon, metadata = root / 'game.gd', root / 'icon.png', root / 'icon.png.import'
            script.write_text('extends Node\n')
            icon.write_bytes(b'original asset')
            metadata.write_text('old editor metadata')
            paths = {'addon': root}
            before = probe.inventory(paths)
            metadata.write_text('new editor metadata')
            (root / 'game.gd.uid').write_text('uid://generated')
            frozen = probe.freeze_after_import(paths, before)
            self.assertIn('addon/game.gd.uid', frozen)
            self.assertNotEqual(before['addon/icon.png.import'], frozen['addon/icon.png.import'])
            script.write_text('extends RefCounted\n')
            with self.assertRaisesRegex(ValueError, 'authored Web source changed'):
                probe.freeze_after_import(paths, before)
            script.write_text('extends Node\n')
            (root / 'unowned.gd.uid').write_text('uid://orphan')
            with self.assertRaisesRegex(ValueError, 'unexpected editor-generated Web file'):
                probe.freeze_after_import(paths, before)

    def test_missing_gameplay_or_transport_evidence_is_rejected(self):
        for faults in (False, True):
            original = evidence(faults)
            self.assertEqual(probe.validate_browser(original, faults), original)
            mutants = []
            for field, value in [('canonical_comparisons', 37), ('minimum_confirmed', 37), ('frames_submitted', 39),
                                 ('rollback_loads', 0), ('active_comparisons', 0), ('players', True)]:
                changed = copy.deepcopy(original)
                changed['records'][0]['peers'][0]['result']['records'][0][field] = value
                mutants.append((field, changed))
            for field, value in [('sent', 0), ('received', 0), ('dropped', 0 if faults else 1), ('reordered', 0 if faults else 1)]:
                changed = copy.deepcopy(original)
                changed['records'][0]['peers'][0]['rtc'][field] = value
                mutants.append(('rtc_' + field, changed))
            for field, value in [('ordered', True), ('maxPacketLifeTime', 0), ('maxRetransmits', 0), ('id', 1), ('negotiated', False)]:
                changed = copy.deepcopy(original)
                changed['records'][0]['peers'][0]['rtc']['channels'][2][field] = value
                mutants.append(('channel_' + field, changed))
            for field, value in [('binary_receives', 1), ('passed', False)]:
                changed = copy.deepcopy(original)
                changed['records'][0]['peers'][0]['result'][field] = value
                mutants.append(('result_' + field, changed))
            changed = copy.deepcopy(original)
            del changed['records'][0]['peers'][0]['rtc']['channels'][2]['maxRetransmits']
            mutants.append(('missing_max_retransmits', changed))
            changed = copy.deepcopy(original)
            changed['records'][0]['peers'][0]['rtc']['teardown']['connections_created'] += 1
            mutants.append(('orphan_connection', changed))
            changed = copy.deepcopy(original)
            changed['records'][2]['peers'].pop()
            mutants.append(('missing_peer', changed))
            changed = copy.deepcopy(original)
            changed['records'].pop()
            mutants.append(('missing_count', changed))
            for label, changed in mutants:
                with self.subTest(faults=faults, mutation=label), self.assertRaises(ValueError):
                    probe.validate_browser(changed, faults)

    def test_clean_two_peer_room_requires_repeated_polls_and_closed_input_replay(self):
        original = evidence(False)
        self.assertEqual(probe.validate_browser(original, False), original)
        changes = [
            (('result', 'records', 0, 'repeat_polls'), None),
            (('result', 'records', 0, 'repeat_polls', 'frame'), 2),
            (('result', 'records', 0, 'repeat_polls', 'sent'), [0, 0, 0]),
            (('result', 'records', 0, 'repeat_polls', 'received'), [0, 33, 0]),
            (('result', 'records', 0, 'repeat_polls', 'received'), [0, 0, 0]),
            (('result', 'records', 0, 'repeat_polls', 'consumed'), [1, 1, 0]),
            (('result', 'records', 0, 'repeat_polls', 'admitted'), []),
            (('rtc', 'lateInput', 'live'), None),
            (('rtc', 'lateInput', 'liveHandler'), None),
            (('result', 'records', 0, 'repeat_polls', 'closed_codes'), [2, 0, 2]),
            (('rtc', 'lateInput', 'original'), ''),
            (('rtc', 'lateInput', 'afterClose'), '00'),
            (('rtc', 'teardown', 'websockets'), 0),
            (('rtc', 'channels', 2, 'maximumBuffered'), 262145),
            (('result', 'records', 0, 'repeat_polls', 'uuid'), '00000000-0000-0000-0000-000000000000'),
        ]
        for path, value in changes:
            changed = copy.deepcopy(original)
            peer = changed['records'][0]['peers'][1]
            for key in path[:-1]:
                peer = peer[key]
            peer[path[-1]] = value
            with self.subTest(path=path), self.assertRaisesRegex(ValueError, 'repeated WebRTC polling'):
                probe.validate_browser(changed, False)
        changed = copy.deepcopy(original)
        admitted = changed['records'][0]['peers'][1]['result']['records'][0]['repeat_polls']['admitted']
        admitted.append(copy.deepcopy(admitted[0]))
        with self.assertRaisesRegex(ValueError, 'repeated WebRTC polling'):
            probe.validate_browser(changed, False)
        changed = copy.deepcopy(original)
        late = changed['records'][0]['peers'][1]['rtc']['lateInput']
        late['original'] = late['afterClose'] = late['original'][:-2] + 'ff'
        with self.assertRaisesRegex(ValueError, 'repeated WebRTC polling original input bytes changed'):
            probe.validate_browser(changed, False)

    def test_retired_generation_requires_distinct_authority_and_held_original_input(self):
        original = evidence(False)
        changes = [
            (('result', 'records', 0, 'repeat_polls', 'generation', 'replacement'), '20000000-0000-0000-0000-000000000000'),
            (('result', 'records', 0, 'repeat_polls', 'generation', 'plan_peers'), []),
            (('result', 'records', 0, 'repeat_polls', 'generation', 'retired_revision'), 2),
            (('result', 'records', 0, 'repeat_polls', 'generation', 'retired_codes'), [2, 0, 2]),
            (('result', 'records', 0, 'repeat_polls', 'generation', 'frame'), 41),
            (('result', 'records', 0, 'repeat_polls', 'generation', 'latest_remote'), 40),
            (('rtc', 'generationInput', 'held'), None),
            (('rtc', 'generationInput', 'released'), 'ff'),
            (('rtc', 'generationInput', 'handlerFence'), False),
            (('result', 'records', 0, 'repeat_polls', 'generation', 'signaling_open'), False),
        ]
        for path, value in changes:
            changed = copy.deepcopy(original)
            peer = changed['records'][0]['peers'][1]
            for key in path[:-1]:
                peer = peer[key]
            peer[path[-1]] = value
            with self.subTest(path=path), self.assertRaisesRegex(ValueError, 'retired WebRTC generation'):
                probe.validate_browser(changed, False)
        changed = copy.deepcopy(original)
        sender, recipient = (peer['rtc']['generationInput'] for peer in changed['records'][0]['peers'])
        corrupted = sender['sent'][0][:-2] + 'ff'
        sender['sent'][0] = recipient['held'] = recipient['released'] = corrupted
        with self.assertRaisesRegex(ValueError, 'retired WebRTC generation original input bytes changed'):
            probe.validate_browser(changed, False)

    def test_retained_plan_requires_both_authority_transitions_and_resource_closure(self):
        # Value: protects=observable replacement and retirement; fails_when=skipped generation or duplicate role certifies;
        # why_new=real late join changes the roster; seam=existing exported receipt
        for mode, changes in (('roundtrip', 2), ('offerer', 1)):
            original = evidence(False)
            peers = original['records'][0]['peers']
            uuids = [peer['result']['records'][0]['repeat_polls']['uuid'] for peer in peers]
            for index, peer in enumerate(peers):
                row = peer['result']['records'][0]['repeat_polls']
                retired = row.pop('generation')
                revision = retired['initial_revision']
                initial = {'generation': retired['initial'], 'uuid': uuids[1 - index], 'initiate': index == 0, 'revision': revision}
                changed = dict(initial, generation=retired['replacement']) if changes == 2 else dict(initial, initiate=index != 0)
                changed['revision'] += 1
                retired['authorities'] = [initial, dict(initial), changed] + ([dict(initial, revision=revision + 2)] if changes == 2 else [])
                retired['retired_revision'] = revision + changes
                row['retained_plan'] = retired
                rtc = peer['rtc']
                rtc['generationInput']['replacementOpen'] = list(range(3 * changes, 3 * changes + 3))
                retired.update(pending=peers[1]['rtc']['generationInput']['held'] if index == 0 else '',
                               native_pending=0, staged_in_native=index, confirmed_state=probe.canonical_history(38)[-1])
                rtc['channels'] += [{'id': channel, 'sent': 0, 'received': 0} for _ in range(changes) for channel in (1, 2, 3)]
                rtc['teardown'].update(channels=len(rtc['channels']), connections=changes + 1, connections_created=changes + 1,
                                       websockets=1, websockets_created=1)
            self.assertEqual(probe.validate_browser(original, False, plan_replacement=mode), original)
            for field, value in (('retired_revision', 1), ('retired_codes', [2, 2, 0]), ('room', uuids[0]), ('native_pending', 1),
                                 ('staged_in_native', 0), ('confirmed_state', '00')):
                changed = copy.deepcopy(original)
                changed['records'][0]['peers'][1]['result']['records'][0]['repeat_polls']['retained_plan'][field] = value
                with self.subTest(mode=mode, field=field), self.assertRaisesRegex(ValueError, 'retained WebRTC plan'):
                    probe.validate_browser(changed, False, plan_replacement=mode)
            changed = copy.deepcopy(original)
            authorities = changed['records'][0]['peers'][1]['result']['records'][0]['repeat_polls']['retained_plan']['authorities']
            authorities[2] = dict(authorities[0])
            with self.subTest(mode=mode), self.assertRaisesRegex(ValueError, 'retained WebRTC plan'):
                probe.validate_browser(changed, False, plan_replacement=mode)
            changed = copy.deepcopy(original)
            authorities = changed['records'][0]['peers'][1]['result']['records'][0]['repeat_polls']['retained_plan']['authorities']
            authorities[1]['revision'] = authorities[2]['revision']
            with self.assertRaisesRegex(ValueError, 'retained WebRTC plan'):
                probe.validate_browser(changed, False, plan_replacement=mode)

    def test_performance_report_requires_complete_timed_work_and_native_payload_bytes(self):
        original = evidence(False)
        for room in original['records']:
            for peer in room['peers']:
                peer['result']['records'][0]['performance_samples'] = [
                    {'frame': frame, 'transport_us': frame * 2, 'transport_polls': 3, 'receipt_wait_turns': frame - 8,
                     'receipt_wait_us': (frame - 8) * 100, 'step_us': frame * 3, 'client_us': frame, 'callbacks': 2}
                    for frame in range(8, 40)
                ]
                rtc = peer['rtc']
                for channel in rtc['channels']:
                    if channel['id'] == 3:
                        channel['maximumBuffered'] = 128
                        channel['performance'] = {
                            'sent': [[1_000 + frame * 2_000, 75, 128] for frame in range(32)],
                            'received': [[2_000 + frame * 2_000, 75] for frame in range(32)],
                        }
                links = room['players'] - 1
                rtc.update(sent=40 * links, received=40 * links)
                rtc['performance'] = {'startedUs': 0, 'endedUs': 250_000, 'elapsedMs': 250, 'overflow': False,
                                      'sentBytes': 2400 * links, 'receivedBytes': 2400 * links, 'sentPackets': 32 * links,
                                      'receivedPackets': 32 * links, 'maximumBuffered': 128}
        summary = probe.summarize_performance(probe.validate_browser(original, False))[0]['peers'][0]
        self.assertEqual(summary['core_and_protocol_us_per_step'], {'p50': 46, 'p95': 76, 'p99': 78})
        self.assertEqual(summary['receipt_wait_frames'], 31)
        self.assertEqual(summary['sent_payload_bytes_per_second'], 9600)
        changes = [
            (('result', 'records', 0, 'performance_samples'), [], 'frame inventory'),
            (('result', 'records', 0, 'performance_samples', 0, 'frame'), 9, 'frame 8'),
            (('result', 'records', 0, 'performance_samples', 0, 'transport_polls'), 0, 'frame 8'),
            (('result', 'records', 0, 'performance_samples', 0, 'client_us'), 25, 'frame 8'),
            (('result', 'records', 0, 'performance_samples', 1, 'receipt_wait_us'), 0, 'frame 9'),
            (('rtc', 'performance', 'elapsedMs'), 0, 'measurement interval'),
            (('rtc', 'channels', 2, 'performance', 'sent', 0, 0), -1, 'channel packet timestamps'),
            (('rtc', 'performance', 'overflow'), True, 'measurement interval'),
            (('rtc', 'channels', 2, 'performance', 'received'), [], 'channel packet count'),
            (('rtc', 'channels', 1, 'performance'), {}, 'channel inventory'),
            (('rtc', 'channels', 2, 'performance', 'sent', 0, 1), 43, 'channel packet width'),
            (('rtc', 'channels', 2, 'performance', 'sent', 0, 2), 262145, 'channel buffered amount'),
            (('rtc', 'channels', 2, 'performance', 'received', 1, 0), 1_500, 'channel packet timestamps'),
            (('rtc', 'performance', 'sentBytes'), 0, 'sent packet bytes'),
            (('rtc', 'performance', 'receivedPackets'), True, 'received packet bytes'),
            (('rtc', 'performance', 'maximumBuffered'), 262145, 'buffered amount'),
        ]
        for path, value, reason in changes:
            changed = copy.deepcopy(original)
            parent = changed['records'][0]['peers'][0]
            for key in path[:-1]:
                parent = parent[key]
            parent[path[-1]] = value
            with self.subTest(path=path), self.assertRaisesRegex(ValueError, reason):
                probe.summarize_performance(probe.validate_browser(changed, False))
        for field in ('step_us', 'client_us', 'transport_us'):
            changed = copy.deepcopy(original)
            samples = changed['records'][0]['peers'][0]['result']['records'][0]['performance_samples']
            for sample in samples:
                sample[field] = 0
                if field == 'step_us':
                    sample['client_us'] = 0
            with self.subTest(field=field), self.assertRaisesRegex(ValueError, 'timing work missing'):
                probe.summarize_performance(probe.validate_browser(changed, False))
        changed = copy.deepcopy(original)
        for room in changed['records']:
            for peer in room['peers']:
                peer['rtc']['performance'].update(sentBytes=44, receivedBytes=44, sentPackets=1, receivedPackets=1)
        with self.assertRaisesRegex(ValueError, 'sent packet bytes'):
            probe.summarize_performance(probe.validate_browser(changed, False))
        samples = original['records'][0]['peers'][0]['result']['records'][0]['performance_samples']
        samples[0].update(step_us=0, client_us=0, transport_us=0)
        probe.summarize_performance(probe.validate_browser(original, False))

        used_us = sum(sample['step_us'] + sample['transport_us'] + sample['receipt_wait_us'] for sample in samples)
        samples[1]['receipt_wait_us'] += 250_000 - used_us
        probe.summarize_performance(probe.validate_browser(original, False))
        samples[1]['receipt_wait_us'] += 1
        with self.assertRaisesRegex(ValueError, 'timed work exceeds the measurement interval'):
            probe.summarize_performance(probe.validate_browser(original, False))

    def test_restore_control_rejects_an_unrelated_failure(self):
        result = {'passed': True, 'corrupt': True, 'defaultFactory': False, 'faults': False, 'browser_instances': 2, 'errors': [],
                  'records': [{'players': 2, 'peers': [{'result': {'passed': False,
                      'failure': {'stage': 'gameplay', 'errors': ['canonical_prefix_frame_1']}}} for _ in range(2)]}]}
        self.assertEqual(probe.validate_restore_control(result), result)
        for stage, errors in [('configure_rollback', ['configure_direct_1']), ('gameplay', []), ('gameplay', ['protocol_error'])]:
            changed = copy.deepcopy(result)
            changed['records'][0]['peers'][0]['result']['failure'].update(stage=stage, errors=errors)
            with self.subTest(stage=stage, errors=errors), self.assertRaises(ValueError):
                probe.validate_restore_control(changed)

    def test_default_factory_control_still_requires_exact_handshake_error(self):
        result = {'passed': True, 'corrupt': False, 'defaultFactory': True, 'faults': False, 'browser_instances': 2, 'errors': [],
                  'records': [{'players': 2, 'peers': [{'result': {'passed': False,
                      'failure': {'stage': 'handshake', 'errors': ['direct_poll_3_peer_0']}}} for _ in range(2)]}]}
        self.assertEqual(probe.validate_restore_control(result, 'default'), result)
        for stage, errors in [('connect_mesh', ['direct_poll_3_peer_0']), ('handshake', ['wait_timeout_handshake']), ('handshake', [])]:
            changed = copy.deepcopy(result)
            changed['records'][0]['peers'][0]['result']['failure'].update(stage=stage, errors=errors)
            with self.subTest(stage=stage, errors=errors), self.assertRaises(ValueError):
                probe.validate_restore_control(changed, 'default')

    def test_actual_browser_call_uses_room_count_budget_and_routes_capture_timeout(self):
        source = ast.parse(inspect.getsource(probe.run_probe))
        calls = [node for node in ast.walk(source) if isinstance(node, ast.Call)
                 and isinstance(node.func, ast.Name) and node.func.id == 'run_browser']
        self.assertEqual(len(calls), 1)
        arguments = [keyword.value for keyword in calls[0].keywords if keyword.arg == 'rooms']
        self.assertEqual(len(arguments), 1, 'actual launcher must supply the room budget')
        expression = compile(ast.Expression(arguments[0]), 'actual_launcher_budget', 'eval')
        waves = [node for node in ast.walk(source) if isinstance(node, ast.Call)
                 and isinstance(node.func, ast.Name) and node.func.id == 'run_wave']
        self.assertEqual(len(waves), 1, 'the launcher must route every label through one wave runner')
        overlap = ast.dump(waves[0].args[1])
        self.assertEqual(overlap, ast.dump(ast.parse("pair == ('chromium', 'chromium')", mode='eval').body),
                         'only the exact all-chromium pair may overlap; headed pairs must stay serial')
        expected_rooms = {'clean': 3, 'faults': 3, 'mixed': 3, 'mixed-default': 3, 'mixed-close': 3, 'mixed-restore': 3,
                          'corrupt': 1, 'default': 1, 'mixed-disabled': 1, 'recording-pressure': 1, 'recording-asymmetric': 3,
                          'peer-drop': 1, 'peer-drop-corrupt': 1, 'peer-drop-close': 1,
                          'peer-drop-answer': 1, 'peer-drop-relay': 1, 'peer-drop-missing': 1,
                          'peer-drop-missing-lost': 1, 'peer-drop-donor-process': 1,
                          'peer-drop-commit': 1,
                          'peer-drop-second': 1, 'peer-drop-overlap': 1, 'peer-drop-second-after-ack': 1, 'peer-drop-second-last-turn': 1,
                          'peer-drop-rollback': 1, 'peer-drop-foreign': 1,
                          'peer-drop-room': 1, 'peer-drop-room-continue': 1, 'peer-drop-process': 1,
                          'peer-drop-process-missing': 1, 'peer-drop-room-after-drop': 1,
                          'peer-drop-room-before-drop': 1}
        for label, expected in expected_rooms.items():
            rooms = eval(expression, {'label': label, 'room_count': webrtc_runner.room_count})
            self.assertEqual(rooms, expected, f'{label} must budget its actual room count')
            timeout = 1500 if rooms == 3 else 540
            with self.subTest(label=label), patch.object(webrtc_runner, 'capture', return_value=(0, 'ok')) as capture:
                self.assertEqual(webrtc_runner.run_browser(['node', label], {}, Path('owned.log'), rooms), 'ok')
                capture.assert_called_once_with(['node', label], {}, Path('owned.log'), timeout=timeout, cancel=None)
                handle = owned_process.CancelHandle()
                self.assertEqual(webrtc_runner.run_browser(['node', label], {}, Path('owned.log'), rooms, cancel=handle), 'ok')
                capture.assert_called_with(['node', label], {}, Path('owned.log'), timeout=timeout, cancel=handle)
        with patch.object(webrtc_runner, 'capture') as capture:
            with self.assertRaises(ValueError):
                webrtc_runner.run_browser(['node'], {}, Path('owned.log'), True)
            capture.assert_not_called()
            with self.assertRaises(ValueError):
                webrtc_runner.room_count('unknown-label')
            capture.assert_not_called()

    def test_room_tables_bind_the_browser_ground_truth(self):
        source = (ROOT / 'scripts/reference/browser/webrtc.cjs').read_text()
        self.assertIn("const counts = recordingPressure ? [2] : dropOverlap ? [4] : peerDrop ? [3] : "
                      "(corrupt || defaultFactory || disableFallback) ? [2] : [2, 4, 8];", source)
        self.assertIn("recordingAsymmetric ? ['changing', 'neutral', 'withheld'].map(mode => ({ count: 2, mode }))", source)
        for label, rooms in webrtc_runner.ROOM_COUNTS.items():
            self.assertIn(label, webrtc_runner.PEAK_PLAYERS)
            peak = webrtc_runner.PEAK_PLAYERS[label]
            if label == 'recording-asymmetric':
                self.assertEqual((rooms, peak), (3, 2))
            elif rooms == 3:
                self.assertEqual(peak, 8, f'{label} runs 2/4/8-player rooms, so its peak is one eight-player room')
            elif label == 'peer-drop-overlap':
                self.assertEqual(peak, 4, 'the coordinated overlap needs a four-player room')
            else:
                # A single-room peak drifting 2<->3 passes this class check; the
                # 3->2 direction fails the exact wave-plan assertions above and
                # 2->3 only packs more conservatively, so the blind spot errs safe.
                self.assertIn(peak, (2, 3), f'{label} runs one room of two or three players')
            self.assertLessEqual(peak, webrtc_runner.MAX_CONCURRENT_PLAYERS)

    def test_direct_label_lists_bind_the_runner_tables(self):
        expected = sorted(set(webrtc_runner.ROOM_COUNTS) - {'mixed', 'mixed-default', 'mixed-close', 'mixed-restore', 'recording-pressure', 'recording-asymmetric'})
        import qualification_transport
        self.assertCountEqual([label for labels in qualification_transport.TRANSPORT.values() for label in labels], webrtc_runner.ROOM_COUNTS)
        text = (ROOT / '.github/workflows/nightly.yml').read_text()
        line = next(line for line in text.splitlines() if line.strip().startswith('labels=('))
        start = text.index(line) + line.index('labels=(') + len('labels=(')
        self.assertEqual(sorted(text[start:text.index(')', start)].split()), expected)

    def test_browser_launcher_routes_every_peer_drop_label(self):
        source = (ROOT / 'scripts/reference/browser/webrtc.cjs').read_text()
        start = source.index('const peerDrop = [')
        end = source.index('].includes(process.argv[4])', start)
        labels = set(re.findall(r"'([^']+)'", source[start:end]))
        self.assertEqual(labels, {label for label in probe.LABELS if label.startswith('peer-drop')},
                         'a peer-drop label missing from the launcher runs as an ordinary room set')

    def test_direct_job_counts_documented_in_jobs_md_match_runner_tables(self):
        direct = [label for label in probe.LABELS
                  if label not in ('mixed', 'mixed-default', 'mixed-close', 'mixed-restore', 'recording-pressure', 'recording-asymmetric')]
        rooms = sum(webrtc_runner.room_count(label) for label in direct)
        waves = webrtc_runner.label_waves(direct, overlap=True)
        peer_drop = [label for label in direct if label.startswith('peer-drop')]
        peer_waves = [wave for wave in waves if any(label.startswith('peer-drop') for label in wave)]
        text = (ROOT / 'docs/reference/jobs.md').read_text()
        self.assertIn(f'{len(direct)} labels, {rooms} rooms in total', text)
        self.assertIn(f"The `direct` job's {len(direct)} labels pack into {len(waves)} waves", text)
        self.assertIn(f'the {len(peer_drop)} `peer-drop` labels share {len(peer_waves)}', text)

    def test_label_waves_hold_the_hosted_page_budget_and_serial_pairs_repeat_history(self):
        serial = webrtc_runner.label_waves(['clean', 'faults'], overlap=False)
        self.assertEqual(serial, [['clean'], ['faults']], 'a headed pair keeps the historical serial run')
        direct = webrtc_runner.label_waves(['clean', 'faults', 'corrupt', 'default', 'mixed-disabled',
                                            'peer-drop', 'peer-drop-corrupt', 'peer-drop-close',
                                            'peer-drop-answer', 'peer-drop-relay', 'peer-drop-missing',
                                            'peer-drop-missing-lost', 'peer-drop-donor-process', 'peer-drop-commit', 'peer-drop-second',
                                            'peer-drop-overlap', 'peer-drop-second-after-ack', 'peer-drop-second-last-turn',
                                            'peer-drop-rollback', 'peer-drop-foreign', 'peer-drop-room',
                                            'peer-drop-room-continue', 'peer-drop-process',
                                            'peer-drop-process-missing', 'peer-drop-room-after-drop',
                                            'peer-drop-room-before-drop'], overlap=True)
        self.assertEqual(direct, [['clean'], ['faults'], ['corrupt', 'default', 'mixed-disabled'],
                                  ['peer-drop', 'peer-drop-corrupt'], ['peer-drop-close', 'peer-drop-answer'],
                                  ['peer-drop-relay', 'peer-drop-missing'],
                                  ['peer-drop-missing-lost', 'peer-drop-donor-process'],
                                  ['peer-drop-commit', 'peer-drop-second'],
                                  ['peer-drop-overlap', 'peer-drop-second-after-ack'],
                                  ['peer-drop-second-last-turn', 'peer-drop-rollback'],
                                  ['peer-drop-foreign', 'peer-drop-room'],
                                  ['peer-drop-room-continue', 'peer-drop-process'],
                                  ['peer-drop-process-missing', 'peer-drop-room-after-drop'],
                                  ['peer-drop-room-before-drop']])
        mixed = webrtc_runner.label_waves(['mixed', 'mixed-default', 'mixed-close', 'mixed-restore', 'recording-pressure', 'recording-asymmetric'], overlap=True)
        self.assertEqual(mixed, [['mixed'], ['mixed-default'], ['mixed-close'], ['mixed-restore'], ['recording-pressure', 'recording-asymmetric']])
        for plan in (direct, mixed, serial):
            for wave in plan:
                self.assertLessEqual(sum(webrtc_runner.PEAK_PLAYERS[label] for label in wave),
                                     webrtc_runner.MAX_CONCURRENT_PLAYERS, f'wave {wave} exceeds the hosted page budget')
        with self.assertRaises(ValueError):
            webrtc_runner.label_waves(['unknown-label'], overlap=True)

    def test_run_wave_joins_packed_members_and_names_failures_in_label_order(self):
        started, finished, handles = [], [], {}
        def operation(label, cancel):
            handles[label] = cancel
            started.append(label)
            if label == 'corrupt':
                raise ValueError('corrupt exploded')
            finished.append(label)
            return f'{label}-record'
        with self.assertRaises(ValueError) as raised:
            webrtc_runner.run_wave(['corrupt', 'default', 'mixed-disabled'], True, operation)
        self.assertIn('corrupt: ValueError: corrupt exploded', str(raised.exception),
                      'the failure class must survive the joined report')
        self.assertEqual(sorted(finished), ['default', 'mixed-disabled'], 'every packed sibling still joins')
        self.assertEqual(sorted(handles), ['corrupt', 'default', 'mixed-disabled'],
                         'every packed member runs under its own cancellation handle')
        self.assertEqual({type(handle) for handle in handles.values()}, {owned_process.CancelHandle},
                         'a packed member must receive a real cancellation handle')
        for handle in handles.values():
            self.assertEqual(handle.cancel(), [], 'a finished member has nothing left to cancel')
        handles.clear()
        results = webrtc_runner.run_wave(['corrupt', 'default', 'mixed-disabled'], True,
                                         lambda label, cancel: f'{label}-record')
        self.assertEqual(results, {'corrupt': 'corrupt-record', 'default': 'default-record', 'mixed-disabled': 'mixed-disabled-record'})
        serial_results, serial_cancels = [], []
        webrtc_runner.run_wave(['corrupt', 'default'], False,
                               lambda label, cancel: (serial_results.append(label), serial_cancels.append(cancel)))
        self.assertEqual(serial_results, ['corrupt', 'default'], 'a serial plan runs labels one at a time in order')
        self.assertEqual(serial_cancels, [None, None], 'a serial label keeps the inline call and receives no handle')

    def test_an_interrupt_in_the_joiner_cancels_active_trees_before_joining(self):
        """The live #397 shape: a slow child wave, an interrupt mid-join, every tree reaped."""
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            marker_code = """
import os, sys, time
pid = os.fork()
if pid == 0:
    os.setsid()
    marker = sys.argv[1] + '.tmp'
    open(marker, 'w').write(str(os.getpid()))
    os.rename(marker, sys.argv[1])
    time.sleep(60)
print('ready', flush=True)
time.sleep(60)
"""
            def operation(label, cancel):
                log, marker = root / f'{label}.log', root / f'{label}.pid'
                log.write_text('')
                owned_process.run([PYTHON, '-c', marker_code, str(marker)], {}, log, 30, cancel=cancel)
                return label
            labels = ('corrupt', 'default')
            began = time.monotonic()
            stop, interrupt_lock = threading.Event(), threading.Lock()

            def interrupt_when_both_children_are_live():
                deadline = time.monotonic() + 20
                while any(not (root / f'{label}.pid').exists() for label in labels) and time.monotonic() < deadline:
                    if stop.wait(0.05):
                        return
                if stop.wait(0.5):  # both workers are inside their collect loop and the joiner inside its join
                    return
                with interrupt_lock:
                    if not stop.is_set():
                        os.kill(os.getpid(), signal.SIGINT)

            interrupter = threading.Thread(target=interrupt_when_both_children_are_live, daemon=True)
            interrupter.start()
            try:
                with self.assertRaises(KeyboardInterrupt):
                    webrtc_runner.run_wave(list(labels), True, operation)
            finally:
                with interrupt_lock:
                    stop.set()
                interrupter.join(timeout=5)
            self.assertFalse(interrupter.is_alive(), 'the signal sender must stop before the test ends')
            elapsed = time.monotonic() - began
            self.assertLess(elapsed, 15, 'the join must not wait out the members\' own 30-second deadlines')
            for label in labels:
                pid = int((root / f'{label}.pid').read_text())
                deadline = time.monotonic() + 5
                while alive(pid) and time.monotonic() < deadline:
                    time.sleep(0.1)
                self.assertFalse(alive(pid), f'the interrupted wave must reap {label} before the join returns')
                text = (root / f'{label}.log').read_text()
                self.assertIn('CANCELLED:', text, 'the cancellation must leave its marker in the log the caller reads')
                reports = [line for line in text.splitlines() if line.startswith('OWNED_PROCESSES:')]
                self.assertLessEqual(len(reports), 1, f'{label} must name its terminations once')
                self.assertEqual(text.count(f"'pid': {pid}"), 1,
                                 f'{label} must name its escaped carrier exactly once (#381)')

    # Value: protects=the joiner responds to a signal delivered to a worker; fails_when=both children run until natural exit;
    # why_new=the process-directed test can interrupt the joiner's wait directly; seam=POSIX thread delivery
    def test_a_signal_delivered_to_a_worker_interrupts_the_joiner(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            worker_ids = {}
            labels = ('corrupt', 'default')
            child = 'import pathlib, sys, time; pathlib.Path(sys.argv[1]).touch(); time.sleep(6)'
            sender_errors = []

            def operation(label, cancel):
                worker_ids[label] = threading.get_ident()
                owned_process.run([PYTHON, '-c', child, str(root / (label + '.ready'))],
                                  {}, root / (label + '.log'), 15, cancel=cancel)

            def signal_worker():
                deadline = time.monotonic() + 5
                while not all((root / (label + '.ready')).exists() for label in labels):
                    if time.monotonic() >= deadline:
                        sender_errors.append('the two owned children did not start')
                        return
                    time.sleep(0.02)
                signal.pthread_kill(worker_ids['default'], signal.SIGTERM)

            def terminate(_signum, _frame):
                raise SystemExit(143)

            previous = signal.signal(signal.SIGTERM, terminate)
            sender = threading.Thread(target=signal_worker)
            sender.start()
            try:
                with self.assertRaisesRegex(SystemExit, '^143$'):
                    webrtc_runner.run_waves((labels,), operation)
            finally:
                sender.join(timeout=5)
                signal.signal(signal.SIGTERM, previous)
            self.assertEqual(sender_errors, [])
            for label in labels:
                self.assertIn('CANCELLED:', (root / (label + '.log')).read_text())

    def test_submission_sits_inside_the_interrupt_handler_that_cancels_the_wave(self):
        """An interrupt landing mid-submission must still cancel every handle (#398 feedback)."""
        source = ast.parse(inspect.getsource(webrtc_runner.run_waves))
        loops = [node for node in ast.walk(source) if isinstance(node, ast.Try)]
        handler = next(node for node in loops
                       if any(isinstance(inner, ast.For) for inner in ast.walk(node))
                       and any(isinstance(call, ast.Call) and isinstance(call.func, ast.Attribute)
                               and call.func.attr == 'cancel' for call in ast.walk(node)))
        submits = [node for node in ast.walk(source) if isinstance(node, ast.ListComp)
                   and any(isinstance(call, ast.Call) and isinstance(call.func, ast.Attribute)
                           and call.func.attr == 'submit' for call in ast.walk(node))]
        self.assertEqual(len(submits), 1, 'the wave submits its members through one comprehension')
        self.assertTrue(submits[0].lineno >= handler.lineno and submits[0].lineno <= handler.end_lineno,
                        'the submission must sit inside the try whose handler cancels every handle')
        cancels = [call for call in ast.walk(handler) if isinstance(call, ast.Call)
                   and isinstance(call.func, ast.Attribute) and call.func.attr == 'cancel']
        self.assertGreaterEqual(len(cancels), 1, 'the handler must cancel the wave handles')

    def test_a_failed_cancel_neither_skips_siblings_nor_replaces_the_interrupt(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            real_cancel = owned_process.CancelHandle.cancel
            calls = []

            def flaky_cancel(self):
                calls.append(self)
                if len(calls) == 1:
                    raise ValueError('sweep exploded')
                return real_cancel(self)

            def operation(label, cancel):
                if label == 'corrupt':
                    raise KeyboardInterrupt  # a worker-side abort drives the joiner's handler
                return f'{label}-record'

            with patch.object(webrtc_runner.owned_process.CancelHandle, 'cancel', flaky_cancel):
                with self.assertRaises(KeyboardInterrupt):
                    webrtc_runner.run_wave(['corrupt', 'default'], True, operation)
            self.assertEqual(len(calls), 2, 'the failing first cancel must not skip the second handle')

    def test_without_an_interrupt_a_failed_member_still_joins_its_slow_sibling(self):
        """The control: no interrupt, so the join keeps its all-members failure semantics."""
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            done = {}

            def operation(label, cancel):
                log = root / f'{label}.log'
                log.write_text('')
                if label == 'corrupt':
                    # A deadline failure inside the member: the wave must still
                    # wait for its slow sibling and name this in label order.
                    owned_process.run([PYTHON, '-c', "import time; print('slow', flush=True); time.sleep(60)"],
                                      {}, log, 2, cancel=cancel)
                    return
                done[label] = owned_process.run([PYTHON, '-c', 'import time; time.sleep(2); print("done")'],
                                                {}, log, 30, cancel=cancel)[1]

            began = time.monotonic()
            with self.assertRaises(ValueError) as raised:
                webrtc_runner.run_wave(['corrupt', 'default'], True, operation)
            self.assertGreaterEqual(time.monotonic() - began, 1.0,
                                    'the join must still wait for the slow sibling when nobody cancels')
            self.assertIn('corrupt: TimeoutExpired', str(raised.exception), 'the deadline failure keeps its class')
            self.assertIn('done', done.get('default', ''),
                          'the slow sibling must have run to completion inside the joined wave')
            self.assertNotIn('CANCELLED:', (root / 'default.log').read_text(),
                             'an ordinary failure must not cancel the surviving sibling')


def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True



if __name__ == '__main__':
    unittest.main()
