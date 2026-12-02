"""Exercise relay queue transitions independently of browser scheduling."""
import unittest

from browser.webrtc_physical import _ownership


def sample(**changes):
    return {'caller_before': [1, 76], 'caller': [0, 0], 'inbox_before': [2, 260], 'relay_in': [1, 130],
            'coordinator': [0, 0], 'relay_out': [0, 0], 'enqueue_code': 0, 'relay_received': 1,
            'socket_budget': 65534, 'buffered': 0, 'relay_sent': 0, 'wire_overhead': 0, 'send_size': 0,
            'head': '', 'code': 0, 'relay_code': 0, 'period': 'downstream', 'released': False,
            'receive_blocked': False, 'send_blocked_at': -1, **changes}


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
        self.assertEqual(ownership(sample(), sample(relay_received=0)), ([], 0))

    def test_capacity_can_refuse_after_accepted_sends(self):
        first = refused(relay_sent=1, buffered=0)
        retry = sample(period='sender', released=True, relay_sent=1)
        self.assertEqual(ownership(sample(), first, retry, sender_trial=True), ([(1, HEAD, 0)], 2))

    def test_receive_pressure_can_coexist_with_accepted_sends(self):
        receive_pressure = sample(code=9, relay_code=9, relay_sent=1, receive_blocked=True)
        self.assertEqual(ownership(receive_pressure), ([], 0))
        with self.assertRaisesRegex(ValueError, 'backpressure cause'):
            ownership({**receive_pressure, 'receive_blocked': False})

    def test_capacity_measurement_has_to_explain_refusal(self):
        with self.assertRaisesRegex(ValueError, 'refusal lacks measured sender pressure'):
            ownership(sample(), refused(send_blocked_at=0), sender_trial=True)

    def test_refused_head_is_kept_every_turn_until_retry(self):
        retained = refused(code=0, relay_code=0, send_blocked_at=-1)
        retry = sample(period='sender', released=True, relay_sent=1)
        for missing in (sample(period='sender'), refused(OTHER, code=0, relay_code=0, send_blocked_at=-1)):
            with self.subTest(missing=missing['head']), self.assertRaisesRegex(ValueError, 'head changed without sending'):
                ownership(sample(), refused(), missing, retry, sender_trial=True)
        self.assertEqual(ownership(sample(), refused(), retained, retry, sender_trial=True), ([(0, HEAD, 0)], 1))

    def test_retry_and_next_refusal_can_share_one_poll(self):
        following = refused(OTHER, released=True, relay_sent=1)
        final = sample(period='sender', released=True, relay_sent=1)
        self.assertEqual(ownership(sample(), refused(), following, final, sender_trial=True), ([(0, HEAD, 0), (1, OTHER, 0)], 2))
