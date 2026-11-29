"""A replay receipt requires the same complete observation from both fresh processes."""
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from p2p_artifact import parse_godot, read_scenario, replay_godot
from p2p_contract import REVISION
from p2p_launch import main


class ArtifactReplayTests(unittest.TestCase):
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
