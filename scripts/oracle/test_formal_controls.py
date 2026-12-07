"""Value: the four registered TLA+ controls stay bound to the inventory and fail closed.

`docs/reference/INVENTORY.md` names each expected-failure configuration and the
property it must break. The launcher reads that same table. These tests fail
when the table drifts from the documented inventory, when a control stops
naming its own counterexample, or when the verdict reader accepts the wrong
kind of failure.
"""
import re
from pathlib import Path
import tempfile
import unittest

import formal_controls

ROOT = Path(__file__).resolve().parents[2]
INVENTORY = ROOT / 'docs/reference/INVENTORY.md'
REGISTERED = re.compile(r'^\| `([A-Za-z0-9_]+\.cfg)` \| `([A-Za-z0-9_]+)` fails', re.MULTILINE)


def inventory_rows():
    """The documented (config, property) pairs, in order."""
    return REGISTERED.findall(INVENTORY.read_text(encoding='utf-8'))


def documented_property(config):
    """The property the inventory says this configuration must violate."""
    return dict(inventory_rows())[config]


def log(text, *, complete=False, queue=0, states=100, generated=1000):
    """A TLC transcript in one of its two real shapes.

    A verified run prints the completion line; a violating run never does (the
    sweep stops at the counterexample), so `complete` defaults to False and the
    positive tests pass it explicitly.
    """
    body = text + '\n'
    if complete:
        body += formal_controls.COMPLETE + '\n'
    body += f'{generated:,} states generated, {states} distinct states found, {queue} states left on queue.\n'
    return body


class RegistryTests(unittest.TestCase):
    def test_every_documented_control_is_executed_with_its_documented_property(self):
        rows = inventory_rows()
        self.assertEqual(len(rows), 4, 'the inventory registers four controls')
        documented = {config: property_name for config, property_name in rows}
        executed = {entry['config']: entry['counterexample'] for entry in formal_controls.CONTROLS}
        self.assertEqual(sorted(executed), sorted(documented), 'a registered control is not executed')
        for config, property_name in documented.items():
            self.assertIn(property_name, executed[config], f'{config} no longer requires its documented property')

    def test_every_control_has_a_positive_companion_on_the_same_module(self):
        for entry in formal_controls.CONTROLS:
            with self.subTest(config=entry['config']):
                self.assertNotEqual(entry['positive'], entry['config'])
                self.assertTrue(entry['positive'].endswith('.cfg'))
                self.assertTrue(entry['module'].endswith('.tla'))

    def test_registry_covers_each_module_once(self):
        # Two controls on one module would let a single positive companion cover
        # both, hiding a neutralized configuration behind its sibling.
        modules = [entry['module'] for entry in formal_controls.CONTROLS]
        self.assertEqual(len(modules), len(set(modules)))
        positives = [entry['positive'] for entry in formal_controls.CONTROLS]
        self.assertEqual(len(positives), len(set(positives)))

    def test_the_completion_line_is_matched_not_quoted(self):
        # Finding: substring membership read a counterexample dump that quotes the
        # sentence as a verified run (false negative), and a quoted copy in a
        # negative log as a contradiction (false positive). Match the whole line.
        expected = formal_controls.CONTROLS[0]['counterexample']
        quoted = '  trace_value = "Model checking completed. No error has been found."'
        # A legitimate negative log whose dump merely quotes the sentence.
        self.assertEqual(formal_controls.outcome(13, log(expected + '\n' + quoted, queue=7),
                                                 'quoted', expected=expected)['returncode'], 13)
        # A companion whose dump quotes it has still not verified.
        with self.assertRaisesRegex(ValueError, 'positive companion did not verify'):
            formal_controls.outcome(0, log(quoted), 'quoted-companion', expected=None)

    def test_a_negative_log_cannot_also_verify(self):
        expected = formal_controls.CONTROLS[0]['counterexample']
        with self.assertRaisesRegex(ValueError, 'reported a counterexample and a clean completion'):
            formal_controls.outcome(13, log(expected, complete=True, queue=7), 'contradiction', expected=expected)

    def test_a_vacuous_companion_is_rejected(self):
        # F1: an unsatisfiable `Init` produces TLC's normal clean completion over
        # zero states (`0 states generated ... 0 states left on queue`), which the
        # queued check alone accepted as "exhausted".
        vacuous = (formal_controls.COMPLETE + '\n'
                   'Finished computing initial states: 0 distinct states generated at 2026-12-07 05:05:55.\n'
                   '0 states generated, 0 distinct states found, 0 states left on queue.\n')
        with self.assertRaisesRegex(ValueError, 'explored no states'):
            formal_controls.outcome(0, vacuous, 'vacuous', expected=None)

    def test_a_trailing_space_summary_is_accepted(self):
        # F6: the pinned jar prints no trailing space today, but a point release
        # that adds one must not fail an otherwise clean run for no semantics.
        text = formal_controls.COMPLETE + '\n'
        text += '1,000 states generated, 100 distinct states found, 0 states left on queue. \n'
        self.assertEqual(formal_controls.outcome(0, text, 'spacing', expected=None)['distinct_states'], 100)

    def test_each_run_gets_its_own_metadir(self):
        # F5: sharing one metadir between a companion and its control made the
        # "negative result is not the companion's artefact" claim rely on TLC's
        # internal directory naming. Assert the recorded command lines, which is
        # what the run actually did, not the source spelling.
        from unittest.mock import patch
        commands = []

        def record(command, *_args, **_kwargs):
            commands.append(command)
            raise RuntimeError('stop before TLC starts')

        with tempfile.TemporaryDirectory() as output, patch.object(formal_controls.subprocess, 'run', record):
            for config in ('SyncHandshakeV1Fair.cfg', 'SyncHandshakeV1_HandlersDisabled.cfg'):
                with self.assertRaisesRegex(RuntimeError, 'stop before TLC'):
                    formal_controls.run_tlc(Path('/jar'), Path(output), Path('/module.tla'), Path('/') / config)
        metadirs = [command[command.index('-metadir') + 1] for command in commands]
        self.assertEqual(len(metadirs), 2)
        self.assertNotEqual(metadirs[0], metadirs[1])
        for name in metadirs:
            self.assertTrue(name.endswith('-states'), name)

    def test_a_contradictory_violation_category_is_rejected(self):
        # The registered control is a temporal property. A transcript that names
        # the same property as an *invariant* must not satisfy it, even though a
        # name-only comparison would match.
        expected = formal_controls.CONTROLS[0]['counterexample']
        self.assertTrue(expected.startswith('Error: Temporal property'))
        for label, text in (
            ('same name, invariant category', 'Error: Invariant EventuallyBothSynced is violated.'),
            ('same name and category, `is` instead of `was`', 'Error: Temporal property EventuallyBothSynced is violated.'),
        ):
            with self.subTest(finding=label), self.assertRaises(ValueError):
                formal_controls.outcome(13, log(text, queue=7), 'category', expected=expected)

    def test_every_registered_counterexample_is_a_printable_violation_line(self):
        # The reader matches whole lines, so a registration that is not exactly
        # what TLC prints would make its control unreachable. The documented
        # inventory must also name the same property.
        for entry in formal_controls.CONTROLS:
            with self.subTest(config=entry['config']):
                self.assertIsNotNone(formal_controls.VIOLATION.fullmatch(entry['counterexample']))
                self.assertEqual(formal_controls.VIOLATION.findall(entry['counterexample']), [entry['counterexample']])
                name = re.fullmatch(r'Error: (?:Temporal property|Invariant) (\w+) (?:is|was) violated\.',
                                    entry['counterexample'])[1]
                self.assertIn(name, documented_property(entry['config']))


class OutcomeTests(unittest.TestCase):
    def test_registered_counterexample_is_required_verbatim(self):
        expected = formal_controls.CONTROLS[0]['counterexample']
        self.assertEqual(formal_controls.outcome(13, log(expected), 'ok', expected=expected)['counterexample'], expected)
        # A violation legitimately halts the search with states still queued.
        self.assertEqual(formal_controls.outcome(13, log(expected, queue=4), 'ok', expected=expected)['returncode'], 13)
        for log_text, code in ((log('Error: Temporal property SomethingElse was violated.'), 13),
                                (log('Error: Parsing or semantic analysis failed.\n' + expected), 13),
                                # A temporal-property violation must exit 13; exit 0 or 12 is a different verdict.
                                (log(expected), 0),
                                (log(expected), 12)):
            with self.subTest(log=log_text.splitlines()[0], code=code), self.assertRaises(ValueError):
                formal_controls.outcome(code, log_text, 'bad', expected=expected)

    def test_a_control_that_stops_failing_is_rejected(self):
        with self.assertRaisesRegex(ValueError, 'expected exactly one violation'):
            formal_controls.outcome(0, log(''), 'fixed-upstream',
                                    expected='Error: Invariant NoPermanentFalseNegative is violated.')

    def test_exactly_one_violation_and_it_must_be_the_registered_one(self):
        # F1: expecting a line to appear anywhere lets a second failure, or the
        # expected text quoted inside another case's dump, satisfy the gate. The
        # registered property must be the run's only violation, at column zero.
        expected = formal_controls.CONTROLS[0]['counterexample']
        for label, text in (
            ('clean completion plus the counterexample', formal_controls.COMPLETE + '\n' + expected + '\n'),
            ('a second violation after the expected one', expected + '\nError: Invariant ConfirmedHistoryImmutable is violated.\n'),
            ('a second violation before the expected one', 'Error: Invariant ConfirmedHistoryImmutable is violated.\n' + expected + '\n'),
            ('the expected text indented inside another dump', 'Error: Invariant LockedDigestAuthorized is violated.\n  ' + expected + '\n'),
        ):
            with self.subTest(finding=label), self.assertRaises(ValueError):
                formal_controls.outcome(13, log(text, queue=4), 'multi', expected=expected)

    def test_a_clean_companion_cannot_carry_a_violation(self):
        # A companion that verified and also failed a property is not evidence
        # that the module is exercisable.
        with self.assertRaisesRegex(ValueError, 'positive companion reported a violation'):
            formal_controls.outcome(0, log('Error: Invariant X is violated.', complete=True), 'companion', expected=None)

    def test_registered_files_match_the_reviewed_parity_ledger(self):
        # F2: the docs claim the gate requires the documented configuration bytes.
        # The ledger stores the reviewed digest of each pinned file; bind to it.
        names = {entry[key] for entry in formal_controls.CONTROLS
                 for key in ('module', 'config', 'positive')}
        reviewed = formal_controls.reviewed_digests(names)
        self.assertEqual(set(reviewed), names)
        for name, digest_value in reviewed.items():
            with self.subTest(name=name):
                self.assertRegex(digest_value, r'^[0-9a-f]{64}$')

    def test_a_mutated_registered_file_is_rejected(self):
        # The binding must be load-bearing: with one registered config replaced by
        # different bytes that keep the same property, `check` must refuse before
        # it runs TLC. This exercises the guard, not the ledger's shape, and uses
        # a synthetic tree so it needs neither the machine-local cache nor a
        # TLC jar (which the tool-free `test-oracle` tier does not have).
        from unittest.mock import patch
        from fetch import digest
        names = {entry[key] for entry in formal_controls.CONTROLS
                 for key in ('module', 'config', 'positive')}
        target = 'SyncHandshakeV1_HandlersDisabled.cfg'
        with tempfile.TemporaryDirectory() as tree, tempfile.TemporaryDirectory() as output:
            pinned = Path(tree) / 'specs/tla'
            pinned.mkdir(parents=True)
            for name in names:
                (pinned / name).write_text(f'\\* synthetic {name}\n')
            real = {name: digest(pinned / name) for name in names}
            stale = {name: (real[name] if name != target else '0' * 64) for name in names}
            with patch.object(formal_controls, 'reviewed_digests', return_value=stale), \
                    patch.object(formal_controls, 'sources', return_value={'fortress': Path(tree)}):
                with self.assertRaisesRegex(ValueError, 'differs from the reviewed parity-ledger bytes'):
                    formal_controls.check(Path(output), Path('/nonexistent.jar'), {'offline': True}, offline=True)

    def test_the_parity_ledger_binding_fails_closed(self):
        # An unknown registered name or a ledger without digests is a gate error,
        # never a silent pass.
        with self.assertRaisesRegex(ValueError, 'no reviewed digest'):
            formal_controls.reviewed_digests({'SyncHandshakeV1_HandlersDisabled.cfg', 'Missing.tla'})

    def test_positive_companion_must_exhaust_the_graph(self):
        self.assertEqual(formal_controls.outcome(0, log('', complete=True), 'ok', expected=None)['returncode'], 0)
        # The shared fixture is `1,000 states generated, 100 distinct states found`;
        # the receipt must report 100, not 1,000.
        self.assertEqual(formal_controls.outcome(0, log('', complete=True), 'ok', expected=None)['distinct_states'], 100)
        # The finding: `10 states left on queue` contains the substring `0 states
        # left on queue`, so the queued count must be parsed, not searched for.
        for log_text, code in ((log('', complete=True, queue=7), 0),
                                (log('', complete=True, queue=10), 0),
                                (log('Error: Invariant X is violated.', complete=True), 0),
                                (log('', complete=True), 12),
                                (log('Error: Parsing or semantic analysis failed.\n', complete=True), 0)):
            with self.subTest(log=log_text.splitlines()[0], code=code), self.assertRaises(ValueError):
                formal_controls.outcome(code, log_text, 'bad', expected=None)

    def test_a_repeated_summary_cannot_supply_a_zero(self):
        # A progress line plus an early-stop summary is not a completed run even
        # when one of them claims zero queued states.
        text = formal_controls.COMPLETE + '\n'
        text += '10 states generated, 4 distinct states found, 3 states left on queue.\n'
        text += '20 states generated, 9 distinct states found, 0 states left on queue.\n'
        with self.assertRaisesRegex(ValueError, 'expected one final TLC summary'):
            formal_controls.outcome(0, text, 'two-summaries', expected=None)

    def test_the_receipt_reports_distinct_not_generated_states(self):
        # The three summary fields have the same shape; the receipt must carry
        # the distinct count, which is the state count the docs cite.
        text = formal_controls.COMPLETE + '\n'
        text += '1,234 states generated, 567 distinct states found, 0 states left on queue.\n'
        parsed = formal_controls.summary(text, 'counts')
        self.assertEqual(parsed, {'generated': 1234, 'distinct': 567, 'queued': 0})
        self.assertEqual(formal_controls.outcome(0, text, 'counts', expected=None)['distinct_states'], 567)

    def test_a_tool_failure_never_counts_as_a_rejection(self):
        for text in ('Error: Parsing or semantic analysis failed.', 'TLC threw an unexpected exception'):
            with self.subTest(text=text), self.assertRaisesRegex(ValueError, 'analyse the pinned module'):
                formal_controls.outcome(12, log(text), 'tool', expected=formal_controls.CONTROLS[1]['counterexample'])


if __name__ == '__main__':
    unittest.main()
