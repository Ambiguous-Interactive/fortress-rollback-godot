import copy
import json
from pathlib import Path
import unittest
from unittest.mock import patch

from session_config_launch import SUITE, compare, observed_godot


def observations():
    rust = {
        'defaults': {
            'players': 2, 'prediction': 8, 'check_distance': 2, 'input_delay': 0, 'queue': 128,
            'snapshot_slots': 9, 'dense_snapshots': True, 'checksum_interval': 60, 'checksum_history': 32,
        },
        'bounds': {
            'queue_minimum': 2, 'raw_delay_maximum': 1, 'raw_delay_rejection': 'FrameDelayTooLarge',
            'session_delay_118': 118, 'session_delay_119': 119, 'session_delay_120': 'max_prediction + input_delay',
            'lockstep_prediction': 0, 'lockstep_history': 1, 'prediction_128': 128, 'prediction_129': 129,
            'check_distance_below_window': 7, 'check_distance_at_window': 'CheckDistanceTooLarge',
            'checksum_interval_off': True, 'checksum_interval_one': True, 'checksum_interval_zero_as_on': 'desync_detection.interval',
            'checksum_history_zero': 'max_checksum_history', 'checksum_history_one': True, 'checksum_history_4097': True,
        },
    }
    godot = copy.deepcopy(rust)
    godot['defaults']['checksum_history'] = 128
    godot['bounds'].update(
        raw_delay_rejection='invalid_queue_configuration',
        session_delay_119='invalid_session_configuration',
        session_delay_120='invalid_session_configuration',
        prediction_129='invalid_session_configuration',
        check_distance_at_window=8,
        checksum_interval_zero_as_on='disabled',
        checksum_history_zero='invalid_lifecycle_options',
        checksum_history_4097=False,
    )
    return rust, godot


class SessionConfigurationLaunchTests(unittest.TestCase):
    # Value: protects=exact comparison receipts; fails_when=both runtimes omit a field or accept drift; why_new=launcher validator; seam=reports
    def test_compare_complete_observations(self):
        self.assertEqual(compare(*observations()), 27)

    def test_compare_rejects_malformed_observations(self):
        for change, field, value, message in (
            ('omit_both', 'prediction', None, r"missing \['prediction'\]"),
            ('add_both', 'extra', 1, r"unexpected \['extra'\]"),
            ('change_godot', 'checksum_history', 64, r'defaults\.checksum_history'),
            ('change_godot', 'dense_snapshots', 1, r'defaults\.dense_snapshots'),
        ):
            with self.subTest(change=change, field=field), self.assertRaisesRegex(ValueError, message):
                rust, godot = observations()
                if change == 'omit_both':
                    del rust['defaults'][field], godot['defaults'][field]
                elif change == 'add_both':
                    rust['defaults'][field] = godot['defaults'][field] = value
                else:
                    godot['defaults'][field] = value
                compare(rust, godot)

    # Value: protects=one frame-zero observation per case; fails_when=missing cases or duplicate states produce a report; why_new=launcher extraction; seam=native receipt
    def test_extracts_only_complete_frame_zero_observations(self):
        _, godot = observations()
        records = [{'case': case, 'runs': [{'states': [{'frame': 0, 'bytes': json.dumps(value).encode().hex()}]}]}
                   for case, value in godot.items()]
        receipt = {'runs': [{'result': {'records': records}}]}
        arguments = (receipt, Path('native.json'), 'candidate', '4.3.stable', {'sha256': 'pinned'})
        cases = {(SUITE, case) for case in godot}
        with patch('session_config_launch.native_cases', return_value=cases) as confirmed:
            self.assertEqual(observed_godot(*arguments), godot)
            confirmed.return_value = {(SUITE, 'defaults')}
            with self.assertRaisesRegex(ValueError, 'did not complete both configuration cases'):
                observed_godot(*arguments)
            confirmed.return_value = cases
            records[0]['runs'][0]['states'] *= 2
            with self.assertRaisesRegex(ValueError, 'observation missing or duplicated'):
                observed_godot(*arguments)


if __name__ == '__main__':
    unittest.main()
