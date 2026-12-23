"""Value: rejects false queue parity; existing replay tests never execute a Godot queue; no test seam."""
import copy
import unittest
import tempfile
import tomllib
from pathlib import Path
from unittest.mock import patch
from queue_launch import observation_source, OBSERVATION_HOOK
from queue_contract import validate_bundle, compare
from queue_corpus import bundle
from source_wire import RECOVERY_REVISION, REVIEWED_REVISION


class QueueContractTests(unittest.TestCase):
    def test_bundle_mutations(self):
        valid = {'format': 1, 'upstream_revision': 'd124c89080004d96971a629bb0427056ee1805e3', 'cases': [
            {'name': 'small', 'capacity': 2, 'input_width': 1, 'player': 0, 'operations': [{'kind': 'add', 'frame': 0, 'bytes': '01'}]}]}
        self.assertEqual(validate_bundle(valid), valid)
        mutations = [('format', True), ('format', 2), ('upstream_revision', 'stale'), ('cases', []), ('unknown', 1)]
        for key, value in mutations:
            with self.subTest(key=key, value=value):
                bad = copy.deepcopy(valid)
                bad[key] = value
                with self.assertRaises(ValueError):
                    validate_bundle(bad)
        for key, value in [('capacity', 1), ('input_width', 33), ('player', 8), ('operations', []), ('capacity', 2.0)]:
            with self.subTest(key=key, value=value):
                bad = copy.deepcopy(valid)
                bad['cases'][0][key] = value
                with self.assertRaises(ValueError):
                    validate_bundle(bad)
        for bad_op in [{'kind': 'read', 'frame': True}, {'kind': 'add', 'frame': 0, 'bytes': 'FF'},
                       {'kind': 'add_reclaim', 'frame': 0, 'bytes': '01', 'floor': True},
                       {'kind': 'delay_reclaim', 'value': 1, 'floor': -1}, {'kind': 'retained', 'frame': 1.0},
                       {'kind': 'reset', 'extra': 1}, {'kind': 'unknown'}, {'kind': 'read', 'frame': -1}]:
            with self.subTest(operation=bad_op):
                bad = copy.deepcopy(valid)
                bad['cases'][0]['operations'] = [bad_op]
                with self.assertRaises(ValueError):
                    validate_bundle(bad)

    def test_freeze_operations_and_disconnected_status_validate(self):
        valid = {'format': 1, 'upstream_revision': 'd124c89080004d96971a629bb0427056ee1805e3', 'cases': [
            {'name': 'freeze', 'capacity': 4, 'input_width': 1, 'player': 0, 'operations': [
                {'kind': 'add', 'frame': 0, 'bytes': '01'},
                {'kind': 'freeze_at', 'frame': 0},
                {'kind': 'read', 'frame': 1},
            ]}]}
        self.assertEqual(validate_bundle(valid), valid)
        for bad in ({'kind': 'freeze_at', 'frame': -1}, {'kind': 'freeze_at', 'frame': 0, 'extra': 1},
                    {'kind': 'freeze_at'}, {'kind': 'freeze_at', 'frame': True}):
            with self.subTest(operation=bad):
                changed = copy.deepcopy(valid)
                changed['cases'][0]['operations'][1] = bad
                with self.assertRaises(ValueError):
                    validate_bundle(changed)
        record = {'index': 0, 'kind': 'read', 'accepted': True, 'frame': 1, 'bytes': '02',
                  'status': 'disconnected', 'first_incorrect': -1, 'delay': 0}
        trace = {'format': 1, 'upstream_revision': valid['upstream_revision'], 'complete': True,
                 'cases': [{'name': 'freeze', 'records': [record]}]}
        compare(trace, copy.deepcopy(trace), ['freeze'], [1])

    def test_record_shape_validation_is_kind_specific(self):
        base = {'index': 0, 'kind': 'read', 'accepted': True, 'frame': 1, 'bytes': '02',
                'status': 'disconnected', 'first_incorrect': -1, 'delay': 0}
        valid = {'format': 1, 'upstream_revision': 'd124c89080004d96971a629bb0427056ee1805e3', 'complete': True,
                 'cases': [{'name': 'shape', 'records': [base]}]}
        compare(valid, copy.deepcopy(valid), ['shape'], [1])
        invalid = [
            {'kind': 'add', 'accepted': False, 'frame': -1, 'bytes': 'zz', 'status': 'disconnected'},
            {'kind': 'add', 'accepted': True, 'frame': -1, 'bytes': '', 'status': 'none'},
            {'kind': 'add', 'accepted': False, 'frame': 0, 'bytes': '', 'status': 'none'},
            {'kind': 'freeze_at', 'accepted': True, 'frame': -1, 'bytes': '', 'status': 'predicted'},
            {'kind': 'freeze_at', 'accepted': True, 'frame': -1, 'bytes': '02', 'status': 'none'},
            {'kind': 'read', 'accepted': False, 'frame': -1, 'bytes': '02', 'status': 'none'},
            {'kind': 'read', 'accepted': True, 'frame': -1, 'bytes': '02', 'status': 'confirmed'},
            {'kind': 'read', 'accepted': True, 'frame': 1, 'bytes': '', 'status': 'confirmed'},
            {'kind': 'read', 'accepted': True, 'frame': 1, 'bytes': '0', 'status': 'confirmed'},
            {'kind': 'read', 'accepted': True, 'frame': 1, 'bytes': 'GG', 'status': 'confirmed'},
            {'kind': 'read', 'accepted': True, 'frame': 1, 'bytes': '02', 'status': 'none'},
            {'kind': 'reset', 'accepted': False, 'frame': -1, 'bytes': '', 'status': 'none'},
            {'kind': 'delay', 'accepted': True, 'frame': 0, 'bytes': '', 'status': 'none'},
        ]
        for change in invalid:
            with self.subTest(record=change):
                bad = copy.deepcopy(valid)
                bad['cases'][0]['records'][0].update(change)
                with self.assertRaisesRegex(ValueError, 'shape: operation 0'):
                    compare(bad, copy.deepcopy(bad), ['shape'], [1])

    def test_observation_hook_preserves_original_and_replaces_stale_copy(self):
        # The observed crate must come from fresh pinned bytes, never an old altered hook.
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / 'pinned'
            (source / 'src/input_queue').mkdir(parents=True)
            (source / 'Cargo.toml').write_text('[package]\nname = "fixture"\n')
            (source / 'Cargo.lock').write_text('')
            original = b'// immutable source\n'
            (source / 'src/input_queue/mod.rs').write_bytes(original)
            with patch('queue_launch.CACHE', root / 'cache'):
                manifest, receipt = observation_source(source, REVIEWED_REVISION)
                workspace = manifest.parent.parent
                hooked = workspace / 'fortress/src/input_queue/mod.rs'
                dependency = tomllib.loads(manifest.read_text())['dependencies']['fortress-rollback']['path']
                self.assertEqual((manifest.parent / dependency).resolve(), workspace / 'fortress')
                candidate, _ = observation_source(source, RECOVERY_REVISION)
                self.assertNotEqual(candidate.parent.parent, workspace)
                self.assertEqual(hooked.read_bytes(), original + OBSERVATION_HOOK.encode())
                timestamps = {path: path.stat().st_mtime_ns for path in [hooked, manifest, manifest.with_name('Cargo.lock')]}
                observation_source(source, REVIEWED_REVISION)
                self.assertEqual({path: path.stat().st_mtime_ns for path in timestamps}, timestamps)
                injected = manifest.with_name('build.rs')
                injected.write_text('hostile build script')
                hooked.write_text('altered wrapper')
                _, repeated = observation_source(source, REVIEWED_REVISION)
                self.assertEqual(receipt, repeated)
                self.assertFalse(injected.exists())
                self.assertEqual(hooked.read_bytes(), original + OBSERVATION_HOOK.encode())
                self.assertEqual((source / 'src/input_queue/mod.rs').read_bytes(), original)
                self.assertTrue(receipt['original_queue_unmodified'])

    def test_selected_revision_must_match_bundle_and_each_trace(self):
        # Value: both registered revisions must reject the other's otherwise valid artifact.
        for current, other in ((REVIEWED_REVISION, RECOVERY_REVISION), (RECOVERY_REVISION, REVIEWED_REVISION)):
            candidate = bundle(current)
            self.assertEqual(validate_bundle(candidate, source_revision=current), candidate)
            with self.assertRaisesRegex(ValueError, 'stale queue revision'):
                validate_bundle(candidate, source_revision=other)
            trace = {'format': 1, 'upstream_revision': current, 'complete': True, 'cases': []}
            compare(trace, trace, [], [], source_revision=current)
            mismatched = dict(trace, upstream_revision=other)
            for left, right in ((trace, mismatched), (mismatched, trace)):
                with self.assertRaisesRegex(ValueError, 'queue trace revision'):
                    compare(left, right, [], [], source_revision=current)

    def test_first_divergence_and_complete_consumption(self):
        record = {'index': 0, 'kind': 'read', 'accepted': True, 'frame': 0, 'bytes': '01',
                  'status': 'predicted', 'first_incorrect': -1, 'delay': 0}
        trace = {'format': 1, 'upstream_revision': 'd124c89080004d96971a629bb0427056ee1805e3',
                 'complete': True, 'cases': [{'name': 'small', 'records': [record]}]}
        compare(trace, copy.deepcopy(trace), ['small'], [1])
        for key, value in [('frame', 1), ('bytes', '02'), ('status', 'confirmed'), ('first_incorrect', 0),
                           ('accepted', 1), ('delay', True), ('index', 1), ('kind', 'confirmed')]:
            bad = copy.deepcopy(trace)
            bad['cases'][0]['records'][0][key] = value
            with self.subTest(key=key):
                with self.assertRaisesRegex(ValueError, 'small.*operation 0'):
                    compare(trace, bad, ['small'], [1])
        for mutate in (lambda x: x['cases'][0]['records'].clear(), lambda x: x['cases'].clear(),
                       lambda x: x.update(complete=False), lambda x: x.update(format=True)):
            bad = copy.deepcopy(trace)
            mutate(bad)
            with self.assertRaises(ValueError):
                compare(trace, bad, ['small'], [1])


if __name__ == '__main__':
    unittest.main()
