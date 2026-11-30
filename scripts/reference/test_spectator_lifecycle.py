"""Regression controls for the exported spectator lifecycle receipt."""
import copy
import json
from pathlib import Path
import tempfile
from struct import pack
from types import SimpleNamespace
import unittest
from unittest import mock

from spectator_browser import _execute, BrowserFailure, owned_process, validate_lifecycle
from spectator_lifecycle import validate_boundaries


def uuid(value):
    return f'00000000-0000-0000-0000-{value:012d}'


def observations():
    digest = '12' * 32
    old = {'room': uuid(1), 'host': uuid(2), 'viewer': uuid(3), 'identity': 'ab' * 32, 'key': 'ac' * 32}
    fresh = {'room': uuid(5), 'host': uuid(6), 'viewer': uuid(7), 'identity': 'ad' * 32, 'key': 'ae' * 32}
    first, second = (SimpleNamespace(admission=admission, received=1, done=done)
                     for admission, done in [(old, None), (fresh, {'complete': True})])
    expired = {
        'donePostCount': 0, 'viewerSocketClosed': True, 'result': {
            'passed': True, 'room': old['room'], 'viewer': old['viewer'], 'selected_host': old['host'], 'viewer_seated': False,
            'frames': 42, 'compared': 42, 'tail_pending': 5, 'stalled': 3, 'simulations': 42, 'state': pack('<qqq', 42, 3989, 3997).hex(),
            'before_timeout_us': 1, 'expiry_code': 12, 'expiry_peer_code': 23, 'accepted_at_expiry': 0, 'deadline_us': 10_000_025,
            'tail_gap': {'end_frame': 48, 'missing_frame': 44, 'input_closed': False, 'liveness_time_us': 25},
            'foreign': {'sender': uuid(4), 'sha256': digest, 'receive_code': 5, 'queued': 0, 'liveness_us': 25},
            'late': {'sender': old['host'], 'sha256': digest, 'receive_code': 0, 'queued': 1, 'liveness_us': 25},
        }
    }
    restarted = {
        'viewerSocketClosed': True, 'result': {
            'room': fresh['room'], 'viewer': fresh['viewer'], 'state': pack('<qqq', 48, 5400, 5208).hex(), 'stale_wire': {
                'sender': fresh['host'], 'sha256': digest, 'receive_code': 4, 'queued': 0, 'before_playback': True,
                'frame': 0, 'state': '00' * 24, 'liveness_before_us': 60, 'liveness_us': 60,
            }
        }
    }
    seats = {'host': {'tail_frame': 44, 'tail_sha256': digest, 'host_rollbacks': 47}, 'remote': {'player_uuid': uuid(4)}}
    fresh_seats = {'host': {}, 'remote': {'player_uuid': uuid(8)}}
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
