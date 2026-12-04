"""Keep the upstream fixture and single-decision control reproducible."""

from contextlib import redirect_stderr
from copy import deepcopy
import io
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import p2p_launch
from p2p_launch import p2p_fleet, p2p_wide_pressure


class FleetTests(unittest.TestCase):
    def test_schedule_carries_the_original_clock_and_order(self):
        schedule = json.loads(p2p_fleet.FIXTURE.read_text(encoding='utf-8'))
        self.assertEqual(p2p_fleet.digest(p2p_fleet.FIXTURE), p2p_fleet.FIXTURE_SHA256)
        self.assertEqual((schedule['schema_version'], schedule['seed']), (20, 3))
        self.assertEqual((schedule['config']['scenario_mix'], schedule['config']['n_players']), ('NetworkOnly', 2))
        self.assertEqual((schedule['config']['steps'], schedule['config']['step_dt_ms']), (600, 16))
        self.assertEqual([link[:2] for link in schedule['initial_links']], [[0, 1], [1, 0]])
        self.assertEqual(schedule['events'], [
            [206, {'Block': {'from': 0, 'to': 1, 'blocked': True}}],
            [233, {'Block': {'from': 0, 'to': 1, 'blocked': False}}],
            [350, 'HealAll'],
        ])

    def test_invalid_fleet_arguments_invalidate_only_the_selected_owned_receipt(self):
        with TemporaryDirectory() as directory:
            cache = Path(directory)
            ordinary = cache / 'results/p2p-oracle/receipt.json'
            fleet = cache / 'results/p2p-fleet/receipt.json'
            pressure = cache / 'results/p2p-wide-pressure/receipt.json'
            explicit = cache / 'explicit/receipt.json'
            for path in (ordinary, fleet, pressure, explicit):
                path.parent.mkdir(parents=True)
                path.write_text('{"passed": true}', encoding='utf-8')
            cases = [
                (['--fleet=yes'], fleet, ordinary),
                (['--wide-pressure=yes'], pressure, ordinary),
                (['--fleet', '--seed', '1', '--output', str(explicit.parent)], explicit, fleet),
            ]
            for args, selected, untouched in cases:
                previous = untouched.read_bytes()
                timing = selected.with_name('pressure-timing.json')
                untouched_timing = untouched.with_name(timing.name)
                timing.write_text('{}', encoding='utf-8')
                untouched_timing.write_text('{}', encoding='utf-8')
                with patch.object(p2p_launch, 'CACHE', cache), patch.object(sys, 'argv', ['p2p_launch.py', '--godot', 'godot', *args]):
                    with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as error:
                        p2p_launch.main()
                self.assertEqual(error.exception.code, 2)
                self.assertEqual(json.loads(selected.read_text(encoding='utf-8')), {'passed': False, 'failure': 'invalid_arguments'})
                self.assertFalse(timing.exists())
                self.assertEqual(untouched.read_bytes(), previous)
                self.assertEqual(untouched_timing.read_text(encoding='utf-8'), '{}')

    # Value: protects=reused output provenance; fails_when=a nonpressure launch leaves the old timing; seam=CLI before engine setup.
    def test_nonpressure_launch_invalidates_reused_pressure_output(self):
        with TemporaryDirectory() as directory:
            output = Path(directory)
            receipt = output / 'receipt.json'
            timing = output / 'pressure-timing.json'
            for mode in ('--mesh-only', '--fleet'):
                with self.subTest(mode=mode):
                    receipt.write_text('{"passed": true}', encoding='utf-8')
                    timing.write_text('{}', encoding='utf-8')
                    arguments = ['p2p_launch.py', '--godot', 'godot', '--output', directory, mode]
                    with (patch.object(sys, 'argv', arguments),
                          patch.object(p2p_launch, 'resolve_engine', side_effect=ValueError('engine unavailable')),
                          self.assertRaisesRegex(ValueError, 'engine unavailable')):
                        p2p_launch.main()
                    self.assertFalse(receipt.exists())
                    self.assertFalse(timing.exists())

    def test_control_changes_one_delivery_and_refuses_an_earlier_difference(self):
        operations = [
            {'kind': 'step', 'peer': 0, 'now_us': 0, 'bytes': '01000000'},
            {'kind': 'deliver', 'packet': 0, 'now_us': 16000},
            {'kind': 'poll', 'peer': 1, 'now_us': 16000},
        ]
        records = [
            {'peer': 0, 'index': 0, 'outgoing': [0, 1], 'confirmed_frame': -1, 'requests': []},
            {'peer': 1, 'index': 1, 'outgoing': [2], 'confirmed_frame': 1, 'requests': []},
            {'peer': 1, 'index': 2, 'outgoing': [], 'confirmed_frame': 1, 'requests': []},
        ]
        packets = [{'id': 0, 'from': 0, 'to': 1, 'semantic': {'kind': 'input'}},
                   {'id': 1, 'from': 0, 'to': 1, 'semantic': {'kind': 'input_ack', 'ack_frame': 0}},
                   {'id': 2, 'from': 1, 'to': 0, 'semantic': {'kind': 'input_ack', 'ack_frame': 1}}]
        trace = {'scenario': {'operations': operations}, 'packets': packets, 'records': records}
        replacement = {'kind': 'poll', 'peer': 1, 'now_us': 16000}
        mutated = {'scenario': {'operations': [operations[0], replacement]}, 'packets': packets[:2],
                   'records': [records[0], dict(records[1], confirmed_frame=-1, outgoing=[])]}

        with TemporaryDirectory() as directory, patch.object(p2p_fleet, 'validate') as validate:
            output = Path(directory)
            with patch.object(p2p_fleet, 'observe_godot', return_value=mutated) as observe:
                result = p2p_fleet.delivery_control('fleet', 'godot', trace, trace, 1, output)
            scenario = json.loads((output / 'fleet-control-scenario.json').read_text(encoding='utf-8'))
            self.assertEqual(scenario['operations'], [operations[0], replacement])
            self.assertEqual(result['operation'], 1)
            self.assertEqual(result['original'], operations[1])
            self.assertEqual(observe.call_count, 2)
            self.assertEqual(validate.call_count, 2)

            earlier_record = deepcopy(mutated)
            earlier_record['records'][0]['confirmed_frame'] = 0
            earlier_ack = deepcopy(mutated)
            earlier_ack['packets'][1]['semantic']['ack_frame'] = 1
            for earlier in (earlier_record, earlier_ack):
                with patch.object(p2p_fleet, 'observe_godot', return_value=earlier), self.assertRaisesRegex(
                        ValueError, 'fleet control first divergence 0, expected 1'):
                    p2p_fleet.delivery_control('fleet', 'godot', trace, trace, 1, output)

    def test_poll_cannot_confirm_before_local_input(self):
        profile = json.loads(p2p_wide_pressure.FIXTURE.read_text(encoding='utf-8'))
        trace = {
            'scenario': {
                'players': 8, 'input_width': 64, 'max_prediction': 8, 'delays': profile['delays'],
                'operations': [{'kind': 'poll', 'peer': 0, 'now_us': 0}],
            },
            'records': [{'index': 0, 'peer': 0, 'confirmed_frame': -1}],
        }
        control = p2p_wide_pressure.confirmation_control(trace, profile, 0, 0)
        self.assertEqual(control['diagnostic'], 'wide pressure confirmation exceeds contiguous receipt at operation 0')
        self.assertEqual(control['kind'], 'poll')
        self.assertEqual(trace['records'][0]['confirmed_frame'], -1)

    def test_wide_pressure_cannot_skip_a_local_input_stamp(self):
        profile = json.loads(p2p_wide_pressure.FIXTURE.read_text(encoding='utf-8'))
        operations = [{'kind': 'step', 'peer': peer, 'now_us': 0, 'bytes': p2p_wide_pressure.sample(0, peer)} for peer in range(8)]
        operations.append({'kind': 'step', 'peer': 0, 'now_us': profile['step_us'], 'bytes': p2p_wide_pressure.sample(2, 0)})
        records = [{'index': peer, 'peer': peer, 'frame_before': 0, 'frame_after': 1, 'confirmed_frame': -1, 'requests': []}
                   for peer in range(8)]
        records.append(dict(records[0], index=8, frame_before=2, frame_after=3))
        trace = {'scenario': {'players': 8, 'input_width': 64, 'max_prediction': 8, 'delays': profile['delays'],
                              'operations': operations}, 'records': records}
        with self.assertRaisesRegex(ValueError, 'wide pressure local submission is not contiguous at operation 8'):
            p2p_wide_pressure.confirmed_history(trace, profile)

    def test_wide_pressure_empty_input_cannot_credit_delay_padding(self):
        profile = json.loads(p2p_wide_pressure.FIXTURE.read_text(encoding='utf-8'))
        sender = next(peer for peer, delay in enumerate(profile['delays']) if delay)
        recipient = (sender + 1) % 8
        start = profile['delays'][sender]
        packets = [
            {'from': sender, 'to': recipient, 'semantic': {'kind': 'input', 'start_frame': start, 'frames': []}},
            {'from': recipient, 'to': sender, 'semantic': {'kind': 'input_ack', 'ack_frame': start - 1}},
        ]
        trace = {'scenario': {'players': 8, 'input_width': 64, 'max_prediction': 8, 'delays': profile['delays'],
                              'operations': [{'kind': 'deliver', 'packet': 0, 'now_us': 0}]},
                 'records': [{'index': 0, 'peer': recipient, 'error': None, 'outgoing': [1], 'confirmed_frame': -1}], 'packets': packets}
        with self.assertRaisesRegex(ValueError, 'wide pressure INPUT has no rows at operation 0'):
            p2p_wide_pressure.confirmed_history(trace, profile)


if __name__ == '__main__':
    unittest.main()
