"""Independent handshake harness rejects corrupt, partial and ambiguous evidence."""
import json
from pathlib import Path
import unittest
from copy import deepcopy
from handshake_contract import compare, packet, version, wide, project, raw_negative_controls, strict_match
from handshake_launch import parse_godot, scenarios
from handshake_formal import bind_verdicts, project_timeout, timeout_schedule, validate_begin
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
        cases = {
            'report without the event': lambda a, f: a['records'][-1].update(events=[]),
            'event elapsed disagrees with the transition': lambda a, f: a['records'][-1]['events'][0].update(elapsed_ms=1201),
            'retry reuses an earlier identity': lambda a, f: a['records'][-1]['transitions'][1].update(token='aa' * 16),
            'timeout does not stick': lambda a, f: a['records'][-1]['transitions'][1].update(timeout_sent=False),
            'event outside the reporting poll': lambda a, f: a['records'][-2].update(
                events=[{'kind': 'sync_timeout', 'elapsed_ms': 1200}]),
            'report before the deadline row': lambda a, f: a['records'][-1]['transitions'][0].update(action='send_request'),
            'reporting poll at the deadline': lambda a, f: f['operations'][-1].update(now_us=1000000),
            'elapsed disagrees with the observed times': lambda a, f: (
                a['records'][-1]['transitions'][0].update(elapsed_ms=0), a['records'][-1]['events'][0].update(elapsed_ms=0)),
            'retry packet config drifts': lambda a, f: a['records'][-1]['packets'][0].update(player_count=3),
            'unsolicited extra packet': lambda a, f: a['records'][1]['packets'].append(timeout_packet('99' * 16)),
            'pre-deadline packet config drifts': lambda a, f: a['records'][1]['packets'][0].update(input_width=8),
            'earlier poll after the deadline': lambda a, f: f['operations'][1].update(now_us=1000001),
            'begin not at the harness start': lambda a, f: f['operations'][0].update(now_us=1),
            'remnant mismatch config': lambda a, f: a['records'][0]['packets'][0].update(player_count=3),
            'submitted operations disagree': lambda a, f: f['operations'].pop(),
            'advertised retry silently missing': lambda a, f: (
                a['records'][1].update(transitions=[], packets=[]),
                f['operations'][1].update(next_token='')),
            'retry that the times do not require': lambda a, f: (
                f['operations'][1].update(now_us=100000),
                a['records'][1]['packets'][0].update()),
            'report before the timeout crossing': lambda a, f: f['operations'][-1].update(now_us=900000),
        }
        for label, mutate in cases.items():
            actual, fixture = timeout_actual(), timeout_fixture()
            mutate(actual, fixture)
            with self.subTest(label=label), self.assertRaisesRegex(ValueError, 'formal timeout|pinned timeout'):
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


CASES = {
    'godot-observed-matching': ('accepted', None),
    'godot-observed-mismatch': ('accepted', None),
    'godot-observed-timeout': ('accepted', None),
    'godot-observed-duplicate-decrement': ('rejected as required', 9),
    'godot-observed-missing-incompatibility': ('rejected as required', 3),
    'godot-observed-missing-timeout-event': ('rejected as required', 4),
}


def transcript(order, prefixes=None, dispositions=None):
    """Render the pinned checker's --verbose output for cases in the given order.

    A case's TLC output prints above its own ``PASS`` line, so the counterexample
    for ``name`` is exactly the text since the previous verdict line.
    """
    prefixes = prefixes or {}
    dispositions = dispositions or {}
    lines = []
    for name in order:
        if prefixes.get(name):
            lines.append('Error: The behavior up to this point is:')
            lines.extend(f'/\\ traceIndex = {index}' for index in prefixes[name])
        disposition = dispositions.get(name) or CASES.get(name, ('accepted', None))[0]
        lines.append(f'PASS {name}: {disposition} (4 trace rows, 0.412s)')
    return '\n'.join(lines) + '\n'


def control_prefixes():
    """Every control's expected counterexample, keyed by verdict name."""
    return {name: [str(index) for index in range(1, consumed + 1)]
            for name, (_, consumed) in CASES.items() if consumed is not None}


class VerdictBindingTests(unittest.TestCase):
    """Value: protects=each TLC verdict binds to its own case and consumed prefix;
    fails_when=a reordered checker or a changed row count lends one control's
    counterexample to a neighbour; why_new=#706 records the positional slicing as
    structurally fragile; seam=none."""

    def test_verdicts_are_bound_by_name_not_argument_order(self):
        order = list(CASES)
        # Accepted traces run first in the real checker; rotating them behind
        # the controls is a reorder the old slicing cannot survive.
        for permutation in (order, list(reversed(order)), order[3:] + order[:3]):
            with self.subTest(order=permutation):
                bound = bind_verdicts(transcript(permutation, control_prefixes()), CASES)
                self.assertEqual(bound['godot-observed-duplicate-decrement'], list(range(1, 10)))
                self.assertEqual(bound['godot-observed-missing-incompatibility'], [1, 2, 3])
                self.assertEqual(bound['godot-observed-missing-timeout-event'], [1, 2, 3, 4])
                for name in ('godot-observed-matching', 'godot-observed-mismatch', 'godot-observed-timeout'):
                    self.assertIsNone(bound[name])

    def test_prefix_follows_the_mutated_row(self):
        # An intermediate projection allowed two sends, so the same control then
        # stopped one row earlier. A literal '1..4' misreports that as a defect.
        cases = dict(CASES, **{'godot-observed-missing-timeout-event': ('rejected as required', 3)})
        prefixes = control_prefixes()
        prefixes['godot-observed-missing-timeout-event'] = ['1', '2', '3']
        transcript_text = transcript(list(cases), prefixes)
        self.assertEqual(bind_verdicts(transcript_text, cases)['godot-observed-missing-timeout-event'], [1, 2, 3])

    def test_each_control_fails_closed_when_its_block_is_wrong(self):
        order = list(CASES)
        for name in (name for name, (_, step) in CASES.items() if step is not None):
            prefixes = control_prefixes()
            prefixes[name] = [str(i) for i in range(1, CASES[name][1])]
            with self.subTest(truncated=name), self.assertRaisesRegex(ValueError, 'consumed prefix'):
                bind_verdicts(transcript(order, prefixes), CASES)
        with self.assertRaisesRegex(ValueError, 'accepted trace .* printed a counterexample'):
            prefixes = control_prefixes()
            prefixes['godot-observed-matching'] = ['1']
            bind_verdicts(transcript(order, prefixes), CASES)
        with self.assertRaisesRegex(ValueError, 'disposition'):
            bind_verdicts(transcript(order, control_prefixes(),
                                     {'godot-observed-missing-incompatibility': 'accepted'}), CASES)
        # An accepted trace reported as rejected must fail too: the gate's primary
        # claim is that the positive traces passed TLC.
        for name in ('godot-observed-matching', 'godot-observed-mismatch', 'godot-observed-timeout'):
            with self.subTest(inverted=name), self.assertRaisesRegex(ValueError, 'disposition'):
                bind_verdicts(transcript(order, control_prefixes(), {name: 'rejected as required'}), CASES)

    def test_control_steps_come_from_the_projection_not_a_literal(self):
        # Value: protects=the mutation row tracks the projected trace;
        # fails_when=a projection change leaves a stale literal behind;
        # why_new=review showed only the timeout step was derived.
        import handshake_formal as formal
        pinned = (Path(__file__).resolve().parents[2] / '.cache/reference'
                  / 'fortress-rollback-25e8020d1a5fd40c4f16b37f97b5ec5329a8566d'
                  / 'specs/tla/traces/sync-handshake-v1/matching.ndjson')
        if not pinned.is_file():
            self.skipTest('pinned reference tree is not present in this checkout')
        scheduler = [json.loads(line) for line in pinned.read_text(encoding='utf-8').splitlines()]
        actual = json.loads((Path(__file__).resolve().parent / 'fixtures' / 'matching-actual.json').read_text(encoding='utf-8'))
        rows, _, timing = formal.project_matching(actual, scheduler)
        self.assertEqual(timing['duplicate_step'], 9)
        # project_matching binds scheduler step N to rows[N + 1] (rows[0] is the
        # trace header), and the checker's mutation step uses the same numbering.
        mutated = rows[timing['duplicate_step'] + 1]
        self.assertEqual(mutated['action'], 'HandleSyncReply')
        self.assertEqual(mutated['updates']['syncRemaining'], {'p1': 1, 'p2': 2})

    def test_control_plan_uses_the_supplied_steps(self):
        # Value: protects=control mutations and expected prefixes follow the projected steps;
        # fails_when=check substitutes a literal for a projected row;
        # why_new=review showed a scalar-argument plan still let `check` pass constants;
        # seam=control_plan takes the projection results themselves.
        from handshake_formal import control_plan, bind_verdicts
        duplicate = {'duplicate_step': 5}
        mismatch_rows = [{'step': 0, 'action': 'Init'}, {'step': 2, 'action': 'HandleSyncReply'}]
        timeout = {'report_step': 7}
        plan = control_plan(duplicate, mismatch_rows, timeout)
        self.assertEqual({name: mutation['step'] for name, mutation in plan.items()},
                         {'godot-observed-duplicate-decrement': 5,
                          'godot-observed-missing-incompatibility': 2,
                          'godot-observed-missing-timeout-event': 7})
        cases = {positive: ('accepted', None) for positive in
                 ('godot-observed-matching', 'godot-observed-mismatch', 'godot-observed-timeout')}
        cases.update({name: ('rejected as required', mutation['step']) for name, mutation in plan.items()})
        prefixes = {name: [str(i) for i in range(1, step + 1)] for name, (_, step) in cases.items() if step}
        bound = bind_verdicts(transcript(list(cases), prefixes), cases)
        self.assertEqual(bound['godot-observed-duplicate-decrement'], [1, 2, 3, 4, 5])
        self.assertEqual(bound['godot-observed-missing-incompatibility'], [1, 2])
        self.assertEqual(bound['godot-observed-missing-timeout-event'], [1, 2, 3, 4, 5, 6, 7])

    def test_check_has_no_step_literals(self):
        # Value: protects=`check` feeds control_plan the real projections;
        # fails_when=a future edit reintroduces a hard-coded step in check;
        # why_new=review asked for the construction boundary to be provable;
        # seam=source inspection of the one call site.
        import inspect
        import handshake_formal as formal
        source = inspect.getsource(formal.check)
        self.assertIn('control_plan(matching_timing, mismatch_rows, timeout_timing)', source)
        self.assertNotRegex(source, r"'step':\s*\d")
        for variable in ('duplicate_mutation', 'mismatch_mutation', 'timeout_mutation'):
            with self.subTest(variable=variable):
                self.assertIn(f"{variable} = plan['", source)
        # `control_plan` itself must read the projections, not accept a number.
        plan_source = inspect.getsource(formal.control_plan)
        self.assertIn("matching_timing['duplicate_step']", plan_source)
        self.assertIn("timeout_timing['report_step']", plan_source)
        self.assertIn("row['step']", plan_source)

    def test_missing_duplicate_or_unknown_verdict_fails_closed(self):
        order = list(CASES)
        prefixes = control_prefixes()
        for dropped in ('godot-observed-duplicate-decrement', 'godot-observed-missing-incompatibility'):
            with self.subTest(dropped=dropped), self.assertRaisesRegex(ValueError, 'verdict names'):
                bind_verdicts(transcript([name for name in order if name != dropped], prefixes), CASES)
        with self.assertRaisesRegex(ValueError, 'verdict names'):
            bind_verdicts(transcript(order + ['godot-observed-unsubmitted'], prefixes,
                                     {'godot-observed-unsubmitted': 'accepted'}), CASES)
        with self.assertRaisesRegex(ValueError, 'appears twice'):
            bind_verdicts(transcript(order, prefixes) + transcript(order, prefixes), CASES)

    def test_unrecognized_pass_line_is_not_silently_ignored(self):
        # Value: protects=every case the checker reports reaches the binder;
        # fails_when=an extra or malformed verdict hides between complete ones;
        # why_new=review reproduced a `PASS unexpected: skipped` line passing the gate.
        transcript_text = transcript(list(CASES), control_prefixes())
        for extra in ('PASS godot-observed-unexpected: skipped (3 trace rows, 0.100s)',
                      'PASS godot-observed-unexpected: accepted',
                      'PASS godot-observed-mismatch: accepted (4 trace rows)'):
            with self.subTest(extra=extra), self.assertRaisesRegex(ValueError, 'unrecognized verdict line'):
                bind_verdicts(transcript_text + extra + '\n', CASES)


if __name__ == '__main__':
    unittest.main()
