"""Exercise relay queue transitions independently of browser scheduling."""
import unittest
from unittest.mock import patch

from browser.webrtc_physical import _ownership, _sender_deliveries


def sample(**changes):
    return {'caller_before': [1, 76], 'offered': [1, 76], 'caller': [0, 0], 'inbox_before': [2, 260], 'relay_in': [1, 130],
            'coordinator': [0, 0], 'relay_out': [0, 0], 'enqueue_code': 0, 'relay_received': 1,
            'socket_budget': 65534, 'buffered': 0, 'relay_sent': 0, 'wire_overhead': 0, 'send_size': 0,
            'head': '', 'code': 0, 'relay_code': 0, 'period': 'downstream', 'released': False,
            'receive_blocked': False, 'send_blocked_at': None, **changes}


def ownership(*samples, sender_trial=False):
    turns = [{'first': index, 'last': index, 'sample': turn} for index, turn in enumerate(samples, 1)]
    return _ownership({'observed': turns, 'polls': len(turns)}, relay_seat=True, sender_trial=sender_trial)


HEAD = 'ab' * 133
OTHER = 'cd' * 134


def refused(head=HEAD, **changes):
    size = len(bytes.fromhex(head))
    return sample(**{'period': 'sender', 'code': 9, 'relay_code': 9, 'head': head, 'relay_out': [1, size],
                     'send_size': size, 'buffered': 65534, 'send_blocked_at': 65534, **changes})


class PhysicalRelayOwnership(unittest.TestCase):
    def test_inbox_requires_whole_envelope_removals(self):
        with self.assertRaisesRegex(ValueError, 'inbox ownership disagrees'):
            ownership(sample(), sample(relay_received=0, relay_in=[2, 240]))
        self.assertEqual(ownership(sample(), sample(relay_received=0)), ([], []))

    def test_capacity_can_refuse_after_accepted_sends(self):
        first = refused(relay_sent=1, buffered=0)
        retry = sample(period='sender', released=True, relay_sent=1)
        self.assertEqual(ownership(sample(released=True), first, retry, sender_trial=True), ([(1, HEAD, 0)], [(False, 0), (True, 0)]))

    def test_receive_pressure_can_coexist_with_accepted_sends(self):
        receive_pressure = sample(code=9, relay_code=9, relay_sent=1, receive_blocked=True)
        self.assertEqual(ownership(receive_pressure), ([], []))
        with self.assertRaisesRegex(ValueError, 'backpressure cause'):
            ownership({**receive_pressure, 'receive_blocked': False})

    def test_capacity_measurement_has_to_explain_refusal(self):
        with self.assertRaisesRegex(ValueError, 'refusal lacks measured sender pressure'):
            ownership(sample(released=True), refused(send_blocked_at=0), sender_trial=True)

    def test_refused_head_is_kept_every_turn_until_retry(self):
        retained = refused(code=0, relay_code=0, send_blocked_at=None)
        retry = sample(period='sender', released=True, relay_sent=1)
        for missing in (sample(period='sender'), refused(OTHER, code=0, relay_code=0, send_blocked_at=None)):
            with self.subTest(missing=missing['head']), self.assertRaisesRegex(ValueError, 'head changed without sending'):
                ownership(sample(released=True), refused(), missing, retry, sender_trial=True)
        self.assertEqual(ownership(sample(released=True), refused(), retained, retry, sender_trial=True), ([(0, HEAD, 0)], [(True, 0)]))

    def test_retry_and_next_refusal_can_share_one_poll(self):
        following = refused(OTHER, released=True, relay_sent=1)
        final = sample(period='sender', released=True, relay_sent=1)
        self.assertEqual(ownership(sample(released=True), refused(), following, final, sender_trial=True), ([(0, HEAD, 0), (1, OTHER, 0)], [(True, 0), (True, 0)]))


    def test_invalid_capacity_read_cannot_hide_behind_receive_pressure(self):
        for reading in (-1, -47, True):
            with self.subTest(reading=reading), self.assertRaisesRegex(ValueError, 'refusal lacks measured sender pressure'):
                ownership(sample(released=True), refused(send_blocked_at=reading, receive_blocked=True), sender_trial=True)

    def test_stage_and_release_are_monotonic(self):
        with self.assertRaisesRegex(ValueError, 'stage or release regressed'):
            ownership(sample(), refused(), sender_trial=True)
        for invalid in (sample(released=True), sample(period='sender')):
            with self.subTest(invalid=invalid), self.assertRaisesRegex(ValueError, 'stage or release regressed'):
                ownership(sample(released=True), refused(), sample(period='sender', released=True, relay_sent=1), invalid, sender_trial=True)

    def test_every_head_width_matches_owned_bytes(self):
        for edits in ({'send_size': 134}, {'relay_out': [1, 134]}, {'wire_overhead': False}):
            with self.subTest(edits=edits), self.assertRaisesRegex(ValueError, 'head byte count'):
                ownership(sample(released=True), refused(), refused(code=0, relay_code=0, send_blocked_at=None, **edits), sender_trial=True)
        with self.assertRaisesRegex(ValueError, 'head byte count'):
            ownership(sample(send_size=1))

    def test_proof_counters_require_integers(self):
        for edits, cause in (({'relay_received': True}, 'inbox ownership'), ({'socket_budget': 65534.0}, 'sender queue')):
            with self.subTest(edits=edits), self.assertRaisesRegex(ValueError, cause):
                ownership(sample(**edits))

    def test_recipient_deliveries_consume_earlier_identical_attempts(self):
        uuids = ['11' * 16, '22' * 16]
        session = b'\x33' * 16
        envelope = ('4653523101' + session.hex() + uuids[1] + uuids[0] + '01000000' + 'aa')
        attempts = [{'released': release, 'wire': envelope} for release in (False, True)]
        sends = [(False, 0), (True, 0)]
        with patch('browser.webrtc_physical.decode_relay_carrier', side_effect=[(uuids[1], envelope, 1, 4), (uuids[1], envelope, 1, 5)]):
            _sender_deliveries(attempts, sends, ['00', '01'], uuids, session)
        with self.assertRaisesRegex(ValueError, 'lack ordered recipient deliveries'):
            _sender_deliveries(attempts, sends, ['00'], uuids, session)
        with patch('browser.webrtc_physical.decode_relay_carrier', return_value=(uuids[1], envelope, 1, 4)):
            with self.assertRaisesRegex(ValueError, 'lack ordered recipient deliveries'):
                _sender_deliveries(attempts, sends, ['00', '00'], uuids, session)
        with patch('browser.webrtc_physical.decode_relay_carrier', return_value=(uuids[0], envelope, 1, 4)):
            with self.assertRaisesRegex(ValueError, 'lack ordered recipient deliveries'):
                _sender_deliveries(attempts, sends, ['00', '01'], uuids, session)
        with self.assertRaisesRegex(ValueError, 'retry bytes were missing or sent before release'):
            _sender_deliveries(attempts, [(True, 0), (True, 0)], ['00', '01'], uuids, session)
