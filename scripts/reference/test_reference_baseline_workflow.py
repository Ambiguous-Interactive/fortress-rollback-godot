"""Value: keep the exported web probes on one leg without losing a check from either leg."""
import importlib.util
import json
import re
import sys
import tempfile
import unittest
from unittest.mock import patch
from pathlib import Path


WORKFLOW = Path(__file__).resolve().parents[2] / '.github/workflows/reference-baseline.yml'
ROOT = Path(__file__).resolve().parents[2]

# The checks each matrix leg must keep, in the order the workflow runs them.
SUITES_CHECKS = ['scripts/reference/package_audit.py', 'scripts/reference/test_package_audit.py',
                 'scripts/reference/signalfish_probe.py', 'scripts/reference/test_godot_runner.py',
                 'scripts/reference/diagnostic_json.py']
TESTS_CHECKS = ['scripts/run_godot_tests.py', '--shard "$shard" --verify-inventory']
MESH_PARTS = [f'p2p-mesh-{n}' for n in range(1, 4)]
# The oracle leg keeps the differential launcher wave; the spectator model and the
# handshake formal check are nightly-tier jobs (scripts/tests/test_workflow_tiers.py).
# The runner's table owns the six upstream comparisons; a dropped entry would silently
# remove its launch from CI, so the table itself is pinned here.
RUNNER_LAUNCHERS = ['queue_launch.py', 'launch.py', 'replay_launch.py',
                    'handshake_launch.py', 'p2p_launch.py', 'drop_history_launch.py']
RUNNER = Path(__file__).resolve().parents[2] / 'scripts/oracle/parallel_launchers.py'


def job_blocks(text):
    """The workflow job blocks, keyed by job name."""
    blocks, name, lines = {}, None, []
    for line in text.splitlines():
        start = re.match(r'^  ([A-Za-z0-9_-]+):\s*$', line)
        if start:
            if name is not None:
                blocks[name] = lines
            name, lines = start.group(1), []
        elif name is not None:
            lines.append(line)
    if name is not None:
        blocks[name] = lines
    return blocks


def job_steps(lines):
    """The steps of a job block, each with its attributes and its command lines."""
    steps, current, attribute = [], None, None
    for line in lines:
        start = re.match(r'^      - ([A-Za-z_]+): (.*)$', line)
        if start:
            current = {'attributes': {start.group(1): start.group(2)}, 'commands': []}
            steps.append(current)
            attribute = None
            continue
        if current is None:
            continue
        entry = re.match(r'^        ([A-Za-z_]+):(?: (.*))?$', line)
        if entry:
            attribute = entry.group(1)
            current['attributes'][attribute] = entry.group(2) or ''
            continue
        nested = re.match(r'^          ([A-Za-z0-9_-]+): (.*)$', line)
        if nested and attribute == 'with':
            current.setdefault('with', {})[nested.group(1)] = nested.group(2)
            continue
        continuation = re.match(r'^          (.*)$', line)
        if continuation and attribute == 'run':
            current['commands'].append(continuation.group(1))
    return steps


def command(step):
    """The full command of a step, including the lines of a block command."""
    return ' '.join([step['attributes'].get('run', '')] + step['commands'])


def godot_steps(text):
    return job_steps(job_blocks(text)['godot'])


def web_probe_conditions(text):
    """The conditions that gate the exported web probes of the engine matrix."""
    return [step['attributes'].get('if') for step in godot_steps(text) if '--web' in command(step)]


def leg_commands(text, part):
    """The commands that the given matrix leg runs."""
    commands = []
    for step in godot_steps(text):
        if step['attributes'].get('if') == f"matrix.part == '{part}'":
            commands.append(command(step))
    return ' '.join(commands)


def shared_leg_commands(text, condition):
    """The commands of every step gated by the given shared matrix condition."""
    return ' '.join(command(step) for step in godot_steps(text) if step['attributes'].get('if') == condition)


class ReferenceBaselineWorkflowTests(unittest.TestCase):
    # Value: protects=native-only oracle jobs avoid unused browser setup; fails_when=setup runs on both legs; seam=workflow text
    def test_browser_dependencies_are_only_installed_for_web_work(self):
        steps = godot_steps(WORKFLOW.read_text(encoding='utf-8'))
        setup = [step for step in steps if step['attributes'].get('uses', '').startswith('actions/setup-node')
                 or 'playwright install-deps' in command(step)]
        self.assertEqual(len(setup), 2)
        for step in setup:
            self.assertEqual(step['attributes'].get('if'), "matrix.part == 'suites'")

    # Value: protects=one exported web probe per pinned engine; fails_when=both legs run it; seam=workflow text
    def test_the_exported_web_probes_run_once_per_pinned_engine(self):
        text = WORKFLOW.read_text(encoding='utf-8')
        self.assertEqual(web_probe_conditions(text), ["matrix.part == 'suites'"])
        steps = [step for step in godot_steps(text) if '--web' in command(step)]
        self.assertEqual(len(steps), 1)
        self.assertIn('--version "${{ matrix.version }}"', command(steps[0]))
        # The mutant runs the exported web probes in both legs again.
        mutant = text.replace("        if: matrix.part == 'suites'\n        run: python3 scripts/reference/godot_smoke.py --web",
                              "        run: python3 scripts/reference/godot_smoke.py --web")
        self.assertNotEqual(mutant, text)
        self.assertNotEqual(web_probe_conditions(mutant), ["matrix.part == 'suites'"])

    def test_godot_lanes_cover_each_pin_and_unit_suite_once(self):
        text = WORKFLOW.read_text()
        block = '\n'.join(job_blocks(text)['godot'])
        self.assertIn('version: ["4.3", "4.7.2"]', block)
        parts = re.search(r'part: \[(.*?)\]', block).group(1).split(', ')
        self.assertCountEqual(parts, ['suites', 'integration', *[f'tests-{n}of3' for n in range(1, 4)],
                                     *[f'oracle-{n}' for n in range(1, 5)], *MESH_PARTS])
        tests = shared_leg_commands(text, "startsWith(matrix.part, 'tests')")
        for check in TESTS_CHECKS + ['shard="${part#tests-}"', '--results ".cache/tests/runner-$version-$part.json"']:
            self.assertIn(check, tests)
        runner = importlib.util.spec_from_file_location('run_godot_tests_under_test', ROOT / 'scripts/run_godot_tests.py')
        module = importlib.util.module_from_spec(runner)
        runner.loader.exec_module(module)
        suites = module.discover('unit')
        hints = module.load_durations(ROOT / 'scripts/unit_suite_seconds.json')
        groups = [module.select_shard(suites, f'{n}of3', hints) for n in range(1, 4)]
        weights = module.suite_weights(suites, hints)
        self.assertTrue(all(groups))
        self.assertLessEqual(max(sum(weights[s] for s in group) for group in groups), sum(weights.values()) / 3 + max(weights.values()))
        executed = [suite for group in groups for suite in group]
        self.assertCountEqual(executed, suites)
        for invalid in ('0/2', '1/', '3/2', 'x/y', '1/2', '0of2', '3of2'):
            with self.subTest(shard=invalid), self.assertRaises(ValueError):
                module.select_shard(suites, invalid)

    def test_sustained_mesh_lanes_cover_every_peer_count_once(self):
        commands = shared_leg_commands(WORKFLOW.read_text(), "startsWith(matrix.part, 'p2p-mesh-')")
        groups = re.findall(r'(p2p-mesh-\d+)\) counts=\(([\d ]+)\) ;;', commands)
        self.assertCountEqual([name for name, _ in groups], MESH_PARTS)
        self.assertCountEqual([int(count) for _, counts in groups for count in counts.split()], range(2, 9))
        for required in ('for players in "${counts[@]}"', 'scripts/run_godot_tests.py --godot "$editor" --category integration',
                         '--suite res://tests/integration/test_peer_sustained_mesh.gd --filter "peers_$players"',
                         '--timeout 120', '--results ".cache/tests/p2p-mesh-$version-$players.json"'):
            self.assertIn(required, commands)

    def test_every_godot_lane_keeps_its_checks_and_editor(self):
        text = WORKFLOW.read_text()
        for check in SUITES_CHECKS:
            self.assertIn(check, leg_commands(text, 'suites'))
        integration = leg_commands(text, 'integration')
        self.assertIn('for case in default_single default_batched readiness_boundary aborted_wait', integration)
        self.assertIn('--category integration --filter "$case"', integration)
        self.assertIn('--category determinism', integration)
        oracles = shared_leg_commands(text, "startsWith(matrix.part, 'oracle-')")
        self.assertIn('scripts/oracle/parallel_launchers.py', oracles)
        self.assertIn('--skip-formal --lane "${part#oracle-}"', oracles)
        self.assertIn('scripts/reference/godot_smoke.py --version "${{ matrix.version }}"', leg_commands(text, 'oracle-4'))
        prepare = shared_leg_commands(text, "matrix.part != 'suites' && matrix.part != 'oracle-4'")
        self.assertIn("prepare_editor(load_manifest(), os.environ['VERSION'])", prepare)

    def test_oracle_lanes_cover_every_comparison_and_p2p_case_once(self):
        sys.path.insert(0, str(RUNNER.parent))
        self.addCleanup(sys.path.remove, str(RUNNER.parent))
        import parallel_launchers
        import p2p_launch
        lanes = parallel_launchers.QUALIFICATION_LANES
        one_shot = [name for lane in lanes for name in lane if name not in ('p2p', 'p2p-wrap')]
        self.assertCountEqual(one_shot, ['p2p-pressure', 'drop-history', 'replay', 'oracle', 'handshake', 'queue', 'sync-floor'])
        self.assertCountEqual([parallel_launchers.LAUNCHERS[name] for name in (*one_shot, 'p2p')],
                              [*RUNNER_LAUNCHERS, 'sync_floor_launch.py', 'p2p_launch.py'])
        self.assertEqual(parallel_launchers.LAUNCHERS['p2p-pressure'], 'p2p_launch.py')
        self.assertEqual(parallel_launchers.LAUNCHERS['p2p-wrap'], 'p2p_wrap_launch.py')
        mesh = [case for lane in lanes if 'p2p' in lane for case in p2p_launch.mesh_partition(lane['p2p'][1])]
        self.assertCountEqual(mesh, p2p_launch.case_names())
        self.assertCountEqual(p2p_launch.mesh_partition('long'),
                              ['mesh_8_mixed_fault_wrap', 'mesh_8_mixed_fault_wrap_width_64'])
        wrap = [case for lane in lanes for case in p2p_launch.wrap_partition(int(lane['p2p-wrap'][1]))]
        self.assertCountEqual(wrap, p2p_launch.p2p_wrap.NAMES)
        self.assertEqual(sum('--include-lifecycle' in lane['p2p-wrap'] for lane in lanes), 1)

    def test_relay_witnesses_share_the_producer_artifact_and_cover_all_cells(self):
        import qualification_transport as transport
        text = WORKFLOW.read_text()
        server = '\n'.join(job_blocks(text)['server'])
        relay = '\n'.join(job_blocks(text)['signalfish'])
        self.assertIn('scripts/reference/signalfish_build_server.py', server)
        self.assertIn('artifact: ${{ steps.publish.outputs.artifact-id }}', server)
        self.assertIn('${{ steps.build.outputs.tool_bin }}/cargo', server)
        self.assertIn('${{ steps.build.outputs.tool_bin }}/rustc', server)
        self.assertIn('.cache/reference/server-build/', server)
        for archive in ('sdk.tar.gz', 'server.tar.gz'):
            self.assertIn('.cache/reference/downloads/' + archive, server)
        self.assertIn('--prepare-browser &', relay)
        self.assertLess(relay.index('wait "$preparing"'), relay.index('Verify transport witnesses'))
        self.assertIn('path: .cache/reference\n', relay)
        self.assertIn('needs: server', relay)
        self.assertIn('artifact-ids: ${{ needs.server.outputs.artifact }}', relay)
        self.assertIn('qualification_transport.py --version "${{ matrix.version }}" --part "${{ matrix.part }}"', relay)
        self.assertIn('--spectator-jobs "${{ (matrix.part == \'admission\' || matrix.part == \'spectator-late\') && \'2\' || \'1\' }}"', relay)
        self.assertIn('version: ["4.3", "4.7.2"]', relay)
        compare_matrix = re.search(r"part: \$\{\{ fromJSON\(inputs.admission_compare && '(.+?)' \|\|\s+'(.+?)'\) \}\}", relay)
        self.assertEqual(json.loads(compare_matrix[1]), ['admission'])
        self.assertCountEqual(json.loads(compare_matrix[2]), transport.PARTS)
        self.assertIn('if: inputs.admission_compare\n', relay)
        self.assertIn('compare_spectator_admission.py --version "${{ matrix.version }}"', relay)
        self.assertIn("inputs.admission_paired_first && '--paired-first'", relay)
        self.assertCountEqual([label for labels in transport.TRANSPORT.values() for label in labels], transport.LABELS)
        self.assertIn('recording-asymmetric', transport.TRANSPORT['clean'])
        self.assertIn('peer-drop-room-after-drop', transport.TRANSPORT['mixed'])
        self.assertCountEqual(transport.SPECTATORS['admission'],
                              ['initial-state', 'room-identity', 'viewer-departure', 'host-departure', 'viewer-replacement', 'host-replacement'])
        self.assertCountEqual(transport.SPECTATORS['spectator-late'],
                              ['healthy', 'delayed-accept', 'spectator_join_failed', 'spectator_left', 'spectator_disconnected', 'lifecycle'])
        self.assertTrue(set(transport.SPECTATORS) <= set(transport.PARTS))
        self.assertIn('online', transport.PARTS)
        self.assertIn('native', transport.PARTS)

    def test_editor_lanes_launch_from_the_command_entry_point(self):
        import qualification_transport as transport
        manifest = transport.load_manifest()
        cases = [('4.3', 'admission', 'signalfish_spectator_live.py', 6), ('4.7.2', 'spectator-late', 'signalfish_spectator_live.py', 6),
                 ('4.7.2', 'native', 'signalfish_native_probes.py', 1)]
        for version, part, launcher, count in cases:
            with (self.subTest(part=part), tempfile.TemporaryDirectory() as temporary,
                  patch.object(transport, 'CACHE', Path(temporary)), patch.object(sys, 'argv', ['qualification_transport.py', '--version', version, '--part', part]),
                  patch.object(transport, 'load_manifest', return_value=manifest), patch.object(transport, 'fetch'),
                  patch.object(transport, 'extract', return_value=Path(temporary) / 'verified-server'),
                  patch.object(transport, 'prepare_editor', return_value=Path(temporary) / 'godot') as prepare,
                  patch.object(transport.subprocess, 'run') as run,
                  patch.object(transport, 'run_spectator_lane') as spectator):
                transport.main()
                prepare.assert_called_once_with(manifest, version)
                commands = [call.args[0] for call in run.call_args_list]
                if part in transport.SPECTATORS:
                    spectator.assert_called_once()
                    lane, arguments, results, pin, jobs, data = spectator.call_args.args
                    self.assertIs(data, manifest)
                    self.assertEqual(lane, part)
                    self.assertEqual((results, pin, jobs), (Path(temporary) / 'results', version, 1))
                    commands.extend([sys.executable, str(transport.REFERENCE / launcher), *command] for command in arguments.values())
                self.assertEqual(len(commands), count)
                self.assertTrue(all(call.kwargs['check'] for call in run.call_args_list))
                signals = []
                replacement_flags = []
                positive_flags = {}
                spectator_options = {'--browser-viewer', '--browser-fault', '--acceptance-delay-ms', '--late-signal'}
                for command in commands:
                    if part == 'spectator-late':
                        output = Path(command[command.index('--output') + 1]).name
                        cell = output.removeprefix(f'spectator-browser-{version}-')
                        if cell in ['healthy', 'delayed-accept', 'lifecycle']:
                            observed = []
                            for index, argument in enumerate(command):
                                option = argument.split('=', 1)[0]
                                if option in spectator_options:
                                    observed.append(argument)
                                    if option != '--browser-viewer' and argument == option:
                                        observed.append(command[index + 1])
                            positive_flags[cell] = observed
                    if '--late-signal' in command:
                        self.assertIn('--browser-viewer', command)
                        self.assertNotIn('--browser-fault', command)
                        signals.append(command[command.index('--late-signal') + 1])
                    if '--browser-fault' in command:
                        fault = command[command.index('--browser-fault') + 1]
                        if fault.endswith('-replacement'):
                            self.assertIn('--browser-viewer', command)
                            replacement_flags.append(fault)
                    self.assertEqual(Path(command[1]).name, launcher)
                    self.assertEqual(command[command.index('--godot') + 1], str(Path(temporary) / 'godot'))
                    self.assertEqual(command[command.index('--server-source') + 1], str(Path(temporary) / 'verified-server'))
                expected = ['spectator_join_failed', 'spectator_left', 'spectator_disconnected'] if part == 'spectator-late' else []
                self.assertCountEqual(signals, expected)
                if part == 'spectator-late':
                    self.assertEqual(positive_flags, {'healthy': ['--browser-viewer'],
                                                      'delayed-accept': ['--browser-viewer', '--browser-fault', 'viewer-departure', '--acceptance-delay-ms', '1500'],
                                                      'lifecycle': ['--browser-viewer', '--browser-fault', 'lifecycle']})
                if part == 'admission':
                    self.assertCountEqual(replacement_flags, ['viewer-replacement', 'host-replacement'])

    # Value: protects=the spectator lanes run two whole cells per wave; fails_when=overlap changes the inventory or exceeds two cells;
    # why_new=the serial entry point does not exercise a wave; seam=lane plan
    def test_spectator_waves_preserve_cell_inventory(self):
        import qualification_transport as transport
        for part, cells in transport.SPECTATORS.items():
            with self.subTest(part=part):
                self.assertEqual(transport.spectator_waves(cells, 1), tuple((cell,) for cell in cells))
                self.assertEqual(transport.spectator_waves(cells, 2), (cells[:2], cells[2:4], cells[4:]))
        self.assertEqual(transport.peak_pages([(1, 3), (2, 4), (2, 3), (3, 5)]), 3)


    # Value: protects=qualification prefetch precedes the leased wave; fails_when=download failure keeps a prior successful lane or dispatches workers;
    # why_new=the mocked CLI inventory only checks lane selection; seam=qualification receipt
    def test_spectator_lane_records_foreground_download_failure(self):
        import qualification_transport as transport

        with tempfile.TemporaryDirectory() as temporary:
            results = Path(temporary)
            output = results / 'spectator-late-4.3'
            output.mkdir()
            receipt = output / 'spectator-lane.json'
            receipt.write_text('{"passed": true}')
            manifest = transport.load_manifest()
            with (patch.object(transport, 'prepare_browser_downloads', side_effect=FileNotFoundError('template unavailable')) as prepare,
                  patch.object(transport, '_run_spectator_lane') as wave):
                with self.assertRaisesRegex(FileNotFoundError, 'template unavailable'):
                    transport.run_spectator_lane('spectator-late', {}, results, '4.3', 2, manifest)
            prepare.assert_called_once_with(manifest, '4.3')
            wave.assert_not_called()
            self.assertEqual(json.loads(receipt.read_text()), {'passed': False, 'failure': 'template unavailable'})

    def test_parallel_browser_preparation_requires_each_pinned_archive(self):
        import qualification_transport as transport
        data = transport.load_manifest()
        for item in ('chromium-', 'linux.x86_64', 'templates'):
            with self.subTest(item=item):
                def fetch_archive(pin, name, *unused):
                    self.assertEqual(pin, data['artifacts'][name])
                    if item in name:
                        raise ValueError('rejected archive ' + name)
                with (patch.object(transport, 'fetch', side_effect=fetch_archive),
                      patch.object(transport, 'web_template_archive', side_effect=fetch_archive)):
                    with self.assertRaisesRegex(ValueError, 'rejected archive'):
                        transport.prepare_browser_archives(data, '4.3', 'x86_64')

    # Value: protects=the published artifacts of every leg; fails_when=the upload step disappears; seam=workflow text
    def test_every_leg_still_publishes_its_artifacts(self):
        uploads = [step for step in godot_steps(WORKFLOW.read_text(encoding='utf-8'))
                   if step['attributes'].get('uses', '').startswith('actions/upload-artifact')]
        self.assertEqual(len(uploads), 1)
        self.assertEqual(uploads[0]['attributes'].get('if'), 'always()')
        self.assertIn('godot-browser-reference-results-${{ matrix.version }}-${{ matrix.part }}', uploads[0]['with'].get('name', ''))
