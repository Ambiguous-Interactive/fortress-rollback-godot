"""Regression controls for the exported spectator lifecycle receipt."""
import copy
from hashlib import sha256
import json
from pathlib import Path
import tempfile
from struct import pack
from types import SimpleNamespace
import unittest
from unittest import mock

from spectator_browser import _execute, BrowserFailure, owned_process, validate_lifecycle
from spectator_lifecycle import canonical, signed_packet, startup_wire, validate_boundaries


def uuid(value):
    return f'00000000-0000-0000-0000-{value:012d}'


def startup(admission, count):
    offer, accept = (startup_wire(admission, kind) for kind in (4, 5))
    stable = {'sender': admission['host'], 'frame': 0, 'frontier': -1, 'state': canonical(0)}
    held = {**stable, 'retained': [offer], 'queued': 1, 'queued_bytes': 88, 'liveness_us': 10}
    after = {**stable, 'retained': [], 'queued': 0, 'queued_bytes': 0, 'liveness_us': 12}
    dispatched = {'code': 9, 'peer_code': 0, 'received': 1, 'pending': True}
    playback = {'frame': 1, 'state': canonical(1), 'samples': [{'code': 0, 'bytes': '01', 'status': 1}] * 2}
    probe = {'held': {**held, 'carriers': [offer] * count}, 'baseline_liveness_us': 10, 'release_us': 12,
             'release': dispatched.copy(), 'after': after, 'accepts': [accept], 'playback': playback}
    if count > 1:
        probe['accepts'].append(accept)
        probe['release'].update(code=0, pending=False)
        probe.update(idle={'code': 0, 'peer_code': 0, 'received': 0, 'pending': False},
                     retry_carrier=offer, retry_held={**held, 'liveness_us': 12}, retry_release=dispatched,
                     idle_until_us=1_000_012, idle_polls=50, retry_release_us=1_000_014, retry_after={**after, 'liveness_us': 1_000_014})
    total = count + int(count > 1)
    return {'offer_sends': [offer] * total, 'offer_times': [1_000_000 * index for index in range(total)], 'startup_accept': accept}, probe


def observations():
    old = {'room': uuid(1), 'host': uuid(2), 'viewer': uuid(3), 'identity': 'ab' * 32, 'key': 'ac' * 32, 'digest': '12' * 16}
    fresh = {'room': uuid(5), 'host': uuid(6), 'viewer': uuid(7), 'identity': 'ad' * 32, 'key': 'ae' * 32, 'digest': '34' * 16}
    old_host, old_startup = startup(old, 4)
    fresh_host, fresh_startup = startup(fresh, 1)
    first, second = (SimpleNamespace(admission=admission, received=1, done=done)
                     for admission, done in [(old, None), (fresh, {'complete': True})])
    keepalive = signed_packet(old, 3, 0)
    probes, sends = [], []
    for frame, repeats, samples in [(0, 1, b'\x01\x01'), (1, 4, b'\x04\x08'), (44, 4, b'\x05\x05')]:
        row = signed_packet(old, 1, frame, samples + b'\x01\x01')
        carriers = [row, *([keepalive] * repeats)]
        retained = [keepalive, row]
        if frame == 44:
            offer = startup_wire(old, 4)
            carriers.append(offer)
            retained.append(offer)
        fence = f'spectator keepalive batch end {frame}'.encode('ascii').hex()
        sends.append({'confirmed_frame': 47 if frame == 44 else 1, 'carriers': carriers, 'fence': fence})
        held = {'sender': old['host'], 'carriers': carriers.copy(), 'retained': retained, 'queued': len(retained), 'queued_bytes': 252 if frame == 44 else 164,
                'fence': {'sender': old['host'], 'wire': fence, 'receive_code': 4, 'carriers_before_fence': len(carriers)}}
        if frame == 44:
            expiry_queue = {**held, 'frame': 42, 'state': canonical(42), 'frontier': 43, 'liveness_us': 25}
            digest = sha256(bytes.fromhex(row)).hexdigest()
            continue
        release = 15 + frame
        probes.append({
            **held, 'frame': 0, 'state': canonical(0), 'frontier': frame - 1, 'liveness_us': release - 1,
            'liveness_before_us': release - 1, 'release_us': release, 'released': 2, 'release_code': 0, 'release_peer_code': 0,
            'after': {'retained': [], 'queued': 0, 'queued_bytes': 0, 'frontier': frame, 'frame': 0, 'liveness_us': release, 'state': canonical(0)},
            'playback': {'frame': frame + 1, 'state': canonical(frame + 1),
                         'samples': [{'code': 0, 'bytes': f'{value:02x}', 'status': 1} for value in samples]},
        })
    expired = {
        'donePostCount': 0, 'viewerSocketClosed': True, 'result': {
            'passed': True, 'room': old['room'], 'viewer': old['viewer'], 'selected_host': old['host'], 'viewer_seated': False,
            'frames': 42, 'compared': 42, 'tail_pending': 5, 'stalled': 3, 'simulations': 42, 'state': pack('<qqq', 42, 3989, 3997).hex(),
            'before_timeout_us': 1, 'expiry_code': 12, 'expiry_peer_code': 23, 'accepted_at_expiry': 0, 'deadline_us': 10_000_025,
            'tail_gap': {'end_frame': 48, 'missing_frame': 44, 'input_closed': False, 'liveness_time_us': 25},
            'foreign': {'sender': uuid(4), 'sha256': digest, 'receive_code': 5, 'queued': 0, 'liveness_us': 25},
            'late': {'sender': old['host'], 'sha256': digest, 'receive_code': 0, 'queued': 1, 'liveness_us': 25},
            'keepalive_probes': probes, 'expiry_queue': expiry_queue, 'queued_after_expiry': 0, 'bytes_after_expiry': 0, 'expiry_accepts': [],
            'startup_probe': old_startup,
        }
    }
    restarted = {
        'viewerSocketClosed': True, 'result': {
            'room': fresh['room'], 'viewer': fresh['viewer'], 'state': pack('<qqq', 48, 5400, 5208).hex(), 'startup_probe': fresh_startup, 'stale_wire': {
                'sender': fresh['host'], 'sha256': digest, 'receive_code': 4, 'queued': 0, 'before_playback': True,
                'frame': 0, 'state': '00' * 24, 'liveness_before_us': 60, 'liveness_us': 60,
            }
        }
    }
    seats = {'host': {**old_host, 'tail_frame': 44, 'tail_sha256': digest, 'host_rollbacks': 47, 'keepalive_sends': sends}, 'remote': {'player_uuid': uuid(4)}}
    fresh_seats = {'host': fresh_host, 'remote': {'player_uuid': uuid(8)}}
    return expired, restarted, seats, fresh_seats, first, second


def expired_observer_report():
    host = {'passed': True, 'frames': 48, 'seated_rows': 48, 'seated_players': 2, 'confirmed': 47,
            'slot': 0, 'seated_relay_receives': 1, 'exact_first_row_retry': True, 'exact_first_seated_retry': True}
    return {'browser': 'Chromium', 'version': 'test', 'errors': [], 'result': {'passed': True}, 'seats': {
        'host': host, 'remote': {**host, 'slot': 1}, 'socketsClosed': True,
    }}


class LifecycleTest(unittest.TestCase):
    # Value: protects=gap, strict expiry, and fresh-lifetime evidence; fails_when=any can be forged or omitted; why_new=other rooms never expire at a queued tail; seam=receipt
    def test_receipt_requires_each_observed_boundary(self):
        valid = observations()
        validate_boundaries(*valid)
        for room, path, changed, message in [
            (0, ['donePostCount'], 1, 'no completion before expiry'),
            (0, ['result', 'simulations'], 43, 'stalled canonical state'),
            (0, ['result', 'tail_gap', 'missing_frame'], 43, 'authenticated END and gap'),
            (0, ['result', 'tail_gap', 'input_closed'], True, 'authenticated END and gap'),
            (0, ['result', 'foreign', 'receive_code'], 0, 'foreign bytes'),
            (0, ['result', 'foreign', 'liveness_us'], 26, 'unchanged liveness'),
            (0, ['result', 'late', 'queued'], 0, 'queued at expiry'),
            (0, ['result', 'late', 'sha256'], '34' * 32, 'queued at expiry'),
            (0, ['result', 'accepted_at_expiry'], 1, 'exact expiry'),
            (0, ['result', 'keepalive_probes', 0, 'carriers'], [], 'single keepalive received carriers'),
            (0, ['result', 'keepalive_probes', 1, 'carriers', 4], 'ab' * 80, 'keepalive burst received carriers'),
            (0, ['result', 'keepalive_probes', 1, 'retained', 0], 'ab' * 80, 'keepalive burst retained FIFO'),
            (0, ['result', 'keepalive_probes', 1, 'fence', 'receive_code'], 0, 'keepalive burst ingress fence'),
            (0, ['result', 'keepalive_probes', 1, 'fence', 'carriers_before_fence'], 1, 'keepalive burst ingress fence'),
            (0, ['result', 'keepalive_probes', 1, 'queued'], 5, 'keepalive burst retained FIFO'),
            (0, ['result', 'keepalive_probes', 1, 'playback', 'samples', 0, 'bytes'], 'ff', 'keepalive burst original confirmed inputs'),
            (0, ['result', 'keepalive_probes', 1, 'playback', 'state'], '00' * 24, 'keepalive burst canonical playback'),
            (0, ['result', 'expiry_queue', 'liveness_us'], 26, 'keepalive burst at expiry original liveness'),
            (0, ['result', 'queued_after_expiry'], 1, 'keepalive burst at expiry discarded ingress'),
            (0, ['result', 'bytes_after_expiry'], 80, 'keepalive burst at expiry discarded ingress'),
            (0, ['result', 'expiry_accepts'], ['extra'], 'no ACCEPT at deadline'),
            (0, ['result', 'startup_probe', 'held', 'queued'], 4, 'startup offer retained FIFO'),
            (0, ['result', 'startup_probe', 'held', 'carriers'], [], 'startup SDK carriers'),
            (0, ['result', 'startup_probe', 'idle', 'pending'], True, 'startup no ACCEPT without retry'),
            (0, ['result', 'startup_probe', 'idle_until_us'], 99, 'empty relay across a retry interval'),
            (0, ['result', 'startup_probe', 'retry_carrier'], '', 'startup retry carrier after loss'),
            (0, ['result', 'startup_probe', 'playback', 'samples', 0, 'status'], 0, 'startup first frame original confirmed inputs'),
            (1, ['result', 'startup_probe', 'release', 'received'], 0, 'startup offer service'),
            (2, ['host', 'offer_times', 1], 999_999, 'bounded host retries'),
            (3, ['host', 'startup_accept'], '', 'startup host wire'),
            (2, ['host', 'keepalive_sends', 1, 'confirmed_frame'], 0, 'keepalive burst lacks hosted confirmation'),
            (1, ['result', 'stale_wire', 'receive_code'], 0, 'retired bytes rejected'),
            (1, ['result', 'stale_wire', 'liveness_us'], 61, 'retired row refreshed'),
            (3, ['remote', 'player_uuid'], uuid(3), 'independently authorized lifetime'),
        ]:
            with self.subTest(path=path, changed=changed):
                altered = copy.deepcopy(valid)
                target = altered[room]
                for key in path[:-1]:
                    target = target[key]
                target[path[-1]] = changed
                with self.assertRaisesRegex(ValueError, message):
                    validate_boundaries(*altered)

    # Value: protects=the first failed room verdict; fails_when=an absent restart hides expiry failure;
    # why_new=the normal validator receives a single report; seam=lifecycle browser bundle.
    def test_phase_survives_partial_lifecycle_observer_bundle(self):
        passed = expired_observer_report()
        failed = {'runnerFailurePhase': 'restart-identity', 'runnerFailureMessage': 'observer deadline'}
        for rooms, phase in [
            ({'expired': failed}, 'expired/restart-identity'),
            ({'expired': passed, 'restarted': failed}, 'restarted/restart-identity'),
        ]:
            with self.subTest(phase=phase), self.assertRaisesRegex(BrowserFailure, 'observer deadline') as raised:
                validate_lifecycle(1, 'observer traceback', rooms, None, None)
            self.assertEqual(raised.exception.phase, phase)
            saved = {'expired': {'validation': 'observer_and_seats', 'report': passed}} if 'restarted' in rooms else {}
            self.assertEqual(raised.exception.observations, saved)

    # Value: protects=close failure before the fresh room starts; fails_when=the absent restart hides the originating close error;
    # why_new=single-room receipts have no subsequent room; seam=paired observer process output.
    def test_first_room_close_failure_stays_primary(self):
        passed = expired_observer_report()
        failed = {'runnerFailurePhase': 'lifecycle', 'runnerFailureMessage': 'first browser deadline'}
        unclosed = {**passed, 'seats': {**passed['seats'], 'socketsClosed': False}}
        for report, reason, phase, status in [
            (passed, 'first browser close failed', 'expired/cleanup', 0),
            (unclosed, 'missing independent seated socket teardown', 'expired', 0),
            (failed, 'first browser deadline', 'expired/lifecycle', 1),
        ]:
            stderr = 'FORTRESS_SPECTATOR_CLOSE_ERROR ' + json.dumps({'failure': 'first browser close failed', 'exit_before_close': status})
            outcome = (1, json.dumps({'expired': report}), stderr)
            with self.subTest(phase=phase), tempfile.TemporaryDirectory() as folder, mock.patch.object(owned_process, 'run_split', return_value=outcome):
                with self.assertRaisesRegex(BrowserFailure, reason) as raised:
                    _execute(None, 'http://localhost', {'FORTRESS_NODE_EXECUTABLE': 'node'}, Path(folder), None, 'lifecycle')
                self.assertEqual(raised.exception.phase, phase)
                self.assertEqual(raised.exception.cleanup, 'first browser close failed')
                saved = {'expired': {'validation': 'observer_and_seats', 'report': passed}} if report is passed else {}
                self.assertEqual(raised.exception.observations, saved)
