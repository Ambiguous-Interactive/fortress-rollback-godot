"""A replay receipt requires the same complete observation from both fresh processes."""
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from p2p_artifact import parse_godot, read_scenario, replay_godot, shrink
from p2p_contract import REVISION
from p2p_launch import main


class ArtifactReplayTests(unittest.TestCase):
    def test_fresh_confirmation_rejects_changed_diagnostic_packet_producer(self):
        operations = [dict(kind='poll', peer=0, now_us=time) for time in (1, 2)]
        scenario = dict(format=1, players=2, input_delay=0, max_prediction=4, operations=operations)
        packet = {'from': 0, 'to': 1, 'semantic': {'kind': 'input'}}
        original = dict(records=[dict(outgoing=[0]), dict(outgoing=[])], packets=[packet])
        drifted = dict(records=[dict(outgoing=[]), dict(outgoing=[0])], packets=[packet])
        message = 'packet 0: semantic mismatch'

        def replay_source(_binary, _path, _value, directory, name, **_options):
            (directory / f'{name}-source.json').write_text(json.dumps(drifted))
            return drifted

        with (TemporaryDirectory() as temporary,
              patch('p2p_artifact.minimize', return_value=(scenario, (0, 1), message, {'probes': 0})),
              patch('p2p_artifact.replay_source', side_effect=replay_source),
              patch('p2p_artifact.replay_godot', return_value={}) as godot):
            with self.assertRaisesRegex(ValueError, 'fresh confirmation changed the original diagnostic position'):
                shrink('anchored', Path('p2p'), Path('godot'), scenario, original,
                       message, Path(temporary), source_revision=REVISION)
            godot.assert_not_called()

    def test_operation_only_shrink_keeps_the_original_failing_operation(self):
        operations = [dict(kind='poll', peer=0, now_us=time) for time in (1, 2, 3)]
        scenario = dict(format=1, players=2, input_delay=0, max_prediction=4, operations=operations)

        def trace(value):
            return dict(records=[dict(outgoing=[]) for _ in value['operations']], packets=[])

        def execute(_binary, _log, contents):
            return json.dumps(trace(json.loads(contents))), ''

        def observe(_engine, path, _log, _observer, *, project):
            return [operation['now_us'] for operation in json.loads(path.read_text())['operations']]

        def compare(times, *_):
            if times == [1, 2, 3]:
                return 'operation 2: confirmed_frame mismatch'
            if times == [1, 2]:
                return 'operation 1: confirmed_frame mismatch'
            return None

        def replay_source(_binary, _path, value, directory, name, **_options):
            (directory / f'{name}-source.json').write_text(json.dumps(trace(value)))
            return trace(value)

        with (TemporaryDirectory() as temporary,
              patch('p2p_artifact.execute', side_effect=execute),
              patch('p2p_artifact.validate'),
              patch('p2p_artifact.observe_godot', side_effect=observe),
              patch('p2p_artifact.comparison_diagnostic', side_effect=compare),
              patch('p2p_artifact.replay_source', side_effect=replay_source),
              patch('p2p_artifact.replay_godot', return_value={})):
            reduced = shrink('anchored', Path('p2p'), Path('godot'), scenario, trace(scenario),
                             'operation 2: confirmed_frame mismatch', Path(temporary), source_revision=REVISION)
        self.assertEqual(reduced['minimized_failure'], 'operation 2: confirmed_frame mismatch')
        self.assertEqual(reduced['statistics']['final_operations'], 3)

    # Value: a value probe must change both submissions of a stalled sample without retargeting its delivery.
    def test_reduce_staged_value_and_reject_retargeted_delivery_before_godot(self):
        wide = '0000000000000000000000000000000000000000000000000000000000000081'
        zero = '00' * 32
        smaller = '00' * 31 + '01'
        scenario = dict(format=1, players=2, input_delay=2, input_width=32, max_prediction=4, operations=[
            dict(kind='step', peer=0, now_us=1, bytes=wide), dict(kind='step', peer=0, now_us=2, bytes=wide),
            dict(kind='deliver', packet=0, now_us=3),
        ])
        packet = {'from': 0, 'to': 1, 'semantic': {'kind': 'input'}}
        godot_values = []

        def trace(value):
            steps = [op for op in value['operations'] if op['kind'] == 'step']
            retarget = len(steps) == 2 and all(op['bytes'] == zero for op in steps)
            records = [dict(frame_before=4, outgoing=[0] if index == int(retarget) else [])
                       for index in range(len(value['operations']))]
            return dict(records=records, packets=[packet])

        def execute(_binary, _log, contents):
            return json.dumps(trace(json.loads(contents))), ''

        def observe(_engine, path, _log, _observer, *, project):
            operations = json.loads(path.read_text())['operations']
            godot_values.append(tuple(op['bytes'] for op in operations if op['kind'] == 'step'))
            return len(operations)

        def compare(count, *_):
            return 'operation 2: confirmed_frame mismatch' if count == 3 else None

        def replay_source(_binary, _path, value, directory, name, **_options):
            (directory / f'{name}-source.json').write_text(json.dumps(trace(value)))
            return trace(value)

        with (TemporaryDirectory() as temporary,
              patch('p2p_artifact.execute', side_effect=execute),
              patch('p2p_artifact.validate'),
              patch('p2p_artifact.observe_godot', side_effect=observe),
              patch('p2p_artifact.comparison_diagnostic', side_effect=compare),
              patch('p2p_artifact.replay_source', side_effect=replay_source),
              patch('p2p_artifact.replay_godot', return_value={})):
            output = Path(temporary)
            result = shrink('staged', Path('p2p'), Path('godot'), scenario, trace(scenario),
                            'operation 2: confirmed_frame mismatch', output, source_revision=REVISION)
            reduced = json.loads((output / 'staged-minimized-scenario.json').read_text())
        self.assertEqual([op['bytes'] for op in reduced['operations'][:2]], [smaller, smaller])
        self.assertEqual(result['minimized_failure'], 'operation 2: confirmed_frame mismatch')
        self.assertEqual(reduced['input_delay'], 2)
        self.assertEqual(reduced['operations'][2], scenario['operations'][2])
        self.assertNotIn((zero, zero), godot_values)
        self.assertTrue(all(len(set(values)) <= 1 for values in godot_values))

    # Value: a valid re-ranked packet ID must not silently switch to an earlier producer.
    def test_shrink_replays_only_deliveries_from_the_original_producer(self):
        operations = [dict(kind='poll', peer=0, now_us=time) for time in (10, 20, 30, 40)]
        operations.append(dict(kind='deliver', packet=3, now_us=50))
        scenario = dict(format=1, players=2, input_delay=0, max_prediction=4, operations=operations)

        def trace(value, retarget):
            records, packets = [], []
            for index, operation in enumerate(value['operations']):
                time = operation['now_us']
                count = int(time in (10, 20, 30, 40)) + int(time == 30 and retarget and len(value['operations']) == 4)
                packet_ids = list(range(len(packets), len(packets) + count))
                records.append(dict(index=index, outgoing=packet_ids))
                packets.extend(dict(id=packet_id, **{'from': 0, 'to': 1, 'semantic': {'kind': 'input'}}) for packet_id in packet_ids)
            return dict(records=records, packets=packets)

        mandatory = {10, 30, 40, 50}
        for phase in ('never', 'probe', 'confirmation'):
            with self.subTest(retarget=phase), TemporaryDirectory() as temporary:
                output = Path(temporary)
                godot_probes = []

                def execute_source(_command, _log, contents):
                    return json.dumps(trace(json.loads(contents), phase == 'probe')), ''

                def observe(_engine, path, _log, _observer, *, project):
                    times = {op['now_us'] for op in json.loads(path.read_text())['operations']}
                    godot_probes.append(times)
                    return times

                def compare(times, expected, _candidate, _revision):
                    if mandatory <= times:
                        return f'operation {len(expected["records"]) - 1}: confirmed_frame mismatch'
                    return None

                def replay_source(_binary, _path, value, directory, name, **_options):
                    observed = trace(value, phase == 'confirmation')
                    (directory / f'{name}-source.json').write_text(json.dumps(observed))
                    return observed

                with (patch('p2p_artifact.execute', side_effect=execute_source),
                      patch('p2p_artifact.validate'),
                      patch('p2p_artifact.observe_godot', side_effect=observe),
                      patch('p2p_artifact.comparison_diagnostic', side_effect=compare),
                      patch('p2p_artifact.replay_source', side_effect=replay_source),
                      patch('p2p_artifact.replay_godot', return_value={}) as confirm):
                    arguments = ('origin', Path('p2p'), Path('godot'), scenario, trace(scenario, False),
                                 'operation 4: confirmed_frame mismatch', output)
                    if phase == 'confirmation':
                        with self.assertRaisesRegex(ValueError, 'differential confirmation aborted: operation 3: reduced delivery packet origin changed'):
                            shrink(*arguments, source_revision=REVISION)
                        confirm.assert_not_called()
                        continue
                    result = shrink(*arguments, source_revision=REVISION)
                self.assertEqual(result['statistics']['final_operations'], 5 if phase == 'probe' else 4)
                self.assertEqual(mandatory in godot_probes, phase == 'never')
                reduced = json.loads((output / 'origin-minimized-scenario.json').read_text())
                self.assertEqual(reduced['operations'][-1]['packet'], 3 if phase == 'probe' else 2)

    # Value: protects=unambiguous observations; fails_when=one frontier hides another; why_new=raw Godot trace, not scenario ingress; seam=stdout parser
    def test_observation_rejects_duplicate_frontier(self):
        prefix = 'FORTRESS_P2P_RESULT '
        self.assertEqual(parse_godot(prefix + '{"records":[{"confirmed_frame":-1}]}', ''), {'records': [{'confirmed_frame': -1}]})
        with self.assertRaisesRegex(ValueError, 'duplicate trace field: confirmed_frame'):
            parse_godot(prefix + '{"records":[{"confirmed_frame":12,"confirmed_frame":-1}]}', '')

    # Value: protects=stable completion-failure replay; fails_when=a parser diagnostic escapes replay; seam=fresh process output
    def test_replay_reproduces_missing_completion_twice(self):
        with TemporaryDirectory() as temporary:
            output = Path(temporary)
            diagnostic = 'missing/duplicate Godot completion'

            def execute_godot(_command, log):
                log.write_text('engine started\n')
                return 'engine started\n', ''

            with patch('p2p_artifact.execute', side_effect=execute_godot) as execute:
                result = replay_godot('artifact', Path('godot'), output / 'scenario.json', {}, {}, diagnostic, output, REVISION)
            self.assertEqual(execute.call_count, 2)
            self.assertEqual(result['actual_artifact'], 'artifact-godot-1.log')
            self.assertEqual((output / result['actual_artifact']).read_text(), 'engine started\n')

    # Value: protects=original scenario bytes; fails_when=an existing output aliases the input; seam=CLI preflight
    def test_artifact_preflight_rejects_output_aliases(self):
        with TemporaryDirectory() as temporary:
            root = Path(temporary)
            saved = root / 'saved.json'
            saved.write_text('original scenario bytes')
            for method in ('hardlink_to', 'symlink_to'):
                with self.subTest(link=method):
                    output = root / method
                    output.mkdir()
                    alias = output / 'artifact-scenario.json'
                    getattr(alias, method)(saved)
                    args = ['p2p_launch', '--godot', 'godot', '--scenario', str(saved), '--output', str(output)]
                    with patch.object(sys, 'argv', args), patch('p2p_launch.run') as run:
                        with self.assertRaisesRegex(ValueError, 'scenario artifact aliases an existing output file'):
                            main()
                        run.assert_not_called()
                    self.assertEqual(saved.read_text(), 'original scenario bytes')

    # Value: protects=both repeats must reproduce the full expected diagnostic; fails_when=one match earns a receipt;
    # why_new=core shrink tests do not exercise repeated confirmation; seam=fixture repeat results
    def test_each_run_requires_the_complete_diagnostic_and_repeat_equal(self):
        wanted = 'operation 2: confirmed_frame mismatch'
        trace = {'records': [1]}
        scenarios = (
            ((wanted, wanted), (trace, trace), None),
            ((wanted, None), (trace, trace), 'observed None'),
            ((wanted, 'operation 1: confirmed_frame mismatch'), (trace, trace), 'operation 1'),
            ((wanted, wanted), (trace, {'records': [2]}), 'Godot repeat mismatch'),
            ((None, None), (trace, trace), None),
        )
        for diagnostics, traces, failure in scenarios:
            expectation = diagnostics[0]
            with self.subTest(diagnostics=diagnostics, traces=traces), TemporaryDirectory() as temporary:
                output = Path(temporary)
                args = ('artifact', Path('godot'), output / 'scenario.json', {}, {}, expectation, output, REVISION)
                with (patch('p2p_artifact.observe_godot', side_effect=traces) as observe,
                      patch('p2p_artifact.comparison_diagnostic', side_effect=diagnostics)):
                    if failure is None:
                        result = replay_godot(*args)
                        self.assertEqual(result['actual_artifact'], 'artifact-actual-1.json')
                        self.assertEqual(len(result['actual_sha256']), 64)
                    else:
                        with self.assertRaisesRegex(ValueError, failure):
                            replay_godot(*args)
                    self.assertEqual(observe.call_count, 2)
                    self.assertEqual(json.loads((output / 'artifact-actual-2.json').read_text()), traces[1])

    # Value: protects=artifact binding and strict input; fails_when=raw byte identity is lost or duplicate scenario fields are accepted;
    # why_new=trace parser tests do not exercise the artifact's input capture; seam=none
    def test_scenario_capture_binds_bytes_and_requires_unique_fields(self):
        with TemporaryDirectory() as temporary:
            path = Path(temporary) / 'scenario.json'
            scenario = dict(format=1, players=2, input_delay=0, max_prediction=4, operations=[dict(kind='poll', peer=0, now_us=1)])
            contents = json.dumps(scenario)
            path.write_text(contents)
            value, compact = read_scenario(path)
            self.assertEqual(value, scenario)
            path.write_text(contents + '\n')
            alternate, padded = read_scenario(path)
            self.assertEqual(alternate, value)
            self.assertNotEqual(compact, padded)
            path.write_text(contents[:-1] + ', "players": 2}')
            with self.assertRaisesRegex(ValueError, 'duplicate trace field: players'):
                read_scenario(path)
