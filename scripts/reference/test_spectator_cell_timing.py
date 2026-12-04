import unittest
from unittest.mock import patch

from browser import phase_timings


class SpectatorCellTimingTests(unittest.TestCase):
    # Value: protects=every measured microsecond is accounted for; fails_when=repeated spans or sub-microsecond boundaries lose time; seam=monotonic clock
    def test_disjoint_intervals_cover_cell_wall(self):
        with patch.object(phase_timings.time, 'monotonic_ns', side_effect=[50_800, 51_400, 52_100, 53_800, 54_000]):
            clock = phase_timings.SpectatorCellClock()
            clock.enter('input_verification_us')
            clock.enter('export_preparation_us')
            clock.enter('input_verification_us')
            timing = clock.finish()
        wall, phases = timing['witness_wall_us'], timing['cell_phase_us']
        self.assertEqual(phases, dict.fromkeys(clock.PHASES, 0) | {'input_verification_us': 1, 'export_preparation_us': 2})
        self.assertEqual(wall, 3)
        self.assertEqual(sum(phases.values()), wall)

    # Value: protects=lane aggregation rejects overlapping or missing phases; fails_when=cell and process bounds are ignored; seam=lane receipt aggregation
    def test_lane_sums_parallel_cells_and_refuses_inconsistent_clocks(self):
        from qualification_transport import spectator_cell_phase_totals

        phases = dict.fromkeys(phase_timings.SpectatorCellClock.PHASES, 0) | {'browser_execution_us': 2, 'export_preparation_us': 3}
        cell = {'cell_phase_us': phases, 'witness_wall_us': 5, 'export_preparation_us': 3, 'result': {'phase_timings': {'wall_us': 2}}}
        self.assertEqual(spectator_cell_phase_totals([cell, cell], 5), {name: 2 * value for name, value in phases.items()})
        for label, changes in [
            ('lost time', {'witness_wall_us': 4}),
            ('outside lane', {'witness_wall_us': 6, 'cell_phase_us': phases | {'cleanup_us': 1}}),
            ('overlapping browser time', {'result': {'phase_timings': {'wall_us': 3}}}),
            ('overlapping export time', {'export_preparation_us': 4}),
            ('unclassified time', {'cell_phase_us': phases | {'uncategorized_us': 0}}),
        ]:
            with self.subTest(label=label), self.assertRaisesRegex(ValueError, 'does not account for the cell wall'):
                spectator_cell_phase_totals([cell | changes], 5)


class SpectatorAdmissionProofTests(unittest.TestCase):
    # Value: protects=warm comparisons bind fixed provenance and proof paths; fails_when=volatile values block equivalence or stable evidence is ignored;
    # seam=comparison proof inventory
    def test_proof_comparison_allows_fresh_runtime_values(self):
        from compare_spectator_admission import proof_inventory
        from signalfish_spectator_live import comparison_configuration

        common = dict(sources={'engine': 'one'}, server_source={'Cargo.lock': 'two'}, template_artifacts={'web': 'three'},
                      sdk_revision='sdk', server_revision='server', logs={'browser.log': 'four'}, generated_import_metadata=['sdk/client.gd.uid'],
                      authored_before_import={'sdk/client.gd': 'five', 'addon/runtime.gd': 'authored script', 'addon/runtime.gd.uid': 'authored UID'})
        executed = {'project': 'one', 'runtime': 'two', 'server_config': 'three', 'web_export/index.pck': 'four', 'sdk/client.gd': 'five', 'sdk/client.gd.uid': 'six'}
        executed.update({'addon/runtime.gd': 'authored script', 'addon/runtime.gd.uid': 'authored UID'})
        server = {'port': 20, 'session': {'enable_webrtc': False}}
        runtime = {'key': 'value', 'endpoint': 'ws://127.0.0.1:20/v3/ws', 'control': 'http://127.0.0.1:22', 'browser_fault': 'viewer-replacement'}
        configuration = comparison_configuration(server, runtime)
        report = common | {'executed': executed, 'comparison_configuration_sha256': configuration}
        fresh = report | {'executed': executed | {'runtime': 'new', 'server_config': 'other', 'web_export/index.pck': 'fresh', 'sdk/client.gd.uid': 'generated'},
                          'logs': {'browser.log': 'updated'},
                          'comparison_configuration_sha256': comparison_configuration(server | {'port': 21},
                                                                                      runtime | {'key': 'fresh', 'control': 'http://127.0.0.1:23'})}
        self.assertEqual(proof_inventory(report), proof_inventory(fresh))
        with self.assertRaisesRegex(ValueError, 'import metadata differs'):
            proof_inventory(report | {'generated_import_metadata': ['addon/runtime.gd.uid', 'sdk/client.gd.uid']})
        for label, changes in [
            ('tool bytes', {'sources': {'engine': 'other'}}),
            ('staged source bytes', {'executed': executed | {'project': 'other'}}),
            ('authored UID bytes', {'executed': executed | {'addon/runtime.gd.uid': 'other'}}),
            ('server config', {'comparison_configuration_sha256': comparison_configuration(server | {'session': {'enable_webrtc': True}}, runtime)}),
            ('runtime config', {'comparison_configuration_sha256': comparison_configuration(server, runtime | {'browser_fault': None})}),
            ('server route', {'comparison_configuration_sha256': comparison_configuration(server, runtime | {'endpoint': 'wss://127.0.0.1:20/v3/ws'})}),
            ('control route', {'comparison_configuration_sha256': comparison_configuration(server, runtime | {'control': 'http://127.0.0.1:22/other'})}),
            ('missing output', {'executed': {key: value for key, value in executed.items() if key != 'web_export/index.pck'}}),
            ('missing log', {'logs': {}}),
        ]:
            with self.subTest(label=label):
                self.assertNotEqual(proof_inventory(report), proof_inventory(fresh | changes))


if __name__ == '__main__':
    unittest.main()
