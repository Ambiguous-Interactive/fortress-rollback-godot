"""Prove that receipt assembly fails before publication when evidence is incomplete."""
from argparse import Namespace
import json
from pathlib import Path
import sys
import tempfile
import unittest
import zipfile
from unittest.mock import patch

import coverage
import coverage_bundle
import native_p2p_coverage as p2p
from run_godot_tests import PREFIX

SUITE = 'res://tests/unit/test_input_endpoint.gd'
ENGINE = '4.3.stable.official.77dcf97d8'
SEED = 1701
COMMIT = 'a' * 40
REVISION = 'b' * 40


class CoverageBundleTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.ledger = self.root / 'ledger.json'
        self.native = self.root / 'native.json'
        self.output = self.root / 'published'
        self.engine = self.root / 'godot'
        self.engine.write_bytes(b'engine')
        self.engine.chmod(0o700)
        fingerprint = coverage.executable_fingerprint(self.engine)
        self.engine_digest = fingerprint['sha256']
        self.pins = coverage.digest_bytes(coverage.fetch.MANIFEST.read_bytes())
        for target, result in (
            ('coverage.checkout_commit', COMMIT),
            ('coverage.fetch.parse_manifest', {'sources': {'fortress': {'revision': REVISION}}}),
            ('coverage.registered_suite_cases', {SUITE: ['loss_ack', 'ownership']}),
            ('coverage_bundle.resolve_engine', self.engine),
            ('coverage.pinned_editor', (ENGINE, fingerprint)),
        ):
            patcher = patch(target, return_value=result)
            patcher.start()
            self.addCleanup(patcher.stop)
        self.args = Namespace(ledger=self.ledger, native=[self.native], python=[], spectator=None, native_p2p=None, output=self.output,
                              godot=str(self.engine), seed=SEED, cache=self.root, release=False)
        self.write_ledger(SUITE)
        self.write_native(['loss_ack', 'ownership'])

    def write_ledger(self, target):
        coverage_bundle.write_json(self.ledger, {
            'schema_version': 1, 'inventory': {'source': {'revision': REVISION}, 'records': []},
            'decisions': {'source': {'status': 'covered', 'applicability': 'supported', 'port_test_ids': [target]}},
        })

    def write_native(self, cases, mutate=lambda _: None):
        repetition = {'assertions': 1, 'failures': [], 'states': []}
        records = [{'suite': SUITE, 'case': case, 'category': 'unit', 'seed': str(SEED),
                    'runs': [repetition, repetition]} for case in cases]
        result = {'format': 1, 'complete': True, 'passed': True, 'count': len(records), 'errors': [], 'records': records}
        shard = {'exit': 0, 'command': ['godot', '--seed', str(SEED)], 'stdout': PREFIX + json.dumps(result), 'result': result}
        run = {'shards': [shard], 'result': result}
        receipt = {'format': 1, 'passed': True, 'working_tree_dirty': False, 'commit': COMMIT,
                   'pin_manifest_sha256': self.pins, 'engine': ENGINE, 'engine_sha256': self.engine_digest, 'seed': str(SEED),
                   'platform': 'Linux', 'machine': 'arm64', 'runs': [run, run]}
        # Give mutations independent runs and independent copied versus emitted results.
        receipt = json.loads(json.dumps(receipt))
        mutate(receipt)
        coverage_bundle.write_json(self.native, receipt)

    def reject(self, reason):
        with self.assertRaisesRegex(ValueError, reason):
            coverage_bundle.produce(self.args)
        self.assertFalse(self.output.exists())

    def test_publish_verified_bundle_and_provenance(self):
        coverage_bundle.produce(self.args)
        bundle = coverage.load_json(self.output / 'bundle.json')
        provenance = coverage.load_json(self.output / 'provenance.json')
        self.assertEqual([SUITE], [entry['test_id'] for entry in bundle['results']])
        self.assertEqual(self.native.read_bytes(), (self.output / 'artifacts/native-1.json').read_bytes())
        self.assertEqual(provenance['artifacts'], {'native-1.json': coverage.fetch.digest(self.native)})
        self.assertEqual(provenance['bundle_sha256'], coverage.fetch.digest(self.output / 'bundle.json'))
        self.assertEqual(provenance['engine_sha256'], self.engine_digest)
        self.assertEqual(provenance['commit'], COMMIT)
        commands = provenance['launcher_commands']['native-1.json']['recorded_runs']
        self.assertEqual(commands, [[['godot', '--seed', str(SEED)]]] * 2)
        with self.assertRaisesRegex(ValueError, 'already exists'):
            coverage_bundle.produce(self.args)
        self.assertEqual(bundle, coverage.load_json(self.output / 'bundle.json'))

    def test_publish_preserves_existing_empty_directory(self):
        stage = self.root / 'stage'
        stage.mkdir()
        (stage / 'bundle.json').touch()
        self.output.mkdir()
        with self.assertRaises(FileExistsError):
            coverage_bundle.publish_directory(stage, self.output)
        self.assertEqual(list(self.output.iterdir()), [])
        self.assertTrue((stage / 'bundle.json').is_file())

    def test_filtered_receipt_proves_only_its_case(self):
        self.write_native(['loss_ack'])
        self.reject('missing: ownership')
        self.write_ledger(SUITE + '::loss_ack')
        coverage_bundle.produce(self.args)

    def test_reject_conflicting_inputs(self):
        self.args.native.append(self.native)
        self.reject('conflicting launcher receipts')

    def test_reject_partial_or_foreign_native_receipts(self):
        for label, mutate, reason in (
            ('foreign checkout', lambda receipt: receipt.update(commit='c' * 40), 'commit differs'),
            ('foreign pins', lambda receipt: receipt.update(pin_manifest_sha256='c' * 64), 'manifest digest differs'),
            ('foreign editor', lambda receipt: receipt.update(engine_sha256='c' * 64), 'editor or seed differs'),
            ('foreign seed', lambda receipt: receipt.update(seed='0'), 'editor or seed differs'),
            ('lost run', lambda receipt: receipt['runs'].pop(), 'two matching fresh runs'),
            ('lost output', lambda receipt: receipt['runs'][1]['shards'][0].update(stdout=''), 'one completion marker'),
            ('failed shard', lambda receipt: receipt['runs'][0]['shards'][0].update(exit=1), 'failed or unbounded shard'),
        ):
            with self.subTest(label=label):
                self.write_native(['loss_ack', 'ownership'], mutate)
                self.reject(reason)

    def test_python_evidence_is_preserved_and_copied_receipt_is_verified(self):
        script = 'scripts/oracle/test_spectator_runtime.py'
        name = 'SpectatorTraceTests.test_completion'
        self.write_ledger(script + '::' + name)
        unit = self.root / 'unit'
        unit.mkdir()
        self.args.native = []
        self.args.python = [unit]
        (unit / 'launcher.log').write_text('completed\n', encoding='utf-8')
        receipt = {'format': 1, 'kind': 'python-unittest', 'passed': True, 'complete': True,
                   'commit': COMMIT, 'working_tree_dirty': False, 'pin_manifest_sha256': self.pins,
                   'script': script, 'source_sha256': coverage.fetch.digest(coverage.REPO / script),
                   'python_version': coverage.python_coverage.python_version(), 'python_sha256': coverage.fetch.digest(Path(sys.executable)),
                   'seed': 0, 'inventory': [name], 'verdicts': {name: 'passed'}}
        coverage_bundle.write_json(unit / 'python-unittest.json', receipt)
        with patch.object(coverage.python_coverage, 'registered_cases', return_value=[name]):
            coverage_bundle.produce(self.args)
        self.assertEqual((self.output / 'artifacts/python-1/launcher.log').read_bytes(), b'completed\n')
        self.assertEqual(coverage.load_json(self.output / 'bundle.json')['results'][0]['seed'], 0)

    def test_release_mode_rejects_pending_semantic_audit(self):
        self.args.release = True
        self.reject('incomplete semantic audit')
    def test_native_p2p_receipt_requires_both_complete_runs_and_preserved_addon(self):
        self.write_ledger(p2p.SCRIPT + '::desync')
        self.args.native = []
        evidence = self.root / 'native-p2p'
        evidence.mkdir()
        self.args.native_p2p = evidence
        addon = evidence / p2p.ADDON_NAME
        with zipfile.ZipFile(addon, 'w') as archive:
            for name in ('addons/fortress_native/fortress.gdextension', 'addons/fortress_native/libfortress_gdextension_experiment.so',
                         'addons/fortress_rollback/core/driver.gd'):
                archive.writestr(name, b'fixture')
        package_bytes = addon.read_bytes()
        receipt = {'format': 1, 'kind': p2p.KIND, 'passed': True, 'complete': True, 'commit': COMMIT,
                   'working_tree_dirty': False, 'pin_manifest_sha256': self.pins, 'engine': ENGINE, 'engine_sha256': self.engine_digest,
                   'addon_sha256': coverage.fetch.digest(addon), 'runs': [list(p2p.CASES), list(p2p.CASES)]}
        target = evidence / p2p.RECEIPT_NAME
        for damaged in ([], list(p2p.CASES[:-1]), [p2p.CASES[0], *p2p.CASES[:-1]], list(reversed(p2p.CASES))):
            with self.subTest(second_run=damaged):
                coverage_bundle.write_json(target, {**receipt, 'runs': [list(p2p.CASES), damaged]})
                self.reject('incomplete native P2P case inventory')
        coverage_bundle.write_json(target, receipt)
        addon.write_bytes(package_bytes + b'changed')
        self.reject('addon digest differs')
        for damaged in (b'tampered', b'X' + package_bytes[1:]):
            addon.write_bytes(damaged)
            coverage_bundle.write_json(target, {**receipt, 'addon_sha256': coverage.fetch.digest(addon)})
            self.reject('addon archive is missing or incomplete')
        addon.write_bytes(package_bytes)
        coverage_bundle.write_json(target, receipt)
        coverage_bundle.produce(self.args)
        self.assertEqual(addon.read_bytes(), (self.output / 'artifacts' / p2p.ADDON_NAME).read_bytes())


if __name__ == '__main__':
    unittest.main()
