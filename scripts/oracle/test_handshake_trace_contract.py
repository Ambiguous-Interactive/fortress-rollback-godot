"""Bind and validate the pinned upstream default SyncHandshakeV1 trace-contract manifest."""
import hashlib
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import handshake_formal as formal


def manifest_transcript(rows=None, *, base_duration=0.125):
    rows = formal.SOURCE_TRACE_VERDICTS if rows is None else rows
    lines = []
    for index, (name, disposition, trace_rows) in enumerate(rows):
        seconds = base_duration + index
        lines.append(f'PASS {name}: {disposition} ({trace_rows} trace rows, {seconds:.3f}s)')
    return '\n'.join(lines) + '\n'


def build_upstream(root):
    upstream = root / 'upstream'
    checker = upstream / formal.TRACE_CONTRACT_CHECKER
    checker.parent.mkdir(parents=True)
    checker.write_text('# pinned upstream trace checker\n', encoding='utf-8')
    for name in formal.TRACE_CONTRACT_MODELS:
        path = upstream / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(f'---- MODULE {path.stem} ----\n', encoding='utf-8')
    traces = upstream / 'specs/tla/traces/sync-handshake-v1'
    traces.mkdir(parents=True)
    for filename in formal.SOURCE_TRACE_FIXTURES:
        (traces / filename).write_text(f'{{"fixture":"{filename}"}}\n', encoding='utf-8')
    jar = root / 'tlc2tools.jar'
    jar.write_bytes(b'pinned TLC jar bytes')
    return upstream, jar, hashlib.sha256(jar.read_bytes()).hexdigest()


class FakePopen:
    def __init__(self, args, stdout='', stderr='', returncode=0, *, on_communicate=None,
                 timeout_output=None, timeout_error=None):
        self.args = args
        self.pid = 43210
        self.stdout = stdout
        self.stderr = stderr
        self.returncode = returncode
        self.on_communicate = on_communicate
        self.timeout_output = timeout_output
        self.timeout_error = timeout_error
        self.communicate_timeouts = []
        self.killed = False

    def communicate(self, timeout=None):
        self.communicate_timeouts.append(timeout)
        if len(self.communicate_timeouts) == 1 and self.timeout_output is not None:
            raise subprocess.TimeoutExpired(self.args, timeout, output=self.timeout_output, stderr=self.timeout_error)
        if self.on_communicate is not None:
            callback, self.on_communicate = self.on_communicate, None
            callback()
        return self.stdout, self.stderr

    def poll(self):
        return None

    def kill(self):
        self.killed = True


class SourceTraceVerdictTests(unittest.TestCase):
    """Value: protects=the eight exact upstream default-manifest verdicts;
    fails_when=a missing, duplicate, renamed, malformed or altered verdict or a
    tool/parse/timeout marker passes; why_new=#20/#13 close the deferred source
    trace-contract binding; seam=parser and process-result validator."""

    def test_valid_default_manifest_transcript_binds_all_eight_verdicts(self):
        transcript = manifest_transcript()
        verdicts = formal.source_trace_verdicts(transcript)
        self.assertEqual(len(verdicts), 8)
        expected = {name: (disposition, rows) for name, disposition, rows in formal.SOURCE_TRACE_VERDICTS}
        self.assertEqual({row['name'] for row in verdicts}, set(expected))
        for row in verdicts:
            disposition, rows = expected[row['name']]
            self.assertEqual(row['disposition'], disposition)
            self.assertEqual(row['trace_rows'], rows)
            self.assertEqual(row['duration_seconds'], 0.125 + [item['name'] for item in verdicts].index(row['name']))
        self.assertEqual(formal.validate_source_trace_result(0, transcript, ''), verdicts)

    def test_transcript_order_and_unstable_durations_are_parsed_not_gated(self):
        rows = list(formal.SOURCE_TRACE_VERDICTS)
        reordered = rows[3:] + rows[:3]
        transcript = manifest_transcript(reordered, base_duration=999.999)
        verdicts = formal.source_trace_verdicts(transcript)
        self.assertEqual([row['name'] for row in verdicts], [row[0] for row in reordered])
        self.assertEqual(verdicts[0]['duration_seconds'], 999.999)
        slow = manifest_transcript(base_duration=1000.0)
        self.assertEqual(formal.validate_source_trace_result(0, slow, ''), formal.source_trace_verdicts(slow))
        # Expected rejected TLC counterexample lines are not tool failures.
        noisy = 'Error: Temporal property EventuallyTraceConsumed was violated.\n' + manifest_transcript()
        self.assertEqual(len(formal.source_trace_verdicts(noisy)), 8)

    def test_process_failure_stderr_and_tool_markers_are_rejected(self):
        transcript = manifest_transcript()
        with self.assertRaisesRegex(ValueError, 'checker failed'):
            formal.validate_source_trace_result(1, transcript, '')
        with self.assertRaisesRegex(ValueError, 'unexpected stderr'):
            formal.validate_source_trace_result(0, transcript, 'warning: stray stderr\n')
        for marker in ('Parsing or semantic analysis failed', 'Unable to access jarfile',
                       'Exception in thread', 'TLC threw', 'TLC timed out after',
                       'runtime trace producer failed', 'Traceback (most recent call last)', 'TraceError:'):
            with self.subTest(marker=marker), self.assertRaisesRegex(ValueError, 'tool/parse/timeout error'):
                formal.validate_source_trace_result(0, transcript + marker + '\n', '')
            with self.subTest(parser_marker=marker), self.assertRaisesRegex(ValueError, 'tool/parse/timeout error'):
                formal.source_trace_verdicts(transcript + marker + '\n')

    def test_missing_duplicate_unknown_and_malformed_verdict_lines_fail_closed(self):
        transcript = manifest_transcript()
        for name, _, _ in formal.SOURCE_TRACE_VERDICTS:
            dropped = manifest_transcript(tuple(row for row in formal.SOURCE_TRACE_VERDICTS if row[0] != name))
            with self.subTest(dropped=name), self.assertRaisesRegex(ValueError, 'missing verdicts'):
                formal.source_trace_verdicts(dropped)
        with self.assertRaisesRegex(ValueError, 'appears twice'):
            formal.source_trace_verdicts(transcript + 'PASS matching: accepted (18 trace rows, 0.500s)\n')
        with self.assertRaisesRegex(ValueError, 'unrecognized verdict name'):
            formal.source_trace_verdicts(transcript + 'PASS unexpected: accepted (1 trace rows, 0.500s)\n')
        for line in ('PASS matching: accepted (18 trace rows, 0.500s) trailing',
                     'PASS matching: accepted (18 trace rows)',
                     'PASS matching: accepted (18 trace rows, 1.000)',
                     'PASS matching: maybe (18 trace rows, 0.500s)',
                     'PASS matching: accepted (18 trace rows, -0.500s)',
                     ' PASS matching: accepted (18 trace rows, 0.500s)',
                     'PASS',
                     'PASS matching'):
            with self.subTest(line=line), self.assertRaisesRegex(ValueError, 'unrecognized PASS line'):
                formal.source_trace_verdicts(transcript + line + '\n')

    def test_wrong_disposition_or_row_count_fails_closed(self):
        rows = list(formal.SOURCE_TRACE_VERDICTS)
        for index, (name, disposition, trace_rows) in enumerate(rows):
            inverted = 'rejected as required' if disposition == 'accepted' else 'accepted'
            changed = list(rows)
            changed[index] = (name, inverted, trace_rows)
            with self.subTest(disposition=name), self.assertRaisesRegex(ValueError, 'disposition'):
                formal.source_trace_verdicts(manifest_transcript(tuple(changed)))
            for wrong_rows in (trace_rows + 1, max(0, trace_rows - 1)):
                changed = list(rows)
                changed[index] = (name, disposition, wrong_rows)
                with self.subTest(rows=name, count=wrong_rows), self.assertRaisesRegex(ValueError, 'trace rows'):
                    formal.source_trace_verdicts(manifest_transcript(tuple(changed)))


class SourceTraceInvocationTests(unittest.TestCase):
    """Value: protects=the default-manifest checker executes with no positional
    trace paths under the pinned offline Rust environment and binds its log and
    evidence; fails_when=the invocation selects explicit traces, leaks network
    access, skips the runtime producer toolchain pin, or misses receipt evidence."""

    def test_default_manifest_invocation_and_evidence(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            upstream, jar, jar_digest = build_upstream(root)
            output = root / 'output'
            output.mkdir()
            transcript = manifest_transcript()
            process = FakePopen(['python3'], stdout=transcript)
            with patch.object(formal.subprocess, 'Popen', return_value=process) as popen:
                evidence = formal.run_source_trace_contract(
                    upstream, jar, jar_digest, output, rust_version='1.99.1')
            command = popen.call_args.args[0]
            kwargs = popen.call_args.kwargs
            checker = upstream / formal.TRACE_CONTRACT_CHECKER
            self.assertEqual(command, ['python3', str(checker), '--jar', str(jar), '--verbose'])
            self.assertEqual(command[2:], ['--jar', str(jar), '--verbose'])
            self.assertFalse(any(str(upstream / 'specs/tla/traces') in argument for argument in command))
            self.assertFalse(any(argument.endswith('.ndjson') for argument in command))
            self.assertEqual(kwargs['stdout'], subprocess.PIPE)
            self.assertEqual(kwargs['stderr'], subprocess.PIPE)
            self.assertTrue(kwargs['text'])
            self.assertEqual(kwargs['encoding'], 'utf-8')
            self.assertTrue(kwargs['start_new_session'])
            self.assertEqual(process.communicate_timeouts, [300])
            environment = kwargs['env']
            base = formal.rust_environment()
            for name in ('CARGO_HOME', 'RUSTUP_HOME', 'CARGO_TARGET_DIR'):
                self.assertEqual(environment[name], base[name])
            self.assertEqual(environment['RUSTUP_TOOLCHAIN'], '1.99.1')
            self.assertEqual(environment['CARGO_NET_OFFLINE'], 'true')
            self.assertEqual(environment['CARGO_TERM_COLOR'], 'never')
            self.assertEqual(environment['PATH'].split(os.pathsep)[0],
                             str(Path(environment['CARGO_HOME']) / 'bin'))
            log = output / formal.TRACE_CONTRACT_LOG
            self.assertEqual(log.read_text(encoding='utf-8'), transcript)
            self.assertEqual(evidence['manifest'], 'default')
            self.assertEqual(evidence['checker_name'], formal.TRACE_CONTRACT_CHECKER)
            self.assertEqual(evidence['checker_sha256'], hashlib.sha256(checker.read_bytes()).hexdigest())
            self.assertEqual(evidence['log_name'], formal.TRACE_CONTRACT_LOG)
            self.assertEqual(evidence['log_sha256'], hashlib.sha256(log.read_bytes()).hexdigest())
            self.assertEqual(set(evidence['source_trace_fixtures']), set(formal.SOURCE_TRACE_FIXTURES))
            traces = upstream / 'specs/tla/traces/sync-handshake-v1'
            for filename, (trace, expect) in formal.SOURCE_TRACE_FIXTURES.items():
                fixture = evidence['source_trace_fixtures'][filename]
                self.assertEqual((fixture['trace'], fixture['expect']), (trace, expect))
                self.assertEqual(fixture['sha256'], hashlib.sha256((traces / filename).read_bytes()).hexdigest())
            self.assertEqual(evidence['verdicts'], formal.source_trace_verdicts(transcript))
            self.assertEqual(set(evidence['model_sha256']), set(formal.TRACE_CONTRACT_MODELS))
            self.assertTrue(evidence['tree_unchanged'])
            self.assertEqual(len(evidence['upstream_tree_sha256']), 64)

    def test_pinned_tree_mutations_or_leftovers_fail_the_run(self):
        mutations = {
            'source fixture': lambda upstream: (upstream / 'specs/tla/traces/sync-handshake-v1/matching.ndjson').write_text(
                '{"changed":true}\n', encoding='utf-8'),
            'checker': lambda upstream: (upstream / formal.TRACE_CONTRACT_CHECKER).write_text(
                '# changed\n', encoding='utf-8'),
            'model': lambda upstream: (upstream / formal.TRACE_CONTRACT_MODELS[0]).write_text(
                'changed\n', encoding='utf-8'),
            'generated leftover': lambda upstream: (upstream / 'specs/tla/GeneratedSyncTrace_Leftover.tla').write_text(
                'leftover\n', encoding='utf-8'),
        }
        for label, mutate in mutations.items():
            with self.subTest(label=label), tempfile.TemporaryDirectory() as folder:
                root = Path(folder)
                upstream, jar, jar_digest = build_upstream(root)
                output = root / 'output'
                output.mkdir()
                transcript = manifest_transcript()
                process = FakePopen(['python3'], stdout=transcript, on_communicate=lambda: mutate(upstream))
                with patch.object(formal.subprocess, 'Popen', return_value=process):
                    with self.assertRaisesRegex(ValueError, 'evidence identity changed: pinned upstream tree'):
                        formal.run_source_trace_contract(upstream, jar, jar_digest, output, rust_version='1.99.1')

    def test_timeout_and_start_failures_write_owned_diagnostic_logs(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            upstream, jar, jar_digest = build_upstream(root)
            output = root / 'output'
            output.mkdir()
            process = FakePopen(['python3'], stdout='tail output\n', stderr='tail error\n',
                                timeout_output='partial output\n', timeout_error='partial error\n')
            with patch.object(formal.os, 'killpg') as killpg, \
                    patch.object(formal.subprocess, 'Popen', return_value=process):
                with self.assertRaisesRegex(ValueError, 'timed out'):
                    formal.run_source_trace_contract(upstream, jar, jar_digest, output, rust_version='1.99.1')
            killpg.assert_called_once_with(process.pid, signal.SIGKILL)
            log = output / formal.TRACE_CONTRACT_LOG
            for text in ('partial output', 'partial error', 'tail output', 'tail error', 'TIMEOUT'):
                self.assertIn(text, log.read_text(encoding='utf-8'))
            fallback = FakePopen(['python3'], timeout_output='partial output\n', timeout_error='')
            with patch.object(formal.os, 'killpg', side_effect=ProcessLookupError), \
                    patch.object(formal.subprocess, 'Popen', return_value=fallback):
                with self.assertRaisesRegex(ValueError, 'timed out'):
                    formal.run_source_trace_contract(upstream, jar, jar_digest, output, rust_version='1.99.1')
            self.assertTrue(fallback.killed)
            with patch.object(formal.subprocess, 'Popen', side_effect=OSError('missing cargo')):
                with self.assertRaisesRegex(ValueError, 'could not start'):
                    formal.run_source_trace_contract(upstream, jar, jar_digest, output, rust_version='1.99.1')
            self.assertIn('TOOL_FAILURE: missing cargo', log.read_text(encoding='utf-8'))


if __name__ == '__main__':
    unittest.main()
