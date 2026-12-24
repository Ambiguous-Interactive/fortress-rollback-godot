"""Value: pins the aggregation model launcher's strict TLC evidence and fold mutant."""
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import pacing_formal
from formal_controls import COMPLETE

POSITIVE_LOG = COMPLETE + '\n900,877 states generated, 26,244 distinct states found, 0 states left on queue.\n'
MUTANT_LOG = ('Error: Invariant FoldMatchesMaxSemantic is violated.\n'
              '471 states generated, 230 distinct states found, 215 states left on queue.\n')


class AggregationModelTests(unittest.TestCase):
    # Value: protects=mutant removes connection gating only; fails_when=anchor moves/duplicates; why_new=silent no-op hides broken pin; seam=none
    def test_mutant_changes_only_the_fold_connection_gate(self):
        source = 'Prefix.\n' + pacing_formal.FOLD_BEFORE + '\nSuffix.\n'
        mutated = pacing_formal.aggregation_mutant(source)
        self.assertEqual(mutated, 'Prefix.\n' + pacing_formal.FOLD_AFTER + '\nSuffix.\n')
        self.assertNotIn('handleConnected', mutated)
        self.assertIn('MaxI(acc, avg[e])', mutated)
        for bad in ('no anchor\n', source + pacing_formal.FOLD_BEFORE):
            with self.subTest(bad=bad[:20]), self.assertRaisesRegex(ValueError, 'mutant anchor'):
                pacing_formal.aggregation_mutant(bad)

    # Value: protects=positive TLC outcome strictness; fails_when=tool/parse error, non-zero exit, violation, queue or zero states; why_new=parser is the gate; seam=none
    def test_positive_outcome_requires_exhaustive_clean_run(self):
        self.assertEqual(
            pacing_formal.model_outcome(0, POSITIVE_LOG, 'positive', expected=None),
            {'exit_code': 0, 'generated_states': 900877, 'distinct_states': 26244, 'queued_states': 0},
        )
        summary = '900,877 states generated, 26,244 distinct states found, 0 states left on queue.\n'
        rejected = [
            (12, POSITIVE_LOG),
            (0, summary),
            (0, '  "' + COMPLETE + '"\n' + summary),
            (0, COMPLETE + '\n0 states generated, 0 distinct states found, 0 states left on queue.\n'),
            (0, COMPLETE + '\n10 states generated, 5 distinct states found, 3 states left on queue.\n'),
            (0, POSITIVE_LOG + 'Error: Invariant AggregateBounded is violated.\n'),
            (0, POSITIVE_LOG.replace(COMPLETE, COMPLETE + '\nError: Parsing or semantic analysis failed.')),
            (0, POSITIVE_LOG + 'TLC threw an unexpected exception\n'),
            (0, POSITIVE_LOG + '1 states generated, 1 distinct states found, 0 states left on queue.\n'),
            (0, COMPLETE + '\n0 states generated, 26,244 distinct states found, 0 states left on queue.\n'),
            (0, POSITIVE_LOG + 'TIMEOUT: TLC exceeded its 900 second bound\n'),
            (0, POSITIVE_LOG + 'TOOL_FAILURE: java could not start\n'),
        ]
        for code, log in rejected:
            with self.subTest(code=code, log=log.splitlines()[0]), self.assertRaises(ValueError):
                pacing_formal.model_outcome(code, log, 'positive', expected=None)

    # Value: protects=mutant exact invariant and exit 12; fails_when=wrong exit/category/name, extra violation, parse/tool error or clean completion; why_new=fail closed; seam=none
    def test_mutant_outcome_requires_exact_named_invariant_and_exit_12(self):
        expected = pacing_formal.MUTANT_COUNTEREXAMPLE
        self.assertEqual(expected, 'Error: Invariant FoldMatchesMaxSemantic is violated.')
        self.assertEqual(
            pacing_formal.model_outcome(12, MUTANT_LOG, 'mutant', expected=expected),
            {'exit_code': 12, 'generated_states': 471, 'distinct_states': 230, 'queued_states': 215,
             'counterexample': expected},
        )
        rejected = [
            (0, MUTANT_LOG),
            (13, MUTANT_LOG),
            (12, MUTANT_LOG.replace('FoldMatchesMaxSemantic', 'MultiHandleIdempotent')),
            (12, MUTANT_LOG.replace('Invariant FoldMatchesMaxSemantic is', 'Temporal property FoldMatchesMaxSemantic was')),
            (12, MUTANT_LOG.replace('is violated', 'was violated')),
            (12, COMPLETE + '\n' + MUTANT_LOG),
            (12, MUTANT_LOG + 'Error: Invariant AggregateBounded is violated.\n'),
            (12, '  ' + MUTANT_LOG),
            (12, MUTANT_LOG + 'Error: Parsing or semantic analysis failed.\n'),
            (12, MUTANT_LOG + 'TLC threw an unexpected exception\n'),
            (12, MUTANT_LOG.splitlines()[0] + '\n'),
            (12, MUTANT_LOG + 'TIMEOUT: TLC exceeded its 900 second bound\n'),
            (12, MUTANT_LOG.replace('471 states generated', '100 states generated')),
        ]
        for code, log in rejected:
            with self.subTest(code=code, log=log.splitlines()[0]), self.assertRaises(ValueError):
                pacing_formal.model_outcome(code, log, 'mutant', expected=expected)
        with self.assertRaisesRegex(ValueError, 'explored no states'):
            pacing_formal.model_outcome(
                12, expected + '\n0 states generated, 0 distinct states found, 0 states left on queue.\n',
                'mutant', expected=expected,
            )

    # Value: protects=scratch positive/mutant evidence and hashes; fails_when=wrong module/jar/order or unmutated bytes; why_new=parser alone misses runner; seam=mocked TLC runner
    def test_launcher_runs_pinned_positive_then_mutated_fold(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            upstream = root / 'upstream'
            upstream.mkdir()
            source = ('Module prefix\n' + pacing_formal.FOLD_BEFORE + '\nModule suffix\n').encode('utf-8')
            config = b'INVARIANT FoldMatchesMaxSemantic\n'
            (upstream / pacing_formal.AGGREGATION_MODULE).write_bytes(source)
            (upstream / pacing_formal.AGGREGATION_CONFIG).write_bytes(config)
            calls = []

            def fake_run(directory, jar, module):
                calls.append((directory.name, module, jar))
                log = POSITIVE_LOG if directory.name == 'positive' else MUTANT_LOG
                code = 0 if directory.name == 'positive' else 12
                (directory / 'tlc.log').write_text(log, encoding='utf-8')
                return code, log

            with patch.object(pacing_formal, 'run_model', side_effect=fake_run):
                result = pacing_formal.check_aggregation_model(upstream, root / 'out', Path('/jar'))
            self.assertEqual(calls, [('positive', 'FrameAdvantageAggregation', Path('/jar')),
                                     ('mutant', 'FrameAdvantageAggregation', Path('/jar'))])
            self.assertEqual((root / 'out/positive' / pacing_formal.AGGREGATION_MODULE).read_bytes(), source)
            mutant = (root / 'out/mutant' / pacing_formal.AGGREGATION_MODULE).read_text(encoding='utf-8')
            self.assertIn(pacing_formal.FOLD_AFTER, mutant)
            self.assertNotIn('handleConnected', mutant)
            self.assertEqual((root / 'out/mutant' / pacing_formal.AGGREGATION_CONFIG).read_bytes(), config)
            self.assertEqual((upstream / pacing_formal.AGGREGATION_MODULE).read_bytes(), source)
            self.assertEqual(result['positive']['distinct_states'], 26244)
            self.assertEqual(result['mutant']['exit_code'], 12)
            self.assertEqual(result['mutant']['counterexample'], pacing_formal.MUTANT_COUNTEREXAMPLE)
            self.assertEqual(result['config_sha256'], pacing_formal.digest(upstream / pacing_formal.AGGREGATION_CONFIG))
            self.assertNotEqual(result['mutant_sha256'], result['module_sha256'])

    # Value: protects=missing model/anchor fails before TLC; fails_when=broken pin reaches TLC or mutates unanchored bytes; why_new=evidence needs anchor; seam=mocked TLC runner
    def test_missing_or_unmatched_model_fails_before_tlc(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            upstream = root / 'upstream'
            upstream.mkdir()
            with patch.object(pacing_formal, 'run_model') as run:
                with self.assertRaisesRegex(ValueError, 'missing'):
                    pacing_formal.check_aggregation_model(upstream, root / 'out', Path('/jar'))
                run.assert_not_called()
            (upstream / pacing_formal.AGGREGATION_MODULE).write_text('no fold\n', encoding='utf-8')
            (upstream / pacing_formal.AGGREGATION_CONFIG).write_text('cfg\n', encoding='utf-8')
            with patch.object(pacing_formal, 'run_model') as run:
                with self.assertRaisesRegex(ValueError, 'mutant anchor'):
                    pacing_formal.check_aggregation_model(upstream, root / 'out', Path('/jar'))
                run.assert_not_called()

    # Value: protects=surviving mutant rejected; fails_when=TLC reports clean run for mutated module; why_new=negative control must not pass; seam=mocked TLC runner
    def test_a_surviving_mutant_is_rejected(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            upstream = root / 'upstream'
            upstream.mkdir()
            (upstream / pacing_formal.AGGREGATION_MODULE).write_text(
                'Prefix.\n' + pacing_formal.FOLD_BEFORE + '\n', encoding='utf-8')
            (upstream / pacing_formal.AGGREGATION_CONFIG).write_text('cfg\n', encoding='utf-8')

            def fake_run(directory, jar, module):
                (directory / 'tlc.log').write_text(POSITIVE_LOG, encoding='utf-8')
                return 0, POSITIVE_LOG

            with patch.object(pacing_formal, 'run_model', side_effect=fake_run):
                with self.assertRaisesRegex(ValueError, 'clean completion'):
                    pacing_formal.check_aggregation_model(upstream, root / 'out', Path('/jar'))


if __name__ == '__main__':
    unittest.main()
