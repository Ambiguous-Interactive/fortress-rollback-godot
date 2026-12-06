"""Independent handshake harness rejects corrupt, partial and ambiguous evidence."""
from pathlib import Path
import unittest
from copy import deepcopy
from handshake_contract import compare, packet, version, wide, project, raw_negative_controls, strict_match
from handshake_launch import parse_godot, scenarios
from handshake_formal import project_timeout, require_control_prefixes, timeout_schedule, validate_begin
from source_wire import RECOVERY_REVISION, REVIEWED_REVISION


class HandshakeContractTests(unittest.TestCase):
    def test_godot_result_rejects_conflicting_fields(self):
        prefix = 'FORTRESS_HANDSHAKE_RESULT '
        self.assertEqual(parse_godot(prefix + '{"format":1,"records":[]}', ''), {'format': 1, 'records': []})
        with self.assertRaisesRegex(ValueError, 'duplicate trace field: token'):
            parse_godot(prefix + '{"format":1,"records":[{"token":"first","token":"second"}]}', '')

    def test_source_repeat_rejects_equal_numeric_alias(self):
        original = self.raw_fixture()
        for value in (True, 1.0):
            mutated = dict(original, format=value)
            self.assertEqual(mutated, original)
            with self.subTest(value=value), self.assertRaisesRegex(ValueError, 'upstream repeat.format: wrong type'):
                strict_match(mutated, original, 'upstream repeat')

    # Value: protects=strict cross-language evidence; fails_when=bool/float substitute integers; why_new=JSON equality aliases numbers; seam=none
    def test_wide_integer_types(self):
        for value in (True, 1.0, -1, 1 << 64):
            with self.assertRaises(ValueError):
                wide(value, 8)
        self.assertEqual(wide(0xfedcba9876543210, 8), '1032547698badcfe')

    def test_explicit_semantic_profile(self):
        self.assertEqual(version(2), 1)
        self.assertEqual(version(3), 2)
        for value in (True, 2.0, 0, 1, 4, 255):
            with self.assertRaises(ValueError):
                version(value)

    def test_packet_rejects_missing_unknown_numeric_alias(self):
        original = {'header': {'conn_id': 77, 'flags': 0, 'protocol_version': 2, 'sentinel': [245, 82]},
                    'body': {'SyncRequest': {'random_request': 42, 'min_compat_version': 2, 'features': 0, 'config_digest': 7,
                             'config': {'num_players': 2, 'input_bytes_per_player': 4, 'fps': 60, 'max_prediction': 8, 'desync_interval': 60}}}}
        self.assertEqual(packet(original)['token'], '2a000000000000000000000000000000')
        for mutate in (lambda p: p['body']['SyncRequest']['config'].update(fps=True),
                       lambda p: p['body']['SyncRequest'].update(features=0.0),
                       lambda p: p['header'].update(extra=1),
                       lambda p: p['header'].update(flags=1),
                       lambda p: p['header'].update(protocol_version=3),
                       lambda p: p['header'].update(sentinel=[245, 83]),
                       lambda p: p['body']['SyncRequest'].update(random_request=1 << 32),
                       lambda p: p['header'].update(conn_id=1 << 32),
                       lambda p: p['body']['SyncRequest'].pop('config_digest')):
            corrupted = deepcopy(original); mutate(corrupted)
            with self.assertRaises(ValueError):
                packet(corrupted)

    def test_partial_and_empty_output(self):
        expected = [{'code': 0, 'transitions': [], 'events': [], 'packets': []}]
        valid = {'format': 1, 'complete': True, 'records': deepcopy(expected)}
        self.assertTrue(compare(valid, expected))
        for corrupted in ({'format': True, 'complete': True, 'records': expected},
                          {'format': 1, 'complete': True, 'records': []},
                          {'format': 1, 'complete': False, 'records': expected}):
            with self.assertRaises(ValueError):
                compare(corrupted, expected)

    def test_nonzero_success_code(self):
        expected = [{'code': 0, 'transitions': [], 'events': [], 'packets': []}]
        actual = {'format': 1, 'complete': True, 'records': [{'code': 7, 'transitions': [], 'events': [], 'packets': []}]}
        with self.assertRaisesRegex(ValueError, 'operation 0'):
            compare(actual, expected)

    @staticmethod
    def raw_fixture():
        packet_value = {'header': {'conn_id': 77, 'flags': 0, 'protocol_version': 2, 'sentinel': [245, 82]},
                        'body': {'SyncRequest': {'random_request': 42, 'min_compat_version': 2, 'features': 0, 'config_digest': 7,
                                 'config': {'num_players': 2, 'input_bytes_per_player': 4, 'fps': 60, 'max_prediction': 8, 'desync_interval': 60}}}}
        activated = {'action': 'activated', 'token': None, 'disposition': None, 'state': 'initializing', 'remaining': 2,
                     'outstanding': 0, 'remote_connection': None, 'timeout_sent': False, 'mismatch': {}, 'elapsed_ms': -1}
        begin = dict(activated, action='begin', state='synchronizing')
        send = dict(begin, action='send_request', token='2a000000000000000000000000000000', disposition='fresh', outstanding=1)
        return {'format': 1, 'complete': True, 'upstream_revision': REVIEWED_REVISION, 'records': [
            {'operation': None, 'packets': [packet_value], 'transitions': [activated, begin, send], 'events': []},
            {'operation': 0, 'packets': [], 'transitions': [], 'events': []}]}

    def test_candidate_projection_requires_selected_identity_and_wire(self):
        pinned = self.raw_fixture()
        scenario = {'format': 1, 'operations': [{'kind': 'poll', 'now_us': 0}]}
        candidate = deepcopy(pinned)
        candidate['upstream_revision'] = RECOVERY_REVISION
        sync = candidate['records'][0]['packets'][0]
        sync['header']['protocol_version'] = 6
        sync['body']['SyncRequest']['min_compat_version'] = 6
        self.assertEqual(project(candidate, scenario, source_revision=RECOVERY_REVISION), project(pinned, scenario))
        with self.assertRaisesRegex(ValueError, 'identity'):
            project(candidate, scenario)
        for wire, advertised, error in ((2, 6, 'header version'), (6, 2, 'advertised version'), (6, 7, 'advertised version')):
            with self.subTest(wire=wire, advertised=advertised):
                sync['header']['protocol_version'] = wire
                sync['body']['SyncRequest']['min_compat_version'] = advertised
                with self.assertRaisesRegex(ValueError, error):
                    project(candidate, scenario, source_revision=RECOVERY_REVISION)

    # Value: protects=raw recorder evidence survives strict parsing; fails_when=False aliases null or activation disappears; why_new=review reproduced erased corruptions; seam=none
    def test_raw_transition_corruptions(self):
        raw = self.raw_fixture(); scenario = {'format': 1, 'operations': [{'kind': 'poll', 'now_us': 0}]}
        project(raw, scenario)
        self.assertEqual(len(raw_negative_controls(raw, scenario)), 7)
        for field, value in [('token', False), ('disposition', False), ('remote_connection', False), ('action', 'unknown'),
                             ('state', False), ('remaining', True), ('remaining', 2.0), ('mismatch', []), ('elapsed_ms', -1.0)]:
            corrupted = deepcopy(raw); corrupted['records'][0]['transitions'][1][field] = value
            with self.assertRaises(ValueError, msg=field):
                project(corrupted, scenario)
        corrupted = deepcopy(raw); corrupted['records'][1]['transitions'].append(deepcopy(raw['records'][0]['transitions'][0]))
        with self.assertRaisesRegex(ValueError, 'position'):
            project(corrupted, scenario)

    # Value: protects=model initial state is actual endpoint state; fails_when=projection drops invalid begin snapshot; why_new=review reproduced real TLC acceptance; seam=none
    def test_formal_begin_preserved(self):
        valid = {'action': 'begin_synchronization', 'token': '', 'disposition': '', 'state': 'synchronizing', 'remaining': 2,
                 'outstanding_request_count': 0, 'remote_connection': '', 'timeout_sent': False, 'mismatch': {}, 'elapsed_ms': -1}
        validate_begin(valid)
        for changes in ({'remaining': 0, 'state': 'running'}, {'remaining': True}, {'remaining': 2.0}, {'outstanding_request_count': 1}):
            with self.assertRaisesRegex(ValueError, 'formal begin'):
                validate_begin(dict(valid, **changes))


def timeout_actual():
    """The three-send schedule the pinned case must observe: begin, 200ms retry, report+retry."""
    begin = timeout_transition(remaining=2)
    begin.update(action='begin_synchronization', disposition='', outstanding_request_count=0)
    return {'format': 1, 'complete': True, 'records': [
        {'code': 0, 'transitions': [begin, timeout_transition('aa' * 16)], 'events': [],
         'packets': [timeout_packet('aa' * 16)]},
        {'code': 0, 'transitions': [timeout_transition('11' * 16)], 'events': [], 'packets': [timeout_packet('11' * 16)]},
        {'code': 0, 'transitions': [timeout_transition(action='report_timeout', timeout_sent=True, elapsed=1200),
                                    timeout_transition('cc' * 16, timeout_sent=True)],
         'events': [{'kind': 'sync_timeout', 'elapsed_ms': 1200}], 'packets': [timeout_packet('cc' * 16)]}]}


def timeout_fixture():
    """The begin, the 200ms poll that must retry, and the 1200ms reporting poll."""
    return {'format': 1, 'local': {}, 'operations': [
        {'kind': 'begin', 'now_us': 0, 'next_token': 'aa' * 16},
        {'kind': 'poll', 'now_us': 200001, 'next_token': '11' * 16},
        {'kind': 'poll', 'now_us': 1200001, 'next_token': 'cc' * 16}]}


def timeout_transition(token='', timeout_sent=False, elapsed=-1, action='send_request', remaining=2):
    return {'action': action, 'token': token, 'disposition': '' if action == 'report_timeout' else 'fresh',
            'state': 'synchronizing', 'remaining': remaining, 'outstanding_request_count': 1, 'remote_connection': '',
            'timeout_sent': timeout_sent, 'mismatch': {}, 'elapsed_ms': elapsed}


def timeout_packet(token, player_count=2, input_width=4):
    return {'kind': 'request', 'token': token, 'sender': '01' * 8, 'connection': '02' * 8, 'min_compat_version': 1,
            'features': 0, 'config_digest': '03' * 8, 'player_count': player_count, 'input_width': input_width,
            'fps': 60, 'max_prediction': 8, 'desync_interval': 60}


def timeout_actual():
    """The three-send schedule the pinned case must observe: begin, 200ms retry, report+retry."""
    begin = timeout_transition(remaining=2)
    begin.update(action='begin_synchronization', disposition='', outstanding_request_count=0)
    return {'format': 1, 'complete': True, 'records': [
        {'code': 0, 'transitions': [begin, timeout_transition('aa' * 16)], 'events': [],
         'packets': [timeout_packet('aa' * 16)]},
        {'code': 0, 'transitions': [timeout_transition('11' * 16)], 'events': [],
         'packets': [timeout_packet('11' * 16)]},
        {'code': 0, 'transitions': [timeout_transition(action='report_timeout', timeout_sent=True, elapsed=1200),
                                    timeout_transition('cc' * 16, timeout_sent=True)],
         'events': [{'kind': 'sync_timeout', 'elapsed_ms': 1200}], 'packets': [timeout_packet('cc' * 16)]}]}


def timeout_fixture():
    """The begin, the 200ms poll that must retry, and the 1200ms reporting poll."""
    return {'format': 1, 'local': {}, 'operations': [
        {'kind': 'begin', 'now_us': 0, 'next_token': 'aa' * 16},
        {'kind': 'poll', 'now_us': 200001, 'next_token': '11' * 16},
        {'kind': 'poll', 'now_us': 1200001, 'next_token': 'cc' * 16}]}


def pinned_timeout_scheduler():
    """The header, Init, TickTimeout, ReportSyncTimeout and SendSyncRequest rows of the pin."""
    return [{'schema': 1, 'trace': 'timeout', 'expect': 'accept', 'description': 'pin'},
            {'step': 0, 'action': 'Init', 'state': {'phase': {'p1': 'Syncing', 'p2': 'Syncing'},
                                                    'localConfig': {'p1': {'numPlayers': 2, 'inputWidth': 4},
                                                                    'p2': {'numPlayers': 2, 'inputWidth': 4}},
                                                    'learnedConfig': {'p1': None, 'p2': None},
                                                    'learnedFrom': {'p1': None, 'p2': None},
                                                    'syncRemaining': {'p1': 2, 'p2': 2}, 'acceptedTokens': {'p1': [], 'p2': []},
                                                    'nextToken': {'p1': 1, 'p2': 1}, 'timeoutTicks': {'p1': 0, 'p2': 0},
                                                    'timeoutEventCount': {'p1': 0, 'p2': 0},
                                                    'incompatibleEventCount': {'p1': 0, 'p2': 0},
                                                    'reasonField': {'p1': 'None', 'p2': 'None'},
                                                    'reasonOurs': {'p1': None, 'p2': None},
                                                    'reasonTheirs': {'p1': None, 'p2': None}, 'network': []}},
            {'step': 1, 'action': 'TickTimeout', 'peer': 'p1', 'updates': {'timeoutTicks': {'p1': 1, 'p2': 0}}},
            {'step': 2, 'action': 'ReportSyncTimeout', 'peer': 'p1', 'updates': {'timeoutEventCount': {'p1': 1, 'p2': 0}}},
            {'step': 3, 'action': 'SendSyncRequest', 'peer': 'p1',
             'updates': {'nextToken': {'p1': 2, 'p2': 1},
                         'network': [{'kind': 'SyncRequest', 'from': 'p1', 'to': 'p2', 'token': 1,
                                      'config': {'numPlayers': 2, 'inputWidth': 4}}]}}]


class TimeoutProjectionTests(unittest.TestCase):
    """Value: protects=the observed timeout/retry projection; fails_when=the report or retry
    drifts outside the pinned model's rows or reuses a request identity; why_new=#703 adds the
    first timeout trace to the formal gate; seam=none."""

    def test_control_prefixes_bind_to_their_own_verdict(self):
        # Value: protects=each rejected control's consumed prefix; fails_when=two controls share a
        # slice or a verdict is missing; why_new=the previous slicing assumed a fixed verdict order;
        # seam=none.
        log = ('\nPASS a: accepted\n'
               'x\n/\\ traceIndex = 1\ny\nPASS b: rejected as required\n'
               'x\n/\\ traceIndex = 1\n/\\ traceIndex = 2\ny\nPASS c: rejected as required\n')
        cases = [(Path('c.ndjson'), ['1', '2']), (Path('b.ndjson'), ['1'])]
        self.assertTrue(require_control_prefixes(log, cases))
        with self.assertRaisesRegex(ValueError, 'formal c control consumed prefix'):
            require_control_prefixes(log, [(Path('c.ndjson'), ['1'])])
        with self.assertRaisesRegex(ValueError, 'missing the d verdict'):
            require_control_prefixes(log, [(Path('d.ndjson'), ['1'])])

    def test_projection_builds_the_pinned_six_row_shape(self):
        rows, bindings, timing = project_timeout(timeout_actual(), timeout_fixture(), pinned_timeout_scheduler())
        self.assertEqual(len(rows), 7)
        self.assertEqual([row['step'] for row in rows[1:]], [0, 1, 2, 3, 4, 5])
        self.assertEqual([row.get('action') for row in rows[2:]], ['SendSyncRequest', 'SendSyncRequest',
                                                                   'TickTimeout', 'ReportSyncTimeout', 'SendSyncRequest'])
        self.assertEqual(rows[0]['trace'], 'godot-observed-timeout')
        self.assertEqual(bindings, {'aa' * 16: 1, '11' * 16: 2, 'cc' * 16: 3})
        self.assertEqual((timing['report_step'], timing['pre_deadline_sends']), (4, 2))
        self.assertEqual(rows[5]['updates'], {'timeoutEventCount': {'p1': 1, 'p2': 0}})
        self.assertEqual([message['token'] for message in rows[6]['updates']['network']], [1, 2, 3])

    def test_projection_rejects_the_failure_classes_it_advertises(self):
        # Each case carries the diagnostic that proves it failed for the advertised reason.
        cases = {
            'report without the event': ('three sends and one report event', lambda a, f: a['records'][-1].update(events=[])),
            'event elapsed disagrees with the transition': (
                'event.elapsed_ms', lambda a, f: a['records'][-1]['events'][0].update(elapsed_ms=1201)),
            'retry reuses an earlier identity': (
                'fresh request identities', lambda a, f: (
                    a['records'][-1]['transitions'][1].update(token='aa' * 16),
                    a['records'][-1]['packets'][0].update(token='aa' * 16))),
            'timeout does not stick': (
                'only the reporting poll retries', lambda a, f: a['records'][-1]['transitions'][1].update(timeout_sent=False)),
            'event outside the reporting poll': (
                'unexpected events at record', lambda a, f: a['records'][-2].update(
                    events=[{'kind': 'sync_timeout', 'elapsed_ms': 1200}])),
            'report before the deadline row': (
                'transitions at record', lambda a, f: a['records'][-1]['transitions'][0].update(action='send_request')),
            'reporting poll at the deadline': (
                'final poll must report and retry', lambda a, f: f['operations'][-1].update(now_us=1000000)),
            'elapsed disagrees with the observed times': (
                'elapsed disagrees with the observed times', lambda a, f: (
                    a['records'][-1]['transitions'][0].update(elapsed_ms=0),
                    a['records'][-1]['events'][0].update(elapsed_ms=0))),
            'retry packet config drifts': (
                'send config.numPlayers', lambda a, f: a['records'][-1]['packets'][0].update(player_count=3)),
            'unsolicited extra packet': (
                'unmodeled packets at record', lambda a, f: a['records'][1]['packets'].append(timeout_packet('99' * 16))),
            'send without its packet': (
                'packet identity', lambda a, f: a['records'][1]['packets'].clear()),
            'pre-deadline packet config drifts': (
                'send config.inputWidth', lambda a, f: a['records'][1]['packets'][0].update(input_width=8)),
            'earlier poll after the deadline': (
                'final poll must report and retry', lambda a, f: f['operations'][1].update(now_us=1000001)),
            'begin not at the harness start': (
                'zero-time begin', lambda a, f: f['operations'][0].update(now_us=1)),
            'remnant mismatch config': (
                'config', lambda a, f: a['records'][0]['packets'][0].update(player_count=3)),
            'submitted operations disagree': (
                'do not match the submitted operations', lambda a, f: f['operations'].pop()),
            'advertised retry silently missing': (
                'transitions at record', lambda a, f: (
                    a['records'][1].update(transitions=[], packets=[]),
                    f['operations'][1].update(next_token=''))),
            'retry that the times do not require': (
                'transitions at record', lambda a, f: (
                    f['operations'][1].update(now_us=100000),
                    a['records'][1]['packets'][0].update())),
            'report before the timeout crossing': (
                'final poll must report and retry', lambda a, f: f['operations'][-1].update(now_us=900000)),
        }
        for label, (marker, mutate) in cases.items():
            actual, fixture = timeout_actual(), timeout_fixture()
            mutate(actual, fixture)
            with self.subTest(label=label), self.assertRaisesRegex(ValueError, marker):
                project_timeout(actual, fixture, pinned_timeout_scheduler())

    def test_schedule_is_derived_from_the_observed_poll_times(self):
        # Value: protects=the harness clock the model projection assumes; fails_when=the harness
        # constants or the derived schedule drift; why_new=#703 projects wall-clock-dependent
        # transitions into a clock-free model; seam=none.
        self.assertEqual(timeout_schedule(timeout_fixture()['operations']),
                         [['begin_synchronization', 'send_request'], ['send_request'],
                          ['report_timeout', 'send_request']])
        # At or below the 200ms interval Godot does not retry; at or below the deadline it does not report.
        quiet = [{'kind': 'begin', 'now_us': 0}, {'kind': 'poll', 'now_us': 200000}, {'kind': 'poll', 'now_us': 400000}]
        self.assertEqual(timeout_schedule(quiet), [['begin_synchronization', 'send_request'], [], ['send_request']])
        deadline = [{'kind': 'begin', 'now_us': 0}, {'kind': 'poll', 'now_us': 1000000}]
        self.assertEqual(timeout_schedule(deadline), [['begin_synchronization', 'send_request'], ['send_request']])
        for operations, message in (
                ([{'kind': 'poll', 'now_us': 0}], 'zero-time begin'),
                ([{'kind': 'begin', 'now_us': 1}, {'kind': 'poll', 'now_us': 1200001}], 'zero-time begin'),
                ([{'kind': 'begin', 'now_us': 0}, {'kind': 'receive', 'now_us': 1}], 'only permits polls')):
            with self.assertRaisesRegex(ValueError, message):
                timeout_schedule(operations)

    def test_projection_refuses_a_drifted_harness_clock(self):
        from handshake_formal import HARNESS, require_harness_constants
        original = HARNESS.read_text(encoding='utf-8')
        self.addCleanup(HARNESS.write_text, original, 'utf-8')
        require_harness_constants()
        clock = 'options.timeout_us = 1000000'
        for label, mutated in {
                'prefix': 'options.timeout_us = 10000000',
                'comment': '# ' + clock,
                'duplicate': original.replace(clock, clock + '\n\t' + clock),
                'drifted': 'options.timeout_us = 999999'}.items():
            HARNESS.write_text(original.replace(clock, mutated, 1), encoding='utf-8')
            with self.subTest(label), self.assertRaisesRegex(ValueError, 'pinned model clock|twice'):
                require_harness_constants()
            HARNESS.write_text(original, encoding='utf-8')


if __name__ == '__main__':
    unittest.main()
