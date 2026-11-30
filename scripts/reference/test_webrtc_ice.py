import unittest

from browser.webrtc_ice import validate_enqueue_ownership, validate_timeline


class IceTimelineTest(unittest.TestCase):
    def setUp(self):
        self.route = {'index': 1}
        self.marks = {'action': {'us': 100}, 'release': {'us': 200},
                      'IceTerminal': {'us': 2100000, 'ice': 'connected', 'channels': [{'id': 3, 'state': 'open'}]}}
        self.failed = {'connection_index': 1, 'kind': 'ice', 'trusted': True, 'ice': 'failed', 'us': 10000, 'sockets': [1]}

    def observe(self, events, mode='cut'):
        return validate_timeline(mode, self.route, self.marks, events, 0)

    def test_only_selected_failure_before_expiry_qualifies(self):
        for event in (None, {**self.failed, 'connection_index': 0}, {**self.failed, 'us': 2100001}):
            with self.subTest(event=event):
                result = self.observe([event] if event else [])
                self.assertEqual(result['outcome'], 'session_expired_before_ice_failed')
        result = self.observe([self.failed])
        self.assertEqual(result['outcome'], 'ice_failed_without_transport_boundary')
        closed = [{'id': 3, 'state': 'closed'}]
        self.marks.update(IceRefusal={'us': 11000, 'sockets': [1], 'channels': closed})
        self.assertEqual(self.observe([self.failed])['outcome'], 'ice_failed_without_transport_boundary')
        self.marks['IceTerminal'].update(ice='failed', channels=closed)
        result = self.observe([self.failed])
        self.assertEqual(result['outcome'], 'ice_failed')
        self.assertEqual(result['readiness_lost_us_after_action'], 10900)
        self.assertEqual(result['ice_events_us_after_action'], [{'state': 'failed', 'us': 9900}])

    def test_synthetic_and_pre_cut_failures_are_rejected(self):
        for changes, message in (({'trusted': False}, 'synthetic events'), ({'us': 199}, 'did not follow'), ({'sockets': [3]}, 'did not follow')):
            with self.subTest(changes=changes), self.assertRaisesRegex(ValueError, message):
                self.observe([{**self.failed, **changes}])

    def test_channel_loss_preserves_ice_until_engine_removes_connection(self):
        self.marks.update(channelClose={'us': 201}, IceRefusal={'us': 500})
        closed = {'connection_index': 1, 'kind': 'channel', 'trusted': True, 'id': 3, 'us': 250, 'ice': 'connected', 'state': 'closed'}
        collateral = {**closed, 'id': 1, 'us': 300, 'ice': 'closed'}
        self.assertIsNone(self.observe([closed, collateral], 'channel'))
        with self.assertRaisesRegex(ValueError, 'cannot qualify'):
            self.observe([closed, collateral])
        with self.assertRaisesRegex(ValueError, 'negative control'):
            self.observe([closed, collateral, self.failed], 'channel')

    def test_enqueue_refusal_requires_ordered_exact_caller_ownership(self):
        batch = [{'to': 'peer-b', 'bytes': 'first'}]
        next_batch = [{'to': 'peer-b', 'bytes': 'second'}]
        self.marks.update(IceRefusal={'us': 300, 'row': {'operation': 'enqueue', 'code': 9, 'transport_us': 40}})
        empty = dict(refused_batch=[], accepted_retry=[], retained=[], pending_refused=[])
        with self.assertRaisesRegex(ValueError, 'lacks its offered caller batch'):
            validate_enqueue_ownership(empty, self.marks)
        self.marks.update(IceEnqueueRefusal={'us': 299, 'row': {'packets': batch, 'code': 9, 'transport_us': 40}})
        validate_enqueue_ownership(dict(empty, refused_batch=batch, retained=batch, pending_refused=batch), self.marks)
        self.marks.update(IceEnqueueAccepted={'us': 400, 'row': {'packets': batch, 'code': 0}})
        report = dict(empty, refused_batch=batch, accepted_retry=batch, retained=next_batch, pending_refused=next_batch)
        validate_enqueue_ownership(report, self.marks)
        with self.assertRaisesRegex(ValueError, 'lost or mutated'):
            validate_enqueue_ownership(dict(report, retained=batch), self.marks)


if __name__ == '__main__':
    unittest.main()
