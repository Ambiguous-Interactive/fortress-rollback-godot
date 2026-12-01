"""Value: ledger coverage claims certify executed evidence, never intent.

The verifier must pass one honestly produced bundle, and fail every hostile
shape issue #55 lists — forged test identities, a flipped audit-complete flag,
stale success JSON, partial completions, missing artifacts, unknown supported
behaviors, stale source revisions and ledger drift — for its specific reason.
"""
import hashlib
import io
import json
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import coverage
from inventory import scan


REVISION = 'c' * 40
EDITOR_BYTES = b'pinned editor fixture'
EDITOR_DIGEST = hashlib.sha256(EDITOR_BYTES).hexdigest()
SUITE = 'res://tests/unit/test_input_endpoint.gd'
IDENTITY = SUITE + '::loss_ack'


class CoverageVerifierTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.cache = Path(work.name)
        self.editor = self.cache / 'godot'
        self.editor.write_bytes(EDITOR_BYTES)
        self.editor.chmod(0o700)
        fingerprint = coverage.executable_fingerprint(self.editor)
        downloads = self.cache / 'downloads'
        downloads.mkdir()
        pinned_root = self.cache / 'fortress-test-pin'
        (pinned_root / 'src').mkdir(parents=True)
        (pinned_root / 'src' / 'queue.rs').write_text('pub fn queue() {}\n')
        (pinned_root / 'src' / 'idle.rs').write_text('pub fn idle() {}\n')
        archive = downloads / 'fortress.tar.gz'
        with tarfile.open(archive, 'w:gz') as bundle:
            bundle.add(pinned_root, arcname=pinned_root.name)
        self.pin = {'repository': 'https://github.com/example/fortress', 'revision': REVISION, 'root': pinned_root.name,
                    'archive': {'algorithm': 'sha256', 'digest': hashlib.sha256(archive.read_bytes()).hexdigest()}}
        self.pinned = scan(pinned_root, self.pin)
        manifest = patch.object(coverage.fetch, 'parse_manifest', return_value={'sources': {'fortress': self.pin}})
        cases = patch.object(coverage, 'registered_suite_cases', side_effect=lambda suites, *_: {
            suite: ['loss_ack', 'ownership'] for suite in suites})
        checkout = patch.object(coverage, 'checkout_commit', return_value=self.commit)
        editor = patch.object(coverage, 'pinned_editor', return_value=('4.3.stable.official.77dcf97d8', fingerprint))
        resolver = patch.object(coverage, 'resolve_engine', return_value=self.editor)
        manifest.start()
        cases.start()
        checkout.start()
        editor.start()
        resolver.start()
        self.addCleanup(manifest.stop)
        self.addCleanup(cases.stop)
        self.addCleanup(checkout.stop)
        self.addCleanup(editor.stop)
        self.addCleanup(resolver.stop)

    def test_checkout_change_invalidates_passed_receipt(self):
        artifact = self.receipt_bytes()
        with tempfile.TemporaryDirectory() as folder:
            ledger, bundle, artifacts = self.make_bundle(folder, results=[self.result(artifact_bytes=artifact)])
            with patch.object(coverage, 'checkout_commit', side_effect=[self.commit, ValueError('clean checkout required')]):
                with self.assertRaisesRegex(ValueError, 'clean checkout required'):
                    self.verify(ledger, bundle, artifacts)

    def test_checkout_identity_is_captured_before_reading_the_manifest(self):
        with (patch.object(coverage, 'checkout_commit', side_effect=ValueError('clean checkout required')),
              patch.object(coverage.fetch, 'parse_manifest') as parse):
            with self.assertRaisesRegex(ValueError, 'clean checkout required'):
                self.verify(None, None, None)
            parse.assert_not_called()

    @classmethod
    def setUpClass(cls):
        cls.commit = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=coverage.REPO, encoding='utf-8').strip()
        cls.pins_digest = hashlib.sha256(coverage.fetch.MANIFEST.read_bytes()).hexdigest()

    def receipt_bytes(self, case='loss_ack', **overrides):
        cases = [case] if isinstance(case, str) else case
        repeat = {'assertions': 1, 'failures': [], 'states': []}
        records = [{'suite': SUITE, 'case': name, 'category': 'unit', 'seed': '1234', 'runs': [repeat, repeat]} for name in cases]
        result = {'format': 1, 'complete': True, 'passed': True, 'count': len(records), 'errors': [], 'records': records}
        shard = {'exit': 0, 'command': ['godot'], 'stdout': 'FORTRESS_TEST_RESULT ' + json.dumps(result), 'result': result}
        run = {'shards': [shard], 'result': result}
        receipt = {'format': 1, 'passed': True, 'working_tree_dirty': False, 'commit': self.commit,
                   'pin_manifest_sha256': self.pins_digest, 'engine': '4.3.stable.official.77dcf97d8', 'seed': '1234',
                   'platform': 'Linux', 'machine': 'arm64', 'engine_sha256': EDITOR_DIGEST, 'runs': [run, run]}
        return json.dumps(dict(receipt, **overrides)).encode()

    def make_ledger(self, folder, decisions=None, audit_complete=False, drop_source=False):
        ledger = {
            'schema_version': 1,
            'semantic_audit_complete': audit_complete,
            'inventory': self.pinned,
            'decisions': decisions if decisions is not None else {
                'fortress:src/queue.rs': {'status': 'covered', 'applicability': 'supported',
                                          'port_test_ids': [IDENTITY]},
                'fortress:src/idle.rs': {'status': 'pending', 'applicability': 'unknown',
                                         'port_test_ids': []},
            },
        }
        if drop_source:
            ledger['inventory'] = {
                **self.pinned, 'files': {'src/queue.rs': self.pinned['files']['src/queue.rs']},
                'records': [record for record in self.pinned['records'] if record['path'] == 'src/queue.rs'],
            }
        path = Path(folder) / 'ledger.json'
        path.write_text(json.dumps(ledger), encoding='utf-8')
        return path

    def make_bundle(self, folder, results=None, revision=REVISION, ledger_digest=None,
                    run_id=None, audit_complete=False, ledger_decisions=None, drop_source=False):
        """Ledger + bundle + artifact store; the honest corpus by default."""
        ledger = self.make_ledger(folder, audit_complete=audit_complete, decisions=ledger_decisions, drop_source=drop_source)
        if results is None:
            results = [self.result()]
        bundle = {
            'schema_version': 1,
            'source_revision': revision,
            'ledger_sha256': ledger_digest or hashlib.sha256(ledger.read_bytes()).hexdigest(),
            'run_id': run_id or coverage.canonical_results_digest(results),
            'engine': '4.3.stable.official.77dcf97d8',
            'results': results,
        }
        bundle_path = Path(folder) / 'bundle.json'
        bundle_path.write_text(json.dumps(bundle), encoding='utf-8')
        artifacts = Path(folder) / 'artifacts'; artifacts.mkdir(exist_ok=True)
        artifact = artifacts / 'run-queue.json'
        artifact.write_bytes(self.receipt_bytes())
        return ledger, bundle_path, artifacts

    @staticmethod
    def result(**overrides):
        artifact = overrides.pop('artifact_bytes', None)
        entry = {
            'test_id': IDENTITY, 'suite': 'tests/unit/test_input_endpoint.gd',
            'status': 'passed', 'complete': True, 'engine': '4.3.stable.official.77dcf97d8',
            'seed': 1234, 'artifact': 'run-queue.json', 'artifact_sha256': 'stale',
        }
        if artifact is not None:
            entry['artifact_sha256'] = hashlib.sha256(artifact).hexdigest()
        entry.update(overrides)
        return entry

    def verify(self, ledger, bundle, artifacts):
        return coverage.verify(ledger, bundle, artifacts, cache=self.cache)

    def test_honest_bundle_verifies(self):
        artifact = self.receipt_bytes()
        with tempfile.TemporaryDirectory() as folder:
            ledger, bundle, artifacts = self.make_bundle(
                folder, results=[self.result(artifact_bytes=artifact)])
            verified, reasons, count = self.verify(ledger, bundle, artifacts)
            self.assertTrue(verified, reasons)
            self.assertEqual(reasons, [])
            self.assertEqual(count, 1)

    def test_native_receipt_requires_matching_editor_bytes(self):
        for editor_digest in (None, 'f' * 64):
            with self.subTest(editor_digest=editor_digest), tempfile.TemporaryDirectory() as folder:
                receipt = json.loads(self.receipt_bytes())
                if editor_digest is None:
                    del receipt['engine_sha256']
                else:
                    receipt['engine_sha256'] = editor_digest
                artifact = json.dumps(receipt).encode()
                ledger, bundle, artifacts = self.make_bundle(folder, results=[self.result(artifact_bytes=artifact)])
                (artifacts / 'run-queue.json').write_bytes(artifact)
                verified, reasons, count = self.verify(ledger, bundle, artifacts)
                self.assertFalse(verified, reasons)
                self.assertEqual(count, 0)
                self.assertTrue(any('native receipt editor digest differs' in reason for reason in reasons), reasons)

    def test_case_listing_rechecks_the_resolved_editor(self):
        artifact = self.receipt_bytes()
        with tempfile.TemporaryDirectory() as folder:
            ledger, bundle, artifacts = self.make_bundle(folder, results=[self.result(artifact_bytes=artifact)])

            def list_cases(_suites, editor, _version):
                self.assertEqual(editor, self.editor)
                candidate = self.editor.with_suffix('.replacement')
                candidate.write_bytes(EDITOR_BYTES)
                candidate.chmod(0o700)
                candidate.replace(self.editor)
                return {SUITE: ['loss_ack', 'ownership']}

            with (patch.object(coverage, 'registered_suite_cases', side_effect=list_cases),
                  self.assertRaisesRegex(ValueError, 'pinned editor changed during native case discovery')):
                self.verify(ledger, bundle, artifacts)

    def test_partial_native_receipt_cannot_certify(self):
        for change, mutate, expected in (
            ('lost run', lambda receipt: receipt['runs'].pop(), 'two matching fresh runs'),
            ('diverged repeat', lambda receipt: receipt['runs'][1]['result']['records'].clear(), 'two matching fresh runs'),
            ('lost marker', lambda receipt: receipt['runs'][1]['shards'][0].update(stdout=''), 'one completion marker'),
            ('wrong seed', lambda receipt: receipt['runs'][1]['shards'][0]['result']['records'][0].update(seed='0'), 'differs from its passing result'),
        ):
            with self.subTest(change=change), tempfile.TemporaryDirectory() as folder:
                receipt = json.loads(self.receipt_bytes())
                mutate(receipt)
                artifact = json.dumps(receipt).encode()
                ledger, bundle, artifacts = self.make_bundle(folder, results=[self.result(artifact_bytes=artifact)])
                (artifacts / 'run-queue.json').write_bytes(artifact)
                verified, reasons, count = self.verify(ledger, bundle, artifacts)
                self.assertFalse(verified, reasons)
                self.assertEqual(count, 0)
                self.assertTrue(any(expected in reason for reason in reasons), reasons)

    def test_native_receipt_requires_every_case_in_recorded_inventory(self):
        for cases, accepted in ((['loss_ack', 'ownership'], True), (['loss_ack'], False)):
            with self.subTest(cases=cases), tempfile.TemporaryDirectory() as folder:
                artifact = self.receipt_bytes(cases, case_inventory={SUITE: ['loss_ack', 'ownership']})
                ledger, bundle, artifacts = self.make_bundle(folder, results=[self.result(artifact_bytes=artifact)])
                (artifacts / 'run-queue.json').write_bytes(artifact)
                verified, reasons, count = self.verify(ledger, bundle, artifacts)
                self.assertEqual(verified, accepted, reasons)
                self.assertEqual(count, int(accepted))
                if not accepted:
                    self.assertTrue(any('differs from the recorded case inventory' in reason for reason in reasons), reasons)

    def test_suite_claim_requires_all_registered_cases_in_its_receipt(self):
        decisions = {'fortress:src/queue.rs': {'status': 'covered', 'applicability': 'supported', 'port_test_ids': [SUITE]}}
        for cases, expected in ((['loss_ack'], False), (['loss_ack', 'ownership'], True)):
            with self.subTest(cases=cases), tempfile.TemporaryDirectory() as folder:
                artifact = self.receipt_bytes(cases)
                ledger, bundle, artifacts = self.make_bundle(
                    folder, results=[self.result(test_id=SUITE, artifact_bytes=artifact)], ledger_decisions=decisions)
                (artifacts / 'run-queue.json').write_bytes(artifact)
                verified, reasons, count = self.verify(ledger, bundle, artifacts)
                self.assertEqual(verified, expected, reasons)
                self.assertEqual(count, int(expected))
                if not expected:
                    self.assertTrue(any('ownership' in reason for reason in reasons), reasons)

    def test_supported_scope_requires_source_and_execution_evidence(self):
        family = 'fortress:src/queue.rs'
        scope = {
            'status': 'covered', 'applicability': 'supported', 'port_test_ids': [IDENTITY],
            'rationale': 'The queue operation covers the pinned function.',
            'review': {'revision': REVISION, 'reviewer': 'test', 'evidence': 'queue case'},
            'source_sha256': self.pinned['files']['src/queue.rs'], 'source_markers': [1],
        }
        for change, flags, marker, alias, diagnostic in (
            ({}, {}, None, False, None),
            ({}, {'drop_source': True}, None, False, 'Ledger differs from the pinned inventory'),
            ({}, {'audit_complete': True}, None, False, 'Unreviewed behavior blocks release'),
            ({}, {}, True, False, 'Ledger differs from the pinned inventory'),
            ({}, {}, 1.0, False, 'Ledger differs from the pinned inventory'),
            ({}, {}, None, 'queue', 'conflicts with a source family decision'),
            ({}, {}, None, 'unreviewed', 'is absent from the discovered source families'),
            ({'source_sha256': '0' * 64}, {}, None, False, 'scope source hash differs'),
            ({'source_markers': [2]}, {}, None, False, 'scope source markers are absent'),
            ({'review': scope['review'] | {'revision': 'f' * 40}}, {}, None, False, 'Missing reviewed applicability evidence'),
            ({'port_test_ids': []}, {}, None, False, 'Supported behavior lacks mapped port tests'),
            ({'port_test_ids': [SUITE + '::ownership']}, {}, None, False, 'was not executed and passed in the native receipt'),
            ({'port_test_ids': [IDENTITY, SUITE + '::ownership']}, {}, None, False, 'no executed result for'),
        ):
            with self.subTest(change=change, flags=flags, marker=marker, alias=alias), tempfile.TemporaryDirectory() as folder:
                decisions = {family: {'status': 'pending', 'applicability': 'unknown', 'port_test_ids': [],
                                      'scopes': {'queue': scope | change}}}
                if alias:
                    decisions[family + '::' + alias] = {'status': 'covered', 'applicability': 'supported',
                                                      'port_test_ids': [IDENTITY]}
                identity = (scope | change)['port_test_ids'] or [IDENTITY]
                result = self.result(test_id=identity[0], artifact_bytes=self.receipt_bytes())
                ledger, bundle, artifacts = self.make_bundle(folder, results=[result], ledger_decisions=decisions, **flags)
                if marker is not None:
                    changed = coverage.load_json(ledger)
                    family_record = next(record for record in changed['inventory']['records'] if record['id'] == family)
                    family_record['markers'][0][1] = marker
                    ledger.write_text(json.dumps(changed), encoding='utf-8')
                    result_bundle = coverage.load_json(bundle)
                    result_bundle['ledger_sha256'] = coverage.digest_bytes(ledger.read_bytes())
                    bundle.write_text(json.dumps(result_bundle), encoding='utf-8')
                verified, reasons, count = self.verify(ledger, bundle, artifacts)
                if diagnostic is None:
                    self.assertTrue(verified, reasons)
                    self.assertEqual(count, 1)
                else:
                    self.assertFalse(verified)
                    self.assertTrue(any(diagnostic in reason for reason in reasons), reasons)
                    if alias == 'queue' or marker is not None or 'source_sha256' in change or 'source_markers' in change:
                        self.assertEqual(count, 0)
                    if alias == 'unreviewed':
                        self.assertEqual(count, 1)

    def test_duplicate_keys_cannot_change_a_receipt_verdict(self):
        artifact = self.receipt_bytes().replace(b'"passed": true', b'"passed": false, "passed": true', 1)
        with tempfile.TemporaryDirectory() as folder:
            ledger, bundle, artifacts = self.make_bundle(folder, results=[self.result(artifact_bytes=artifact)])
            (artifacts / 'run-queue.json').write_bytes(artifact)
            verified, reasons, _ = self.verify(ledger, bundle, artifacts)
            self.assertFalse(verified)
            self.assertTrue(any('duplicate JSON key: passed' in reason for reason in reasons), reasons)

    def test_python_unit_suite_and_case_require_the_reported_verdict(self):
        script = 'scripts/oracle/test_spectator_runtime.py'
        case = 'SpectatorRuntimeTests.test_complete_bundle_inventory'
        skipped = 'SpectatorRuntimeTests.test_malformed_observations_rejected'
        source_digest = hashlib.sha256((coverage.REPO / script).read_bytes()).hexdigest()
        discovery = coverage.python_coverage.registered_cases(script, coverage.REPO)
        passed = dict.fromkeys(discovery, 'passed')
        receipt = {'format': 1, 'kind': 'python-unittest', 'passed': True, 'complete': True,
                   'commit': self.commit, 'working_tree_dirty': False, 'pin_manifest_sha256': self.pins_digest,
                   'python_version': coverage.python_coverage.python_version(),
                   'python_sha256': hashlib.sha256(Path(sys.executable).read_bytes()).hexdigest(),
                   'script': script, 'source_sha256': source_digest, 'seed': 0,
                   'inventory': discovery, 'verdicts': {**passed, skipped: 'skipped'}}
        for identity, changes, diagnostic in (
            (script + '::' + case, {}, None),
            (script + '::' + skipped, {}, 'was not passed in the Python receipt'),
            (script, {}, 'did not pass every discovered case'),
            (script, {'verdicts': passed}, None),
            (script + '::' + case, {'inventory': [case, case]}, 'Python test inventory is incomplete'),
            (script, {'inventory': [case], 'verdicts': {case: 'passed'}}, 'inventory differs from registered unittest cases'),
            (script + '::invented', {'inventory': ['invented'], 'verdicts': {'invented': 'passed'}}, 'inventory differs from registered'),
            (script + '::' + case, {'source_sha256': 'a' * 64}, 'Python receipt source digest differs'),
        ):
            with self.subTest(identity=identity, changes=changes), tempfile.TemporaryDirectory() as folder:
                artifact = json.dumps(dict(receipt, **changes)).encode()
                decisions = {'fortress:src/queue.rs': {'status': 'covered', 'applicability': 'supported',
                                                       'port_test_ids': [identity]}}
                result = self.result(test_id=identity, suite=script, artifact_bytes=artifact, seed=0)
                ledger, bundle, artifacts = self.make_bundle(folder, results=[result], ledger_decisions=decisions)
                (artifacts / result['artifact']).write_bytes(artifact)
                verified, reasons, count = self.verify(ledger, bundle, artifacts)
                if diagnostic is None:
                    self.assertEqual((True, [], 1), (verified, reasons, count))
                else:
                    self.assertFalse(verified)
                    self.assertTrue(any(diagnostic in reason for reason in reasons), reasons)

    def test_spectator_model_receipt_requires_the_actual_runtime_comparisons(self):
        with patch.object(sys, 'path', [str(coverage.REPO / 'scripts/oracle'), *sys.path]):
            import spectator_coverage as spectator
        engine = '4.3.stable.official.77dcf97d8'
        manifest = {'sources': {'fortress': {'revision': REVISION}},
                    'artifacts': {spectator.ARTIFACT: {'repository_path': 'test-tlc.jar', 'digest': 'a' * 64}}}
        pinned = {spectator.SPEC.as_posix(): 'b' * 64, spectator.CONFIG.as_posix(): 'c' * 64, spectator.SPECTATOR_SOURCE: 'd' * 64}
        sources = {'test-tlc.jar': 'a' * 64}
        accepted = {'passed': True, 'returncode': 0, 'model_sha256': 'b' * 64, 'trace_sha256': 'e' * 64,
                    'config_sha256': 'f' * 64, 'log_sha256': '6' * 64}
        rejected = dict(accepted, returncode=1)
        traces = [{'capacity': capacity, 'speed': speed, 'aligned': accepted, **(
            {'preplay_divergence': dict(rejected, difference={}), 'hidden_startup': rejected, 'full_ring': {}} if preplay else
            {'positive': accepted, 'illegal_advance': dict(rejected, observation_index=3, deadlock_cursor=5)} if speed == 1 else {}
        )} for preplay in (True, False) for capacity in (2, 3) for speed in (1, 2)]
        runtime = {'complete': True, 'repetitions': 2, 'engine_version': engine, 'engine_sha256': 'e' * 64,
                   'pinned_runtime_sha256': 'd' * 64, 'traces': traces,
                   **{key: {'complete': True, 'repetitions': 2} for key in spectator.OBSERVERS}}
        receipt = {'upstream_revision': REVISION, 'source_sha256': sources, 'runtime': runtime,
                   'formal': {'complete': True, 'java_version': 'verified Java',
                              'spec': spectator.SPEC.as_posix(), 'config': spectator.CONFIG.as_posix(), 'required_invariants': spectator.REQUIRED_INVARIANTS,
                              'spec_sha256': 'b' * 64, 'config_sha256': 'c' * 64, 'TLC_sha256': 'a' * 64, 'mutant_sha256': '4' * 64,
                              'pinned': {}, 'mutant': {}}}

        missing_trace_digest = {name: value for name, value in accepted.items() if name != 'trace_sha256'}
        for changes, diagnostic in (
            ({'upstream_revision': 'e' * 40}, 'upstream revision differs'),
            ({'source_sha256': {}}, 'source inventory differs'),
            ({'formal': {'complete': True}}, 'formal model differs from the pin'),
            ({'runtime': None}, 'did not complete the Godot runtime projection'),
            ({'runtime': dict(runtime, repetitions=2.0)}, 'did not complete the Godot runtime projection'),
            ({'runtime': dict(runtime, engine_version='4.7.2.stable.official')}, 'Godot version differs'),
            ({'runtime': dict(runtime, roster={'complete': False})}, 'incomplete runtime comparisons'),
            ({'runtime': dict(runtime, host_loss=None)}, 'incomplete runtime comparisons'),
            ({'runtime': dict(runtime, traces=traces[:-1])}, 'incomplete runtime trace inventory'),
            ({'runtime': dict(runtime, traces=[dict(traces[0], speed=True)] + traces[1:])}, 'incomplete runtime trace inventory'),
            ({'runtime': dict(runtime, traces=[dict(traces[0], hidden_startup=None)] + traces[1:])}, 'lacks the completed hidden_startup check'),
            ({'runtime': dict(runtime, traces=[dict(traces[0], aligned=missing_trace_digest)] + traces[1:])}, 'lacks the completed aligned check'),
            ({'runtime': runtime}, 'incomplete Godot and Rust observations'),
        ):
            with self.subTest(changes=changes), patch.object(spectator, 'source_inventory', return_value=sources):
                failure = spectator.receipt_error(dict(receipt, **changes), coverage.REPO, manifest, pinned, 'godot', engine, self.cache, self.cache / 'missing-runtime')
                self.assertIn(diagnostic, failure)

    def test_scoped_coverage_rejects_a_ledger_and_result_for_the_same_stale_pin(self):
        artifact = self.receipt_bytes()
        with tempfile.TemporaryDirectory() as folder:
            ledger, bundle, artifacts = self.make_bundle(folder, results=[self.result(artifact_bytes=artifact)])
            old_pin = {'revision': 'e' * 40}
            with patch.object(coverage.fetch, 'parse_manifest', return_value={'sources': {'fortress': old_pin}}):
                verified, reasons, _ = self.verify(ledger, bundle, artifacts)
            self.assertFalse(verified)
            self.assertIn('parity ledger source revision differs from the checkout pin manifest', reasons)

    def test_editor_replacement_with_same_bytes_fails_qualification(self):
        with patch.object(sys, 'path', [str(coverage.REPO / 'scripts/oracle'), *sys.path]):
            import replay_launch
            from launch import executable_fingerprint

        engine = self.cache / 'godot'
        engine.write_bytes(b'same Godot bytes')
        engine.chmod(0o700)

        def replace_after_probe(*_args, **_kwargs):
            replacement = engine.with_suffix('.replacement')
            replacement.write_bytes(engine.read_bytes())
            replacement.replace(engine)
            return '4.3.stable.official'

        with (patch.object(replay_launch, 'verified_engine', return_value=('4.3', executable_fingerprint(engine))),
              patch.object(replay_launch.subprocess, 'check_output', side_effect=replace_after_probe),
              self.assertRaisesRegex(ValueError, 'verifier engine changed')):
            replay_launch.pinned_editor(engine, {}, self.cache)

    def test_python_worker_runs_actual_registered_cases(self):
        scratch = coverage.REPO / '.cache/scratch'
        scratch.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=scratch) as folder:
            observation = Path(folder) / 'observed.json'
            module = coverage.REPO / 'scripts/reference/python_coverage.py'
            command = [sys.executable, '-B', str(module), '--worker', 'scripts/oracle/test_spectator_runtime.py', str(observation)]
            result = subprocess.run(command, cwd=coverage.REPO, capture_output=True, text=True, encoding='utf-8', timeout=30)
            self.assertEqual(result.returncode, 0, result.stderr)
            report = json.loads(observation.read_text())
            name = 'SpectatorRuntimeTests.test_complete_bundle_inventory'
            self.assertIn(name, report['inventory'])
            self.assertEqual(report['verdicts'][name], 'passed')
            self.assertEqual(set(report['inventory']), set(report['verdicts']))

    def test_reviewed_release_decisions_bind_to_the_pinned_revision(self):
        artifact = self.receipt_bytes()
        review = {'reviewer': 'reviewer', 'evidence': 'audit.md', 'revision': REVISION}
        decisions = {
            'fortress:src/queue.rs': {'status': 'covered', 'applicability': 'supported',
                                      'port_test_ids': [IDENTITY], 'rationale': 'Keep queue ordering.', 'review': review},
            'fortress:src/idle.rs': {'status': 'not-applicable', 'applicability': 'excluded',
                                     'port_test_ids': [], 'rationale': 'Cargo-only publication metadata.', 'review': review},
        }
        with tempfile.TemporaryDirectory() as folder:
            options = {'results': [self.result(artifact_bytes=artifact)], 'audit_complete': True, 'ledger_decisions': decisions}
            ledger, bundle, artifacts = self.make_bundle(folder, **options)
            self.assertEqual((True, [], 1), self.verify(ledger, bundle, artifacts))

            decisions['fortress:src/idle.rs']['review'] = dict(review, revision='d' * 40)
            ledger, bundle, artifacts = self.make_bundle(folder, **options)
            verified, reasons, _ = self.verify(ledger, bundle, artifacts)
            self.assertFalse(verified)
            self.assertIn('Missing reviewed applicability evidence for the pinned revision: fortress:src/idle.rs', reasons)

    def test_audit_complete_cannot_remove_a_source_and_its_decision(self):
        artifact = self.receipt_bytes()
        review = {'reviewer': 'reviewer', 'evidence': 'audit.md', 'revision': REVISION}
        decisions = {'fortress:src/queue.rs': {'status': 'covered', 'applicability': 'supported',
                      'port_test_ids': [IDENTITY], 'rationale': 'Keep queue ordering.', 'review': review}}
        with tempfile.TemporaryDirectory() as folder:
            ledger, bundle, artifacts = self.make_bundle(
                folder, results=[self.result(artifact_bytes=artifact)], audit_complete=True, ledger_decisions=decisions, drop_source=True)
            verified, reasons, _ = self.verify(ledger, bundle, artifacts)
            self.assertFalse(verified)
            self.assertTrue(any('differs from the pinned inventory' in reason for reason in reasons), reasons)
            self.assertIn('Decision identities differ from discovered source families', reasons)

    def test_release_inventory_refuses_unverified_archive_bytes(self):
        archive = self.cache / 'downloads' / 'fortress.tar.gz'
        archive.write_bytes(archive.read_bytes() + b'changed')
        with self.assertRaisesRegex(ValueError, 'archive digest differs from the checkout pin'):
            coverage.pinned_inventory(self.cache, self.pin)

    def test_pinned_inventory_reads_archive_without_extractall(self):
        def early_python_extractall(_archive, _destination):
            self.fail('release inventory must support a tarfile without extraction filters')

        with patch.object(tarfile.TarFile, 'extractall', early_python_extractall):
            self.assertEqual(coverage.pinned_inventory(self.cache, self.pin), self.pinned)

    def test_inventory_archive_refuses_non_file_entries(self):
        contents = io.BytesIO()
        with tarfile.open(fileobj=contents, mode='w') as archive:
            member = tarfile.TarInfo('pinned/src/alias.rs')
            member.type = tarfile.SYMTYPE
            member.linkname = 'source.rs'
            archive.addfile(member)
        contents.seek(0)
        with tarfile.open(fileobj=contents) as archive:
            with self.assertRaisesRegex(ValueError, 'Unsupported or duplicate Fortress source archive member'):
                list(coverage.archive_contents(archive, 'pinned'))

    def test_inventory_archive_refuses_file_directory_conflicts(self):
        for name, entry_type in (('pinned/src', tarfile.DIRTYPE), ('pinned/src/queue.rs', tarfile.REGTYPE)):
            with self.subTest(name=name, entry_type=entry_type):
                contents = io.BytesIO()
                with tarfile.open(fileobj=contents, mode='w') as archive:
                    archive.addfile(tarfile.TarInfo('pinned/src'), io.BytesIO())
                    member = tarfile.TarInfo(name)
                    member.type = entry_type
                    archive.addfile(member, io.BytesIO())
                contents.seek(0)
                with tarfile.open(fileobj=contents) as archive:
                    with self.assertRaisesRegex(ValueError, 'duplicate Fortress source archive member|has a file parent'):
                        list(coverage.archive_contents(archive, 'pinned'))

    def test_matching_bundle_cannot_certify_a_nonexistent_case_or_non_test_file(self):
        artifact = self.receipt_bytes()
        for identity in (SUITE + '::nonexistent', 'res://docs/reference/README.md'):
            with self.subTest(identity=identity), tempfile.TemporaryDirectory() as folder:
                decisions = {'fortress:src/queue.rs': {'status': 'covered', 'applicability': 'supported', 'port_test_ids': [identity]}}
                ledger, bundle, artifacts = self.make_bundle(
                    folder, results=[self.result(artifact_bytes=artifact, test_id=identity)], ledger_decisions=decisions)
                verified, reasons, _ = self.verify(ledger, bundle, artifacts)
                self.assertFalse(verified)
                self.assertTrue(any('repository test suite' in reason for reason in reasons), reasons)

    def test_registered_case_requires_matching_executed_receipt(self):
        identity = IDENTITY
        artifact = self.receipt_bytes(case='ownership')
        decisions = {'fortress:src/queue.rs': {'status': 'covered', 'applicability': 'supported', 'port_test_ids': [identity]}}
        with tempfile.TemporaryDirectory() as folder:
            ledger, bundle, artifacts = self.make_bundle(
                folder, results=[self.result(artifact_bytes=artifact, test_id=identity)], ledger_decisions=decisions)
            (artifacts / 'run-queue.json').write_bytes(artifact)
            verified, reasons, _ = self.verify(ledger, bundle, artifacts)
            self.assertFalse(verified)
            self.assertTrue(any('not executed and passed in the native receipt' in reason for reason in reasons), reasons)

    def test_stale_or_mismatched_native_receipt_cannot_bind_a_case(self):
        for overrides, expected in (
            ({'commit': '0' * 40}, 'bundle commit differs'),
            ({'seed': '5678'}, 'native receipt engine or seed differs'),
            ({'passed': False}, 'bundle did not pass'),
        ):
            with self.subTest(overrides=overrides), tempfile.TemporaryDirectory() as folder:
                artifact = self.receipt_bytes(**overrides)
                ledger, bundle, artifacts = self.make_bundle(folder, results=[self.result(artifact_bytes=artifact)])
                (artifacts / 'run-queue.json').write_bytes(artifact)
                verified, reasons, _ = self.verify(ledger, bundle, artifacts)
                self.assertFalse(verified)
                self.assertTrue(any(expected in reason for reason in reasons), reasons)

    def test_empty_pending_ledger_has_no_coverage_verdict(self):
        with tempfile.TemporaryDirectory() as folder:
            ledger, bundle, artifacts = self.make_bundle(
                folder, results=[],
                ledger_decisions={'fortress:src/queue.rs': {'status': 'pending', 'applicability': 'unknown',
                                                            'port_test_ids': []}})
            self.assertEqual((False, ['ledger has no supported coverage claims'], 0), self.verify(ledger, bundle, artifacts))

    def test_pending_supported_decision_needs_a_test_mapping(self):
        with tempfile.TemporaryDirectory() as folder:
            ledger, bundle, artifacts = self.make_bundle(
                folder, results=[],
                ledger_decisions={'fortress:src/queue.rs': {'status': 'pending', 'applicability': 'supported',
                                                            'port_test_ids': []}})
            verified, reasons, _ = self.verify(ledger, bundle, artifacts)
            self.assertFalse(verified)
            self.assertTrue(any('without applicable port-test identities' in line for line in reasons), reasons)

    def test_audit_complete_rejects_pending_behavior_beside_passing_claim(self):
        artifact = self.receipt_bytes()
        with tempfile.TemporaryDirectory() as folder:
            ledger, bundle, artifacts = self.make_bundle(
                folder, results=[self.result(artifact_bytes=artifact)], audit_complete=True)
            verified, reasons, _ = self.verify(ledger, bundle, artifacts)
            self.assertFalse(verified)
            self.assertIn('Unreviewed behavior blocks release: fortress:src/idle.rs', reasons)

    def test_release_accepts_complete_review_and_execution(self):
        artifact = self.receipt_bytes()
        assessment = {'rationale': 'Reviewed the pinned Rust obligation.',
                      'review': {'revision': REVISION, 'reviewer': 'test', 'evidence': 'Pinned source audit'}}
        decisions = {
            'fortress:src/queue.rs': assessment | {'status': 'covered', 'applicability': 'supported', 'port_test_ids': [IDENTITY]},
            'fortress:src/idle.rs': assessment | {'status': 'not-applicable', 'applicability': 'excluded', 'port_test_ids': []},
        }
        with tempfile.TemporaryDirectory() as folder:
            ledger, bundle, artifacts = self.make_bundle(
                folder, results=[self.result(artifact_bytes=artifact)], audit_complete=True, ledger_decisions=decisions)
            self.assertEqual(coverage.verify(ledger, bundle, artifacts, cache=self.cache, release=True), (True, [], 1))

    def test_release_requires_at_least_one_executed_coverage_claim(self):
        excluded = {'status': 'not-applicable', 'applicability': 'excluded', 'port_test_ids': [],
                    'rationale': 'Reviewed outside the supported scope.',
                    'review': {'revision': REVISION, 'reviewer': 'test', 'evidence': 'Pinned source audit'}}
        with tempfile.TemporaryDirectory() as folder:
            decisions = {'fortress:src/queue.rs': excluded, 'fortress:src/idle.rs': excluded}
            ledger, bundle, artifacts = self.make_bundle(folder, results=[], audit_complete=True, ledger_decisions=decisions)
            verified, reasons, _ = self.verify(ledger, bundle, artifacts)
            self.assertFalse(verified)
            self.assertIn('ledger has no supported coverage claims', reasons)

    # Data-driven mutation table over issue #55's hostile shapes: each row
    # mutates exactly one evidence property and must fail for its own reason.
    def test_hostile_shapes_fail_for_their_specific_reason(self):
        artifact = self.receipt_bytes()
        cases = [
            ('forged_test_id', {'results': [self.result(artifact_bytes=artifact, test_id='res://tests/unit/absent_suite.gd')]},
             'no executed result'),
            ('shared_forged_identity',
             {'results': [self.result(artifact_bytes=artifact, test_id='res://tests/unit/absent_suite.gd')],
              'ledger_decisions': {'fortress:src/queue.rs': {'status': 'covered', 'applicability': 'supported',
                                                             'port_test_ids': ['res://tests/unit/absent_suite.gd']}}},
             'names a missing repository file'),
            ('failed_result', {'results': [self.result(artifact_bytes=artifact, status='failed')]},
             'never completed with a passing result'),
            ('partial_completion', {'results': [self.result(artifact_bytes=artifact, complete=False)]},
             'never completed with a passing result'),
            ('wrong_engine', {'results': [self.result(artifact_bytes=artifact, engine='4.7.2.stable')]},
             'gate declares'),
            ('missing_seed', {'results': [self.result(artifact_bytes=artifact, seed=None)]},
             'lacks seed evidence'),
            ('missing_artifact', {'results': [self.result(artifact='gone.json',
                                                          artifact_sha256=hashlib.sha256(b'x').hexdigest())]},
             'cites missing artifact'),
            ('stale_revision', {'revision': 'd' * 40}, 'ledger pins'),
            ('ledger_drift', {'ledger_digest': '0' * 64}, 'different parity ledger'),
            ('tampered_run_id', {'run_id': '0' * 64}, 'run identity does not match'),
            ('covered_without_applicability',
             {'ledger_decisions': {'fortress:src/queue.rs': {'status': 'covered', 'applicability': 'unknown',
                                                             'port_test_ids': ['queue_rolls_back']}}},
             'without applicable port-test identities'),
            ('malformed_identities',
             {'ledger_decisions': {'fortress:src/queue.rs': {'status': 'covered', 'applicability': 'supported',
                                                             'port_test_ids': 'queue_rolls_back'}}},
             'without applicable port-test identities'),
            ('artifact_path_traversal',
             {'results': [self.result(artifact='../outside.json',
                                      artifact_sha256=hashlib.sha256(b'outside').hexdigest())]},
             'lacks artifact evidence'),
            ('conflicting_results',
             {'results': [self.result(artifact_bytes=artifact, status='failed', complete=True),
                          self.result(artifact_bytes=artifact)]},
             'conflicting results'),
            ('flipped_audit_flag',
             {'audit_complete': True,
              'ledger_decisions': {'fortress:src/idle.rs': {'status': 'pending', 'applicability': 'unknown',
                                                            'port_test_ids': []}}},
             'entirely pending ledger'),
            ('audit_flag_missing_coverage', {'audit_complete': True}, 'unverified coverage'),
        ]
        for name, options, reason in cases:
            with self.subTest(shape=name):
                with tempfile.TemporaryDirectory() as folder:
                    ledger, bundle, artifacts = self.make_bundle(folder, **options)
                    verified, reasons, _ = self.verify(ledger, bundle, artifacts)
                    self.assertFalse(verified, name)
                    self.assertTrue(any(reason in line for line in reasons),
                                    f'{name}: {reasons}')

    def test_audit_flag_with_results_outside_the_supported_set(self):
        artifact = self.receipt_bytes()
        results = [self.result(artifact_bytes=artifact),
                   self.result(test_id='res://tests/unit/absent_suite.gd', artifact='none.json')]
        with tempfile.TemporaryDirectory() as folder:
            ledger, bundle, artifacts = self.make_bundle(
                folder, results=results, audit_complete=True,
                ledger_decisions={'fortress:src/queue.rs': {'status': 'covered', 'applicability': 'supported',
                                                            'port_test_ids': [IDENTITY]},
                                  'fortress:src/idle.rs': {'status': 'covered', 'applicability': 'supported',
                                                           'port_test_ids': ['res://tests/unit/test_session.gd']}})
            verified, reasons, _ = self.verify(ledger, bundle, artifacts)
            self.assertFalse(verified)
            self.assertTrue(any('outside the supported set' in line for line in reasons), reasons)
            self.assertTrue(any('test_session.gd' in line for line in reasons), reasons)

    def test_artifact_digest_drift_fails(self):
        with tempfile.TemporaryDirectory() as folder:
            real = self.receipt_bytes()
            results = [self.result(artifact_bytes=real, artifact_sha256=hashlib.sha256(b'other').hexdigest())]
            ledger, bundle, artifacts = self.make_bundle(folder, results=results)
            verified, reasons, _ = self.verify(ledger, bundle, artifacts)
            self.assertFalse(verified)
            self.assertTrue(any('digest drift' in line for line in reasons), reasons)

    def test_tooling_failures(self):
        with tempfile.TemporaryDirectory() as folder:
            ledger, bundle, artifacts = self.make_bundle(folder)
            for mutate, message in (
                (lambda path: path.write_text('{"schema_version": 2}', encoding='utf-8'), 'schema'),
                (lambda path: path.write_text('{"schema_version": 1}', encoding='utf-8'), 'run identity'),
                (lambda path: path.write_text('{"schema_version": 1, "run_id": "r", "results": ["x"]}',
                                              encoding='utf-8'), 'not an object'),
            ):
                original = bundle.read_text(encoding='utf-8')
                mutate(bundle)
                with self.assertRaises(ValueError, msg=message):
                    self.verify(ledger, bundle, artifacts)
                bundle.write_text(original, encoding='utf-8')
            # A missing evidence directory is an input failure, never a verdict.
            with self.assertRaises(ValueError):
                self.verify(ledger, bundle, Path(folder) / 'absent-artifacts')

    def test_malformed_covered_decision_without_identities_fails_closed(self):
        with tempfile.TemporaryDirectory() as folder:
            ledger, bundle, artifacts = self.make_bundle(
                folder, ledger_decisions={'fortress:src/queue.rs': {'status': 'covered',
                                                                    'applicability': 'supported',
                                                                    'port_test_ids': []}})
            verified, reasons, _ = self.verify(ledger, bundle, artifacts)
            self.assertFalse(verified)
            self.assertTrue(any('without applicable port-test identities' in line for line in reasons), reasons)

    def test_main_exit_codes(self):
        artifact = self.receipt_bytes()
        with tempfile.TemporaryDirectory() as folder:
            ledger, bundle, artifacts = self.make_bundle(
                folder, results=[self.result(artifact_bytes=artifact)])
            self.assertEqual(coverage.main_with_args(['--ledger', str(ledger), '--bundle', str(bundle),
                                                      '--artifacts', str(artifacts)]), 0)
            self.assertEqual(coverage.main_with_args(['--ledger', str(ledger), '--bundle', str(bundle),
                                                      '--artifacts', str(artifacts), '--release']), 1)
            # Verification failure is exit 1; a missing evidence directory is a
            # tooling error and stays exit 2.
            stale = Path(folder) / 'stale.json'
            stale.write_text(bundle.read_text(encoding='utf-8').replace('"seed": 1234', '"seed": "late"'),
                             encoding='utf-8')
            self.assertEqual(coverage.main_with_args(['--ledger', str(ledger), '--bundle', str(stale),
                                                      '--artifacts', str(artifacts)]), 1)
            self.assertEqual(coverage.main_with_args(['--ledger', str(ledger), '--bundle', str(bundle),
                                                      '--artifacts', str(Path(folder) / 'absent')]), 2)
            self.assertEqual(coverage.main_with_args(['--ledger', str(ledger), '--bundle',
                                                      str(Path(folder) / 'absent.json'),
                                                      '--artifacts', str(artifacts)]), 2)


if __name__ == '__main__':
    unittest.main()
