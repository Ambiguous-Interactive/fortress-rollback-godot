"""Full-roster replay acceptance must survive accidental corpus reductions."""
from contextlib import ExitStack
import copy
import json
from pathlib import Path
import re
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch
from zipfile import ZipFile

import replay_launch as replay


class ReplayAcceptanceTest(unittest.TestCase):
    # Value: protects=source-bound acceptance cannot silently shrink; fails_when=missing workload earns green;
    # why_new=exact trace comparison alone trusts a reduced generated corpus; seam=none
    def test_missing_or_duplicate_workload_cannot_qualify(self):
        observed = self.observed()
        self.assertEqual(len(replay.acceptance_evidence(observed)), 21)
        for runtime, suffix in [('rust', ''), ('godot', ''), ('godot', '-expert'), ('godot', '-v4'), ('godot', '-v4-expert')]:
            for duplicate in (False, True):
                with self.subTest(runtime=runtime, suffix=suffix, duplicate=duplicate):
                    changed = copy.deepcopy(observed)
                    cases = changed[runtime]['cases']
                    case = next(case for case in cases if case['name'] == '5p-64-sparse' + suffix)
                    if duplicate:
                        cases.append(copy.deepcopy(case))
                    else:
                        cases.remove(case)
                    # A regenerated expectation can agree exactly with the reduced corpus.
                    replay.compare(changed, copy.deepcopy(changed))
                    with self.assertRaisesRegex(ValueError, 'missing or duplicate acceptance workload'):
                        replay.acceptance_evidence(changed)

    # Value: protects=all player slots and interior failure execute; fails_when=shortened or incomplete trace qualifies;
    # why_new=workload labels alone cannot establish execution; seam=none
    def test_incomplete_execution_cannot_qualify(self):
        observed = self.observed()
        for runtime, suffix in [('rust', ''), ('godot', ''), ('godot', '-expert'), ('godot', '-v4'), ('godot', '-v4-expert')]:
            for fault in ('frame', 'player', 'mismatch'):
                with self.subTest(runtime=runtime, suffix=suffix, fault=fault):
                    changed = copy.deepcopy(observed)
                    case = next(case for case in changed[runtime]['cases'] if case['name'] == '5p-64-middle-mismatch' + suffix)
                    if fault == 'frame':
                        case['records'].remove(next(record for record in case['records'] if record['kind'] == 'advance'))
                    elif fault == 'player':
                        next(record for record in case['records'] if record['kind'] == 'advance')['inputs'].pop(2)
                    elif runtime == 'rust':
                        case['events'] = []
                    else:
                        case['failure_frame'] = 33
                    diagnostic = 'incomplete player/frame workload' if fault != 'mismatch' else (
                        'missing interior event' if runtime == 'rust' else 'missing interior stop')
                    with self.assertRaisesRegex(ValueError, diagnostic):
                        replay.acceptance_evidence(changed)

    # Value: protects=validation and checksum gaps actually execute; fails_when=disabled or dense validation qualifies;
    # why_new=generated traces can agree with a weakened corpus; seam=none
    def test_weakened_sparse_corpus_cannot_qualify(self):
        for fault in ('disabled', 'dense', 'checked-before-mismatch'):
            with self.subTest(fault=fault):
                cases = replay.corpus()
                for case in cases:
                    mode = 'middle-mismatch' if fault == 'checked-before-mismatch' else 'sparse'
                    if not case['name'].endswith('-64-' + mode):
                        continue
                    if fault == 'disabled':
                        case['validate'] = False
                    else:
                        complete = replay.expected(dict(case, validate=False), True)
                        initial = replay.state_bytes((0, case['seed'], case['seed'], 0)).hex()
                        saved = [initial] + [record['bytes'] for record in complete['records'][:-1]]
                        for frame in range(64):
                            if case['checksums'][frame] is None and (fault == 'dense' or frame == 31):
                                case['checksums'][frame] = saved[frame]
                changed = self.observed(cases)
                replay.compare(changed, copy.deepcopy(changed))
                self.assertEqual(len(replay.controls(changed['rust'], changed['rust'])) +
                                 len(replay.expert_controls(changed['godot'], changed['godot'])), 21)
                with self.assertRaisesRegex(ValueError, 'incorrect save frame inventory'):
                    replay.acceptance_evidence(changed)

    # Value: protects=exact sparse SAVE frames and unchecked predecessor; fails_when=missing, extra or reordered work qualifies;
    # why_new=counts and mismatch markers cannot prove request coverage; seam=none
    def test_request_inventory_cannot_qualify_when_corrupted(self):
        observed = self.observed()
        for runtime, suffix in [('rust', ''), ('godot', ''), ('godot', '-expert'), ('godot', '-v4'), ('godot', '-v4-expert')]:
            for mode in ('plain', 'sparse', 'middle-mismatch'):
                for fault in ('missing-first-save', 'missing-middle-save', 'missing-last-save', 'extra-save',
                              'save-offset', 'advance-offset', 'request-order'):
                    if mode == 'plain' and fault not in ('advance-offset', 'extra-save'):
                        continue
                    with self.subTest(runtime=runtime, suffix=suffix, mode=mode, fault=fault):
                        changed = copy.deepcopy(observed)
                        case = next(case for case in changed[runtime]['cases'] if case['name'] == f'5p-64-{mode}' + suffix)
                        records = case['records']
                        if fault == 'advance-offset':
                            next(record for record in records if record['kind'] == 'advance' and record['frame'] == 31)['frame'] = 32
                            diagnostic = 'incomplete player/frame workload'
                        else:
                            saves = [record for record in records if record['kind'] == 'save']
                            if fault.startswith('missing-'):
                                save = saves[0] if fault == 'missing-first-save' else saves[-1] if fault == 'missing-last-save' else next(
                                    record for record in saves if record['frame'] == (31 if runtime == 'rust' else 32))
                                records.remove(save)
                            elif fault == 'extra-save':
                                records.insert(0, dict(kind='save', frame=1, bytes='00' * 16, inputs=[]))
                            elif fault == 'save-offset':
                                saves[0]['frame'] = 1
                            else:
                                save = next(record for record in saves if record['frame'] == 32)
                                index = records.index(save)
                                records[index - 1], records[index] = records[index], records[index - 1]
                            diagnostic = 'incorrect save frame inventory'
                        replay.compare(changed, copy.deepcopy(changed))
                        with self.assertRaisesRegex(ValueError, diagnostic):
                            replay.acceptance_evidence(changed)

    # Value: protects=legacy acceptance proves the decoded file version, not a renamed current file;
    # fails_when=current bytes substitute for legacy bytes; why_new=only version 5 executes in the oracle; seam=none
    def test_legacy_version_cannot_be_substituted(self):
        observed = self.observed()
        legacy = [case for case in observed['godot']['cases'] if case['name'] == '5p-64-sparse-v4']
        self.assertEqual(len(legacy), 1, 'legacy replay actually executes')
        legacy[0]['format_version'] = 5
        with self.assertRaisesRegex(ValueError, 'incorrect replay format version'):
            replay.acceptance_evidence(observed)

    # Value: protects=final-only comparison cannot be omitted; fails_when=historical completion substitutes for final SAVE; seam=none
    def test_terminal_acceptance_rejects_weakened_observations(self):
        original = self.observed()
        self.assertEqual(len(replay.terminal_acceptance_evidence(original)), 12)
        for fault in ('missing-save', 'wrong-outcome', 'wrong-boundary', 'missing-workload', 'duplicate'):
            changed = copy.deepcopy(original)
            cases = changed['godot']['cases']
            terminal = next(case for case in cases if case['name'] == '8p-7-terminal-mismatch-v6-expert')
            if fault == 'missing-save':
                terminal['records'].pop()
            elif fault == 'wrong-outcome':
                terminal.update(code=16, failure_frame=-1, complete=True)
            elif fault == 'wrong-boundary':
                terminal['records'][-1]['frame'] -= 1
            elif fault == 'missing-workload':
                cases.remove(terminal)
            else:
                cases.append(copy.deepcopy(terminal))
            with self.subTest(fault=fault), self.assertRaises(ValueError):
                replay.terminal_acceptance_evidence(changed)

    # Value: protects=non-u32 widths execute original canonical prefixes; fails_when=widths narrow, workloads vanish or interior validation skips;
    # why_new=existing source playback fixes all samples to u32; seam=none
    def test_width_acceptance_rejects_weakened_observations(self):
        original = self.observed()
        self.assertEqual(len(replay.width_acceptance_evidence(original)), 8)
        for runtime, suffix in [('rust', ''), ('godot', ''), ('godot', '-v4-expert'), ('godot', '-v6-expert')]:
            for fault in ('missing', 'duplicate', 'width', 'sample', 'prefix', 'validation'):
                changed = copy.deepcopy(original)
                cases = changed[runtime]['cases']
                case = next(item for item in cases if item['name'] == '8p-64-u16-middle-mismatch' + suffix)
                path = f'width.{runtime}.8p-64-u16-middle-mismatch{suffix}'
                if fault == 'missing':
                    cases.remove(case)
                    diagnostic = 'missing or duplicate width workload'
                elif fault == 'duplicate':
                    cases.append(copy.deepcopy(case))
                    diagnostic = 'missing or duplicate width workload'
                elif fault == 'width':
                    case['input_width'] = 1
                    diagnostic = path + '.input_width: value mismatch: expected 2, actual 1'
                elif fault == 'sample':
                    next(item for item in case['records'] if item['kind'] == 'advance')['inputs'][4]['value'] &= 255
                    diagnostic = path + '.records[1].inputs[4].value: value mismatch: expected 65011, actual 243'
                elif fault == 'prefix':
                    next(item for item in case['records'] if item['kind'] == 'advance')['bytes'] = '00' * 16
                    diagnostic = path + ".records[1].bytes: value mismatch: expected '010000003fdf1da1875f50b9e0fb878d', actual '00000000000000000000000000000000'"
                elif runtime == 'rust':
                    case['events'] = []
                    diagnostic = path + '.events: count mismatch'
                else:
                    case['failure_frame'] = 33
                    diagnostic = path + '.failure_frame: value mismatch: expected 32, actual 33'
                with self.subTest(runtime=runtime, suffix=suffix, fault=fault), self.assertRaisesRegex(ValueError, '^' + re.escape(diagnostic) + '$'):
                    replay.width_acceptance_evidence(changed)

    @staticmethod
    def observed(cases=None):
        cases = replay.corpus() if cases is None else cases
        return {'rust': {'format': 1, 'cases': [replay.expected(case, True) for case in cases]},
                'godot': replay.godot_expected(cases)}


class ReplayReceiptTest(unittest.TestCase):
    # Value: protects=published replay receipts identify the executable used;
    # fails_when=same-byte file replacement survives a run; why_new=digest equality misses file replacements; seam=launcher
    def test_changed_executable_retires_success(self):
        self.run_with_runtime_control()
        for runtime, label in (('godot', 'Godot executable'), ('rust', 'Rust oracle executable')):
            with self.subTest(runtime=runtime):
                self.run_with_runtime_control(runtime, 'replacement', f'evidence identity changed: {label}; rerun')

    # Value: protects=receipts reject ambiguous runtime evidence; fails_when=last duplicate result field wins;
    # why_new=decoded exact comparison cannot see a dropped conflicting field; seam=launcher
    def test_conflicting_runtime_fields_retire_success(self):
        self.run_with_runtime_control()
        for runtime in ('rust', 'godot'):
            with self.subTest(runtime=runtime):
                self.run_with_runtime_control(runtime, 'duplicate', 'duplicate trace field: format')

    def run_with_runtime_control(self, runtime=None, fault=None, diagnostic=None):
        cases = replay.corpus()[:2]
        observed = ReplayAcceptanceTest.observed(cases)
        inventory = {'Cargo.lock': 'test-lock'}
        with tempfile.TemporaryDirectory() as directory, ExitStack() as stack:
            root = Path(directory)
            output = root / 'out'
            output.mkdir()
            receipt = output / 'replay.json'
            receipt.write_text('{"passed":true,"stale":true}')
            engine = root / 'godot'
            binary = root / 'target/debug/replay'
            binary.parent.mkdir(parents=True)
            for tool in (engine, binary):
                tool.write_text(f'{tool.name} fixture\n')
                tool.chmod(0o755)
            archive = root / 'pinned.zip'
            with ZipFile(archive, 'w') as package:
                package.write(engine, engine.name)
            manifest = {
                'godot': {'minimum': '4.3', 'current_stable': '4.7.2'},
                'sources': {'fortress': {'revision': replay.RECOVERY_REVISION, 'archive': {'digest': 'test-source'}}},
                'artifacts': {'Godot_v4.3-stable_linux.x86_64.zip': {}},
                'rust': {'version': 'test'},
            }
            mock_values = dict(corpus=cases, load_manifest=manifest, sources={'fortress': root},
                               fingerprints=inventory, setup_rust=(root / 'cargo', {}),
                               fetch=archive, prepare_source_build=root / 'Cargo.toml',
                               source_build_environment={}, upstream_inventory=inventory,
                               rejection_controls=[], controls=[], expert_controls=[], acceptance_evidence=[],
                               terminal_acceptance_evidence=[], width_acceptance_evidence=[])
            stack.enter_context(patch.object(replay, 'CACHE', root))
            for name, value in mock_values.items():
                stack.enter_context(patch.object(replay, name, return_value=value))
            stack.enter_context(patch.object(replay.platform, 'machine', return_value='x86_64'))
            for name in ('replay_width.controls', 'replay_recording.observe', 'replay_remote.observe'):
                stack.enter_context(patch(name, return_value=[]))
            executions = []
            injected = []

            def execute(command, log, *unused, **options):
                tool = Path(command[0])
                if tool not in (engine, binary):
                    return '', ''
                current = 'godot' if tool == engine else 'rust'
                executions.append(current)
                raw = json.dumps(observed[current])
                if current == runtime and not injected:
                    injected.append(fault)
                    if fault == 'replacement':
                        replacement = root / 'replacement'
                        replacement.write_bytes(tool.read_bytes())
                        replacement.chmod(0o755)
                        self.assertNotEqual(tool.stat().st_ino, replacement.stat().st_ino)
                        replacement.replace(tool)
                    else:
                        raw = r'{"\u0066ormat":999,' + raw[1:]
                prefix = 'FORTRESS_REPLAY_RESULT ' if current == 'godot' else ''
                return prefix + raw, ''

            stack.enter_context(patch.object(replay, 'execute', side_effect=execute))
            args = SimpleNamespace(output=output, godot=str(engine), offline=True)
            if diagnostic is None:
                replay.run(args)
                result = json.loads(receipt.read_text())
                self.assertTrue(result['passed'])
                self.assertNotIn('stale', result)
                self.assertEqual(result['observations'], observed)
                for tool, key in ((engine, 'engine_sha256'), (binary, 'binary_sha256')):
                    self.assertEqual(result[key], replay.digest(tool))
                for name, key in (('cases.json', 'cases_sha256'), ('files.json', 'files_sha256')):
                    self.assertEqual(result[key], replay.digest(output / name))
            else:
                with self.assertRaisesRegex(ValueError, diagnostic):
                    replay.run(args)
                self.assertFalse(receipt.exists())
            self.assertEqual(injected, [fault] if fault else [])
            if fault != 'duplicate':
                self.assertEqual(executions, ['rust', 'godot'] * 2)


if __name__ == '__main__':
    unittest.main()
