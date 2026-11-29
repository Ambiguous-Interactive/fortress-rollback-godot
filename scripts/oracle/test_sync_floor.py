"""Value: rejects false floor parity; schedule mutations and the canonical-bundle gate."""
import copy
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from contract import checksum
from sync_floor_contract import (
    compare_records,
    first_acceptance_divergence,
    validate_confirmed_history,
    validate_records,
)
from sync_floor_corpus import ADVANCE_FRAMES, baseline_states, bundle, validate_bundle


class SyncFloorCorpusTests(unittest.TestCase):
    def setUp(self):
        self.bundle = bundle()
        self.scenario = self.bundle['scenario']
        self.baseline = [bytes.fromhex(state) for state in self.bundle['baseline']]

    # Value: protects=observer evidence; fails_when=duplicate nested status hides a conflicting advance; why_new=bounded traces require exact statuses; seam=stdout parser
    def test_observer_rejects_duplicate_advance_status(self):
        from sync_floor_launch import parse_godot

        prefix = 'FORTRESS_SYNC_FLOOR_RESULT '
        clean = '{"operations":[{"advance_code":"READY"}]}'
        self.assertEqual(parse_godot(prefix + clean, ''), {'operations': [{'advance_code': 'READY'}]})
        mutant = clean.replace('"advance_code":"READY"', '"advance_code":"PREDICTION_STALL","advance_code":"READY"')
        with self.assertRaisesRegex(ValueError, 'duplicate trace field: advance_code'):
            parse_godot(prefix + mutant, '')

    # Value: protects=clean adapter provenance; fails_when=leftover Cargo build script survives; seam=staging
    def test_adapter_reconciles_expected_files_before_build(self):
        import sync_floor_launch

        with TemporaryDirectory() as temporary:
            root = Path(temporary)
            tree = root / 'verified'
            tree.mkdir()
            with patch.object(sync_floor_launch, 'CACHE', root / 'cache'):
                manifest, original = sync_floor_launch.write_adapter('clean', tree, 'sync_floor')
                injected = manifest.with_name('build.rs')
                injected.write_text('fn main() {}')
                rebuilt, staged = sync_floor_launch.write_adapter('clean', tree, 'sync_floor')
            self.assertEqual(rebuilt, manifest)
            self.assertEqual(staged, original)
            self.assertFalse(injected.exists())

    def test_schedule_shape_and_flags(self):
        self.assertEqual(validate_bundle(self.bundle), self.bundle)
        kinds = [operation['kind'] for operation in self.scenario['operations']]
        self.assertEqual(kinds.count('advance'), ADVANCE_FRAMES)
        self.assertEqual(kinds.count('observe'), 2 * ADVANCE_FRAMES)
        refused = [operation for operation in self.scenario['operations']
                   if operation['kind'] == 'receive' and operation['accepted'] is False]
        # One above-floor refusal per late frame plus the stale floor after each advance.
        self.assertEqual(len(refused), 2 * (ADVANCE_FRAMES - 12))
        delay = next(operation for operation in self.scenario['operations'] if operation['kind'] == 'delay')
        self.assertEqual((delay['player'], delay['value']), (0, 2))
        for mutation in [
                lambda data: data['scenario'].update(players=4),
                lambda data: data['scenario']['operations'][0].update(frame=-1),
                lambda data: data['scenario']['operations'][0].update(accepted=not data['scenario']['operations'][0]['accepted']),
                lambda data: data['baseline'].__setitem__(3, '00' * 16),
                lambda data: data.pop('baseline')]:
            bad = copy.deepcopy(self.bundle)
            mutation(bad)
            with self.subTest(mutation=mutation):
                with self.assertRaises(ValueError):
                    validate_bundle(bad)

    def test_confirmed_history_validation(self):
        complete = {'format': 1, 'operations': [
            {'index': frame, 'kind': 'advance', 'advanced': True, 'confirmed_frame': frame, 'requests': [
                {'kind': 'advance', 'frame': frame, 'state_bytes': state.hex(), 'checksum': checksum(state), 'inputs': []}]}
            for frame, state in enumerate(self.baseline[1:])]}
        validate_confirmed_history(complete, self.baseline)
        bad = copy.deepcopy(complete)
        bad['operations'][7]['requests'][0]['state_bytes'] = '00' * 16
        with self.assertRaisesRegex(ValueError, 'confirmed frame 7'):
            validate_confirmed_history(bad, self.baseline)
        truncated = copy.deepcopy(complete)
        truncated['operations'].pop()
        with self.assertRaisesRegex(ValueError, 'confirmed frame 39'):
            validate_confirmed_history(truncated, self.baseline)

    def test_record_validation_and_comparison(self):
        full = self._synthetic_trace()
        validate_records(full, self.scenario, complete=False)
        compare_records(full, copy.deepcopy(full), self.scenario)
        for mutate in [
                lambda records: records[0].update(accepted=not records[0]['accepted']),
                lambda records: records[0].update(scheduled=records[0]['scheduled'] + 1),
                lambda records: records[0].update(player=2),
                lambda records: records[0].update(frame=1),
                lambda records: records[0].update(bytes='ff'),
                lambda records: records[1].update(floor=records[1]['floor'] + 1),
                lambda records: records[1]['players'][0].update(range=[2, 1]),
                lambda records: records[1]['players'][1].update(confirmed_floor='ffff'),
                lambda records: records[1]['players'][2].update(retained_floor='00'),
                lambda records: records[2]['requests'][1]['inputs'][0].update(status='predicted'),
                lambda records: records[2]['requests'][1]['inputs'][0].update(bytes='ff'),
                lambda records: records[2]['requests'][0].update(state_bytes='00' * 16),
                lambda records: records[2]['requests'][0].update(checksum='00' * 32),
                lambda records: records[2]['requests'][1].update(inputs=[]),
                lambda records: records[2].update(confirmed_frame=records[2]['confirmed_frame'] + 1),
                lambda records: records.append(dict(records[-1]))]:
            bad = copy.deepcopy(full)
            mutate(bad['operations'])
            with self.subTest(mutation=mutate):
                with self.assertRaises(ValueError):
                    validate_records(bad, self.scenario, complete=False)

    def test_delay_record_pinning(self):
        """The delay record echoes the scheduled raise and the staged frontier shift."""
        from sync_floor_contract import _contexts, validate_record
        scenario = self.scenario
        index = next(i for i, operation in enumerate(scenario['operations']) if operation['kind'] == 'delay')
        context = _contexts(scenario)[index]
        record = {'index': index, 'kind': 'delay', 'player': 0, 'value': 2, 'ok': True,
                  'frame_delay': 2, 'last_added': 21}
        validate_record(record, scenario, context)
        for mutate in [
                lambda r: r.update(player=1),
                lambda r: r.update(value=3),
                lambda r: r.update(frame_delay=3),
                lambda r: r.update(last_added=20)]:
            bad = copy.deepcopy(record)
            mutate(bad)
            with self.subTest(mutation=mutate):
                with self.assertRaises(ValueError):
                    validate_record(bad, scenario, context)

    def test_first_acceptance_divergence(self):
        clean = [{'index': 0, 'kind': 'receive', 'accepted': False}, {'index': 1, 'kind': 'advance'}]
        mutant = [dict(clean[0], accepted=True), {'index': 1, 'kind': 'advance'}]
        self.assertEqual(first_acceptance_divergence({'operations': clean}, {'operations': mutant}), 0)
        self.assertIsNone(first_acceptance_divergence({'operations': clean}, {'operations': clean}))

    def _synthetic_trace(self):
        """A well-formed prefix: one submit, one observe, one advance."""
        states = self.baseline
        operations = self.scenario['operations']
        self.assertEqual(operations[0]['kind'], 'submit')
        self.assertEqual(operations[1]['kind'], 'observe')
        self.assertEqual(operations[2]['kind'], 'advance')
        records = [
            {'index': 0, 'kind': 'submit', 'player': 0, 'frame': 0, 'bytes': operations[0]['bytes'],
             'accepted': True, 'scheduled': 0},
            {'index': 1, 'kind': 'observe', 'floor': 0, 'players': [
                {'range': None, 'confirmed_floor': None, 'retained_floor': None} for _ in range(3)]},
            {'index': 2, 'kind': 'advance', 'advanced': True, 'confirmed_frame': -1, 'requests': [
                {'kind': 'save', 'frame': 0, 'state_bytes': states[0].hex(), 'checksum': checksum(states[0]), 'inputs': []},
                {'kind': 'advance', 'frame': 0, 'state_bytes': states[1].hex(), 'checksum': checksum(states[1]),
                 'inputs': [{'player': 0, 'bytes': '01', 'status': 'confirmed'},
                            {'player': 1, 'bytes': '01', 'status': 'predicted'},
                            {'player': 2, 'bytes': '01', 'status': 'predicted'}]}]},
        ]
        return {'format': 1, 'operations': records}


if __name__ == '__main__':
    unittest.main()
