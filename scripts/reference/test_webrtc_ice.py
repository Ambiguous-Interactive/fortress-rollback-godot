import unittest

from browser.webrtc_ice import canonical_history, qualification, validate_enqueue_ownership, validate_outage, validate_timeline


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
        early_close = {**self.failed, 'kind': 'channel', 'us': 9000, 'channels': closed}
        self.assertEqual(self.observe([early_close, self.failed])['outcome'], 'ice_failed_without_transport_boundary')
        pre_release_close = {**early_close, 'us': 150}
        self.assertEqual(self.observe([pre_release_close, self.failed])['readiness_lost_us_after_action'], 50)
        self.marks['release']['channels'] = closed
        self.assertEqual(self.observe([self.failed])['outcome'], 'ice_failed_without_transport_boundary')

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

    def test_connection_failure_does_not_qualify_as_ice_failure(self):
        disconnected = {**self.failed, 'ice': 'disconnected', 'transportIce': 'disconnected', 'us': 250, 'connection': 'connected'}
        failure = {**disconnected, 'kind': 'connection', 'connection': 'failed', 'us': 300}
        channels = [{'id': 3, 'state': 'closed'}]
        close = {**failure, 'kind': 'channel', 'ice': 'closed', 'connection': 'closed', 'channels': channels, 'us': 400}
        self.marks.update(IceRefusal={'us': 450, 'sockets': [1], 'channels': channels})
        self.marks['IceTerminal'].update(ice='closed', channels=channels)
        result = self.observe([disconnected, failure, close])
        self.assertEqual(result['outcome'], 'connection_failed_before_ice_failed')
        self.assertEqual(result['connection_failed_us_after_action'], 200)
        self.assertEqual(result['readiness_lost_us_after_action'], 300)
        self.assertEqual(self.observe([disconnected, close])['outcome'], 'session_expired_before_ice_failed')
        self.assertEqual(self.observe([disconnected, {**failure, 'sockets': [3]}, close])['outcome'], 'session_expired_before_ice_failed')
        transport_failure = {**disconnected, 'kind': 'transport', 'transportIce': 'failed', 'us': 275}
        self.assertEqual(self.observe([disconnected, transport_failure, failure, close])['outcome'], 'ice_failed')
        self.assertEqual(self.observe([disconnected, {**transport_failure, 'connection_index': 0}, failure, close])['outcome'],
                         'connection_failed_before_ice_failed')
        self.marks['channelClose'] = {'us': 201}
        channel_close = {**close, 'id': 3, 'state': 'closed', 'ice': 'connected', 'us': 245}
        with self.assertRaisesRegex(ValueError, 'negative control'):
            self.observe([channel_close, transport_failure], 'channel')

    def test_enqueue_refusal_requires_ordered_exact_caller_ownership(self):
        batch = ['first']
        expanded_batch = ['first', 'second']
        next_batch = ['third']
        self.marks.update(IceRefusal={'us': 300, 'row': {'operation': 'enqueue', 'code': 9, 'transport_us': 40}})
        self.marks['IceTerminal']['row'] = {'transport_us': 50}
        empty = dict(enqueue_observations=0, retained=[], retained_bytes=0)
        with self.assertRaisesRegex(ValueError, 'lacks its offered caller batch'):
            validate_enqueue_ownership(empty, self.marks, len)
        for index, (offered, code) in enumerate(((batch, 9), (expanded_batch, 9), (expanded_batch, 0), (next_batch, 9))):
            self.marks[f'IceEnqueue{index}'] = {'us': 299 + index * 100, 'sockets': [1],
                                              'row': {'packets': offered, 'code': code, 'transport_us': 40 + index}}
        report = dict(enqueue_observations=4, retained=next_batch, retained_bytes=1)
        validate_enqueue_ownership(report, self.marks, len)
        self.marks['IceEnqueue2']['row']['packets'] = batch
        with self.assertRaisesRegex(ValueError, 'refused caller batch lost or mutated'):
            validate_enqueue_ownership(report, self.marks, len)
        self.marks['IceEnqueue2']['row']['packets'] = expanded_batch
        with self.assertRaisesRegex(ValueError, 'unaccepted caller batch was lost'):
            validate_enqueue_ownership(dict(report, retained=batch), self.marks, len)
        with self.assertRaisesRegex(ValueError, 'unaccepted caller batch was lost'):
            validate_enqueue_ownership(dict(report, retained=next_batch + batch, retained_bytes=2), self.marks, len)
        del self.marks['IceEnqueue3']
        with self.assertRaisesRegex(ValueError, 'incomplete enqueue observation sequence'):
            validate_enqueue_ownership(report, self.marks, len)

    def test_poll_refusal_precedes_expiry_on_the_endpoint_clock(self):
        prefix = canonical_history(7)
        terminal = {'reason': 23, 'current': 8, 'cause': {'kind': 'disconnected', 'reason': 'timeout'},
                    'confirmed': 7, 'pending': 7, 'state': 'predicted', 'prefix': prefix,
                    'last_recv_us': 10, 'previous_poll_us': 2_000_010, 'transport_us': 2_000_011}
        refusal = {'operation': 'poll', 'code': 9, 'transport_us': 2_000_010}
        self.marks['IceTerminal'].update(sockets=[1], row=terminal)
        self.marks.update(IcePending={'row': {'state': 'predicted'}}, IceRefusal={'us': 450, 'sockets': [1], 'row': refusal})
        queues = dict.fromkeys(('pending_packets', 'pending_bytes', 'received_packets', 'received_bytes'), 0)
        row = dict(terminal=terminal, before=prefix, queue_peaks=queues, first_refusal=refusal,
                   enqueue_observations=0, retained=[], retained_bytes=0)
        validate_outage(row, self.marks, 0, ['one', 'two'])
        refusal['transport_us'] = terminal['transport_us'] + 1
        with self.assertRaisesRegex(ValueError, 'invalid adapter refusal'):
            validate_outage(row, self.marks, 0, ['one', 'two'])

    def test_qualification_preserves_different_unqualified_outcomes(self):
        expiry = {'outcome': 'session_expired_before_ice_failed'}
        missed = {'outcome': 'ice_failed_without_transport_boundary'}
        self.assertEqual(qualification([missed, missed]), missed['outcome'])
        self.assertEqual(qualification([expiry, missed]), 'mixed_ice_outcomes')
        self.assertEqual(qualification([{'outcome': 'ice_failed'}]), 'ice_failed_during_rollback')


if __name__ == '__main__':
    unittest.main()
