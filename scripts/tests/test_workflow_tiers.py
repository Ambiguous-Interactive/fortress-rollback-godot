"""Tier composition of the GitHub workflows: gate on every push, qualify on main, nightly axes.

Value: the three-tier CI model keeps every existing gate somewhere while making the
per-push path fast. A workflow edit that loses an axis from every tier, puts the
Firefox axis or the Java model checks back on the per-push path, drops the retry
wrapper from any package acquisition, or removes the pre-push cancel behavior
fails here. The full engine-job checks stay in
``scripts/reference/test_reference_baseline_workflow.py``; this file owns which
jobs run in which tier.
"""
import json
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
WORKFLOWS = ROOT / '.github/workflows'
GATE = WORKFLOWS / 'gate.yml'
QUALIFY = WORKFLOWS / 'reference-baseline.yml'
NIGHTLY = WORKFLOWS / 'nightly.yml'
DEVCONTAINER = WORKFLOWS / 'devcontainer.yml'
LLM_LINT = WORKFLOWS / 'llm-lint.yml'
HANDSHAKE = ROOT / 'scripts/oracle/handshake_launch.py'
PARALLEL = ROOT / 'scripts/oracle/parallel_launchers.py'

# Package-acquisition commands whose failure class (#349 APT mirror hangs) needs
# the bounded retry wrapper. Counts are per workflow file.
ACQUISITION = re.compile(r'\binstall-deps\b|apt-get install -y')
QUALIFY_ACQUISITIONS = 4
NIGHTLY_ACQUISITIONS = 7
# The qualify ownership matrix keeps the whole Chromium axis: both engine pins,
# both phases, five minimum-pin parts and four current-pin parts.
QUALIFY_CHROMIUM_PARTS = 18
# The nightly ownership matrix owns the Firefox axis with the same shape.
NIGHTLY_FIREFOX_PARTS = 16


def read(path: Path) -> str:
    return path.read_text(encoding='utf-8')


def job_blocks(text):
    """The workflow job blocks, keyed by job name (same seam as the qualify contract)."""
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


def acquisition_commands(text):
    return [line.strip() for line in text.splitlines() if ACQUISITION.search(line)]


def active_lines(text):
    """The workflow text without full-line YAML comments, so a commented-out
    trigger cannot satisfy (or evade) a presence or absence assertion."""
    return '\n'.join(line for line in text.splitlines() if not line.lstrip().startswith('#'))


class WorkflowTierTests(unittest.TestCase):

    def test_relay_server_workflows_use_the_verified_manifest_source(self):
        for path, job_name in ((QUALIFY, 'server'), (NIGHTLY, 'signalfish')):
            with self.subTest(workflow=path.name):
                job = '\n'.join(job_blocks(active_lines(read(path)))[job_name])
                self.assertNotRegex(job, r'signal-fish-server-(?:[0-9a-f]{40}|\*)')
                steps = {}
                for step in job.split('      - name: ')[1:]:
                    name, _, body = step.partition('\n')
                    steps[name] = body
                pinned = steps['Verify the pinned sources and name the server build cache']
                self.assertLess(pinned.index('python3 scripts/reference/fetch.py'), pinned.index("jq -er '.sources.server.root' docs/reference/pins.json"))
                self.assertIn('sha256sum "$server_source/Cargo.lock"', pinned)
                self.assertIn('echo "source=$server_source" >> "$GITHUB_OUTPUT"', pinned)
                build = steps['Build the pinned local SignalFish server']
                self.assertIn('SERVER_SOURCE: ${{ steps.pinned.outputs.source }}', build)
                self.assertIn('--source "$SERVER_SOURCE"', build)
                if path == NIGHTLY:
                    witness = steps['Verify real browser WebRTC on the pinned engine']
                    self.assertIn('SERVER_SOURCE: ${{ steps.pinned.outputs.source }}', witness)
                    self.assertIn('--server-source "$SERVER_SOURCE"', witness)

    # Value: protects=bounded Web setup and browser inventory; fails_when=setup shares room budget or loses dependencies; seam=workflow shell
    def test_native_web_setup_is_bounded_and_preserves_dependencies(self):
        workflow = active_lines(read(WORKFLOWS / 'gdextension-experiment.yml'))
        steps = workflow.split('      - name: ')

        def named_step(name):
            return next((step for step in steps if step.startswith(name + '\n')), '')

        acquire = named_step('Install native Web browser dependencies')
        download = named_step('Install pinned native Web browsers')
        room_dependencies = named_step('Install native SignalFish room dependencies')
        exported = named_step('Run exported match and both controls')
        qualify = named_step('Qualify the playable native SignalFish rooms')
        for step in (acquire, download, room_dependencies):
            self.assertIn("if: matrix.target == 'web'", step)
            self.assertRegex(step, r'timeout-minutes: (?:[1-9]|10)\n')
        self.assertIn("&& env.BROWSER_PAIR != 'chromium'", room_dependencies)
        self.assertIn('npm install --prefix "$RUNNER_TEMP/browsers" playwright@1.64.1', acquire)
        self.assertIn('playwright" install chromium firefox webkit', download)
        order = [steps.index(step) for step in (acquire, download, exported, room_dependencies, qualify)]
        self.assertEqual(order, sorted(order))
        self.assertNotIn('install --with-deps', workflow)
        self.assertNotIn('apt-get install', acquire)
        self.assertNotIn('apt-get install', qualify)
        script = acquire.split('        run: |\n', 1)[1]
        room_script = room_dependencies.split('        run: |\n', 1)[1]
        mock = r'''
sudo() {
    printf 'sudo %s\n' "$*"
    [[ "$FAIL_STEP" != mirrors || "$*" != *prepare_ubuntu_apt.sh* ]]
}
bash() {
    printf 'bash %s\n' "$*"
    [[ "$FAIL_STEP" != packages || "$*" != *install-deps* ]]
}
npm() { printf 'npm %s\n' "$*"; }
xdotool() { :; }
'''
        for profile, packages, failure in (
            ('chromium', [], ''), ('chromium-webkit', ['coturn'], ''),
            ('firefox', ['coturn', 'xdotool'], ''), ('firefox', [], 'mirrors'), ('firefox', [], 'packages'),
        ):
            with self.subTest(profile=profile, failure=failure):
                commands = mock + script + (room_script if profile != 'chromium' else '')
                result = subprocess.run(['bash', '-eu', '-c', commands], capture_output=True, text=True,
                                        env={'BROWSER_PAIR': profile, 'RUNNER_TEMP': '/runner', 'FAIL_STEP': failure, 'GITHUB_ENV': '/dev/null'})
                self.assertEqual(result.returncode, int(bool(failure)), result.stderr)
                calls = result.stdout.splitlines()
                self.assertIn('prepare_ubuntu_apt.sh', calls[0])
                wrapped = 'bash scripts/reference/retry_apt_fetch.sh /runner/browsers/node_modules/.bin/playwright install-deps chromium firefox webkit'
                self.assertEqual(calls.count(wrapped), int(failure != 'mirrors'))
                self.assertEqual([line.rsplit(' ', 1)[-1] for line in calls if 'apt-get install -y ' in line], packages)

    def test_native_browser_dispatch_can_focus_one_room(self):
        workflow = active_lines(read(WORKFLOWS / 'gdextension-experiment.yml'))
        self.assertRegex(workflow, r"cell:\n +description: .+\n +type: choice\n +default: all")
        self.assertIn("format(' / {0}', inputs.cell)", workflow.partition('\non:')[0])
        declared = re.search(r'^ +options: \[all, (.+)\]$', workflow, re.MULTILINE)
        self.assertIsNotNone(declared)
        runner = ROOT / 'scripts/reference/native_online_probe.py'
        help_text = subprocess.check_output([sys.executable, str(runner), '--help'], text=True)
        choices = re.search(r'--cell \{([^}]+)\}', help_text)
        self.assertIsNotNone(choices)
        self.assertCountEqual(re.findall(r"'([^']+)'", declared[1]), choices[1].split(','))
        platform = '\n'.join(job_blocks(workflow)['platform'])
        self.assertIn("inputs.cell && inputs.cell != 'all' || inputs.qualification", platform)
        self.assertIn("NATIVE_BROWSER_CELL: ${{ inputs.cell }}", platform)
        selector = platform.split('          cell_args=()', 1)[1].split('      - uses:', 1)[0]
        selector = selector.replace('${{ matrix.version }}', '4.3')
        run = 'xvfb-run() { printf "%s\\n" "$@"; }\ncell_args=()' + selector
        for cell in ('', 'all', 'relay:8', 'mesh-startup:4'):
            with self.subTest(cell=cell):
                result = subprocess.run(
                    ['bash', '-eu', '-c', run],
                    env={'NATIVE_BROWSER_CELL': cell, 'BROWSER_PAIR': 'firefox', 'output': 'test-output'},
                    check=True, capture_output=True, text=True,
                )
                arguments = result.stdout.splitlines()
                self.assertEqual(arguments[arguments.index('--browser-pair') + 1], 'firefox')
                expected = [] if cell in ('', 'all') else [cell]
                self.assertEqual([value for flag, value in zip(arguments, arguments[1:]) if flag == '--cell'], expected)
                self.assertEqual(arguments.count('--cell'), len(expected))

    # Value: protects=hosted trace provenance; fails_when=wrong server or an unsupported room is run; why_new=cell control only checks room args; seam=workflow shell
    def test_native_browser_dispatch_selects_traced_server(self):
        workflow = active_lines(read(WORKFLOWS / 'gdextension-experiment.yml'))
        steps = workflow.split('    steps:\n', 1)[1]
        self.assertTrue(steps.startswith('      - name: Validate native relay inputs\n'))
        validation = steps.split('      - uses:', 1)[0]
        self.assertNotRegex(validation, r'(?m)^        if:')
        guard = validation.split('        run: |\n', 1)[1]
        step = workflow.split('      - name: Qualify the playable native SignalFish rooms\n')[1].split('      - uses:', 1)[0]
        self.assertIn('fromJSON((inputs.relay_trace ||', workflow)
        self.assertIn('NATIVE_RELAY_TRACE: ${{ inputs.relay_trace }}', workflow)
        self.assertIn('NATIVE_RELAY_RECEIVE: ${{ inputs.relay_receive }}', workflow)
        artifact_root = '.cache/native-experiment/${{ matrix.version }}/${{ matrix.target }}'
        for artifact in ('native-online-trace/build-receipt.json', 'native-online-trace/build.log', 'native-online/*.json', 'native-online/*.log'):
            self.assertIn(f'{artifact_root}/{artifact}', workflow)
        script = step.split('        run: |\n', 1)[1]
        tools = r"""
python() {
    printf '%s\n' "$@"
    if [[ "$1" == */signalfish_build_trace_server.py && "$FAIL_BUILD" == true ]]; then return 7; fi
}
jq() { printf '%s\n' pin; }
node() { printf '%s\n' browser; }
rustup() { printf '%s\n' cargo; }
sudo() { :; }
xdotool() { :; }
xvfb-run() { printf 'room-arg:%s\n' "$@"; }
"""
        cases = (
            ('4.3', 'chromium', '', 'all', '', 0, None),
            ('4.3', 'chromium', 'false', 'relay:8', 'none', 0, None),
            ('4.3', 'chromium', 'true', 'relay:2', 'none', 0, None),
            ('4.7.2', 'chromium-firefox', 'true', 'relay:4', '', 0, None),
            ('4.7.2', 'firefox', 'true', 'relay:8', '', 0, None),
            ('4.3', 'chromium', 'true', 'relay:4', 'chromium-frames', 0, None),
            ('4.7.2', 'chromium-firefox', 'true', 'relay:8', 'chromium-frames', 0, None),
            ('4.3', 'firefox', 'true', 'relay:8', 'firefox-frames', 0, None),
            ('4.7.2', 'chromium-firefox', 'true', 'relay:8', 'firefox-frames', 0, None),
            ('4.7.2', 'firefox-webkit', 'true', 'relay:4', 'firefox-frames', 0, None),
            ('4.3', 'chromium', 'true', 'all', '', 1, 'Relay tracing requires an explicit relay cell.'),
            ('4.3', 'chromium', 'true', 'mesh:8', 'chromium-frames', 1, 'Relay tracing requires an explicit relay cell.'),
            ('4.3', 'chromium', 'false', 'relay:8', 'chromium-frames', 1, 'Relay receive tracing requires relay_trace.'),
            ('4.3', 'firefox', 'true', 'relay:8', 'chromium-frames', 1, 'Receive tracing mode does not support this browser profile.'),
            ('4.3', 'chromium', 'true', 'relay:8', 'firefox-frames', 1, 'Receive tracing mode does not support this browser profile.'),
            ('4.3', 'firefox', 'true', 'relay:8', 'unknown', 1, 'Receive tracing mode does not support this browser profile.'),
            ('4.7.2', 'firefox', 'true', 'relay:8', 'firefox-frames', 7, None),
        )
        for version, pair, trace, cell, receive, exit_code, error in cases:
            with self.subTest(version=version, pair=pair, trace=trace, cell=cell, receive=receive, exit_code=exit_code):
                qualified_step = script.replace('${{ matrix.version }}', version)
                result = subprocess.run(
                    ['bash', '-eu', '-c', tools + guard + qualified_step],
                    env={'BROWSER_PAIR': pair, 'NATIVE_BROWSER_CELL': cell, 'NATIVE_RELAY_TRACE': trace,
                         'NATIVE_RELAY_RECEIVE': receive, 'FAIL_BUILD': str(exit_code == 7).lower()},
                    capture_output=True, text=True,
                )
                self.assertEqual(result.returncode, exit_code, result.stderr)
                calls = result.stdout.splitlines()
                if error:
                    self.assertEqual(calls, [])
                    self.assertIn(error, result.stderr)
                    continue
                traced = trace == 'true'
                self.assertEqual('scripts/reference/signalfish_build_server.py' in calls, not traced)
                self.assertEqual('scripts/reference/signalfish_build_trace_server.py' in calls, traced)
                room_argv = [line.removeprefix('room-arg:') for line in calls if line.startswith('room-arg:')]
                if exit_code:
                    self.assertEqual(room_argv, [])
                    continue
                room_root = f'.cache/native-experiment/{version}/web'
                expected = ['-a', '-s', '-screen 0 1920x1080x24', 'python', 'scripts/reference/native_online_probe.py',
                            '--version', version, '--addon', f'{room_root}/addon.zip',
                            '--browser-pair', pair, '--output', f'{room_root}/native-online']
                if cell not in ('', 'all'):
                    expected.extend(['--cell', cell])
                if traced:
                    expected.extend(['--relay-trace-server', f'{room_root}/native-online-trace/build-receipt.json'])
                if receive not in ('', 'none'):
                    expected.append(f'--trace-{receive}')
                self.assertEqual(room_argv, expected)

    def test_native_release_controls_keep_all_attempts_after_a_room_failure(self):
        workflow = active_lines(read(WORKFLOWS / 'gdextension-experiment.yml'))
        self.assertRegex(workflow, r'release_controls:\n +description: .+\n +type: boolean\n +default: false')
        guard = workflow.split('    steps:\n', 1)[1].split('        run: |\n', 1)[1].split('      - uses:', 1)[0]
        step = workflow.split('          cell_args=()', 1)[1].split('      - uses:', 1)[0].replace('${{ matrix.version }}', '4.7.2')
        mock = r"""
xvfb-run() {
    printf '%s\n' "$*"
    [[ "$*" != *'--output test-output/native-online' ]]
}
"""
        for pair, cell, trace, allowed in (
            ('firefox', 'relay:8', 'false', True),
            ('chromium', 'relay:8', 'false', False),
            ('firefox', 'relay:4', 'false', False),
            ('firefox', 'relay:8', 'true', False),
        ):
            with self.subTest(pair=pair, cell=cell, trace=trace):
                env = {'NATIVE_BROWSER_CELL': cell, 'BROWSER_PAIR': pair,
                       'NATIVE_RELAY_TRACE': trace, 'NATIVE_RELEASE_CONTROLS': 'true', 'output': 'test-output'}
                result = subprocess.run(['bash', '-eu', '-c', mock + guard + '\ntrace_args=(); cell_args=()' + step],
                                        env=env, capture_output=True, text=True)
                self.assertEqual(result.returncode, 1)
                calls = result.stdout.splitlines()
                if not allowed:
                    self.assertEqual(calls, [])
                    self.assertIn('Release controls require an untraced Firefox relay:8 cell.', result.stderr)
                    continue
                self.assertEqual(len(calls), 5)
                for call, arguments in zip(calls, (
                    'firefox --cell relay:8 --output test-output/native-online',
                    'firefox --cell relay:4 --output test-output/native-release-controls/firefox-4',
                    'chromium --cell relay:8 --output test-output/native-release-controls/chromium-8',
                    'firefox --cell relay:8 --release-delay delivery --output test-output/native-release-controls/delivery',
                    'firefox --cell relay:8 --release-delay continuation --output test-output/native-release-controls/continuation',
                ), strict=True):
                    self.assertTrue(call.endswith('--browser-pair ' + arguments), call)
                    self.assertIn('--version 4.7.2 --addon test-output/addon.zip', call)

    def test_reference_tiers_have_no_pull_request_trigger(self):
        # The Gate workflow owns per-push and pull-request runs and the merge
        # queue's grouped candidates; the qualify and nightly tiers trigger on
        # merges, schedules and explicit dispatches only. The devcontainer
        # build intentionally keeps its pull_request trigger outside the tier
        # model. Assertions read active workflow lines only: a commented-out
        # trigger neither satisfies nor evades them.
        gate = active_lines(read(GATE))
        self.assertIn('pull_request:', gate)
        # The queue requires the Gate checks on grouped merge candidates; a
        # missing merge_group trigger would leave the queue hanging forever.
        self.assertIn('merge_group:', gate)
        # Feature branches verify through their pull_request run; a push
        # trigger on every branch would run the whole gate twice per change.
        self.assertRegex(gate, r'on:\n\s+push:\n\s+branches: \[main\]')
        for path in (NIGHTLY,):
            with self.subTest(workflow=path.name):
                self.assertNotIn('pull_request:', active_lines(read(path)))
        self.assertFalse(LLM_LINT.exists(), 'the harness checks moved into gate.yml')

    def test_gate_jobs_cover_harness_changed_unit_and_controls(self):
        text = read(GATE)
        blocks = job_blocks(text)
        for job in ('harness', 'unit-fast', 'controls', 'detect'):
            with self.subTest(job=job):
                self.assertIn(job, blocks)
        # The harness job keeps every llm-lint check so the absorbed workflow loses nothing.
        harness = '\n'.join(blocks['harness'])
        for check in ('check_llm_file_lengths.py', 'generate_llm_index.py --check',
                      'generate_skill_stubs.py --check', 'lint_llm_instructions.py',
                      'make lint-source', 'make lint-gd', 'make compile-gd', 'make test-llm', 'make suite-inventory'):
            with self.subTest(check=check):
                self.assertIn(check, harness)
        detect = '\n'.join(blocks['detect'])
        worker = '\n'.join(blocks['unit-part'])
        verdict = '\n'.join(blocks['unit-fast'])
        self.assertIn('fetch-depth: 0', detect)
        self.assertIn('scripts/reference/check_pin_reviews.py --base "$BASE"', detect)
        self.assertIn('scripts/unit_gate.py plan --base "$BASE"', detect)
        self.assertIn("if: github.event_name != 'merge_group' &&", worker)
        self.assertIn('scripts/unit_gate.py run --part "$PART"', worker)
        self.assertIn("needs: [detect, unit-part, qualify]", verdict)
        self.assertIn("if: always()", verdict)
        self.assertIn('test "$QUALIFIED" = success', verdict)
        self.assertIn('scripts/unit_gate.py verify', verdict)
        self.assertIn('merge-multiple: true', verdict)
        self.assertIn('path: .cache/tests/gate-unit-part-${{ matrix.part }}.json', worker)
        self.assertIn('set -o pipefail', verdict)
        self.assertNotIn('4.7.2', worker)
        workers = '\n'.join(blocks['control-work'])
        self.assertIn("needs.detect.outputs.scripts == 'true'", workers)
        self.assertIn("github.event_name == 'merge_group'", workers)
        self.assertIn('family: [reference, oracle]', workers)
        self.assertIn('make test-${{ matrix.family }}', workers)
        controls = '\n'.join(blocks['controls'])
        self.assertIn('needs: [detect, control-work]', controls)
        self.assertIn('if: always()', controls)
        self.assertIn('test "$WORK" = success', controls)

    def test_gate_base_resolution_fails_closed(self):
        detect = '\n'.join(job_blocks(read(GATE))['detect'])
        for source in ('github.event.pull_request.base.sha', 'github.event.merge_group.base_sha', 'github.event.before'):
            self.assertIn(source, detect)
        self.assertIn('0000000000000000000000000000000000000000', detect)
        self.assertIn('base="unavailable"', detect)
        self.assertIn('.github/actions', detect)
        self.assertIn('scripts=true', detect)
        self.assertIn('set -o pipefail', detect)

    def test_gate_cancels_superseded_runs(self):
        text = read(GATE)
        self.assertIn('concurrency:', text)
        self.assertIn('cancel-in-progress: ${{ github.event_name == \'pull_request\' }}', text)
        devcontainer = read(DEVCONTAINER)
        self.assertIn('concurrency:', devcontainer)
        self.assertIn('cancel-in-progress: ${{ github.event_name == \'pull_request\' }}', devcontainer)

    def test_qualify_drops_the_moved_axes(self):
        text = read(QUALIFY).lower()
        for moved in ('firefox', 'xvfb', 'java', 'spectator_launch', 'schedule:', 'push:'):
            with self.subTest(moved=moved):
                self.assertNotIn(moved, text)
        # Group candidates call the same matrix the dispatch entry point runs.
        self.assertIn('workflow_call:', active_lines(read(QUALIFY)))
        self.assertIn('workflow_dispatch:', active_lines(read(QUALIFY)))
        self.assertNotIn('pull_request:', active_lines(read(QUALIFY)))
        self.assertNotIn('merge_group:', active_lines(read(QUALIFY)))
        self.assertEqual(len(re.findall(r'^\s*- \{version: "[^"]+", browser: chromium,', text, re.MULTILINE)), QUALIFY_CHROMIUM_PARTS)
        self.assertIn('pair: [chromium]', text)
        self.assertIn("--skip-formal", text)
        self.assertNotIn('--formal off', text)

    def test_qualification_summary_gates_the_merge_queue(self):
        gate = job_blocks(read(GATE))
        caller = '\n'.join(gate['qualify'])
        self.assertIn("if: github.event_name == 'merge_group'", caller)
        self.assertIn('uses: ./.github/workflows/reference-baseline.yml', caller)
        summary = '\n'.join(gate['qualification'])
        for fragment in ('name: Qualification summary', 'needs: [controls, qualify]', 'if: always()',
                         'test "$CONTROLS" = success', 'test "$MATRIX" = success'):
            self.assertIn(fragment, summary)
        blocks = job_blocks(read(QUALIFY))
        dispatch = '\n'.join(blocks['contracts'])
        self.assertIn("if: github.event_name == 'workflow_dispatch'", dispatch)
        for family in ('reference', 'oracle'):
            self.assertIn(f'make test-{family}', dispatch)
        verify = '\n'.join(blocks['qualification'])
        self.assertIn('if: always()', verify)
        declared_jobs = set(re.findall(r'^  ([a-z][a-z-]+):$', read(QUALIFY).split('\njobs:\n', 1)[1], re.MULTILINE))
        needs = re.search(r'needs: \[([^\]]+)\]', verify).group(1).split(', ')
        self.assertCountEqual(needs, declared_jobs - {'qualification'})
        self.assertTrue({'contracts', 'rust', 'ownership', 'godot', 'server', 'signalfish'}.issubset(needs))
        self.assertIn('toJSON(needs)', verify)
        self.assertIn('all(to_entries[]; .value.result == (if .key == "contracts" then $contracts else "success" end))', verify)

    def test_gate_acquires_no_system_packages(self):
        # The fast tier is pure Python plus the manifest-fetched editor: an apt
        # or Playwright acquisition added to the gate must be a deliberate tier
        # change that updates this pin and gains the retry wrapper below.
        text = read(GATE)
        self.assertEqual(acquisition_commands(text), [], acquisition_commands(text))

    def test_qualify_and_nightly_acquisitions_keep_the_retry_wrapper(self):
        for path, expected in ((QUALIFY, QUALIFY_ACQUISITIONS), (NIGHTLY, NIGHTLY_ACQUISITIONS)):
            text = read(path)
            commands = acquisition_commands(text)
            with self.subTest(workflow=path.name, count=len(commands)):
                self.assertEqual(len(commands), expected, commands)
            for command in commands:
                with self.subTest(workflow=path.name, command=command):
                    self.assertIn('scripts/reference/retry_apt_fetch.sh', command, command)

    def test_every_acquisition_job_prepares_the_apt_mirror(self):
        # jobs.md: an APT mirror hang consumed the whole job budget before
        # verification started; every job that installs packages must prepare the
        # mirror list first (the gate installs nothing).
        for path in (GATE, QUALIFY, NIGHTLY):
            text = read(path)
            for name, block in job_blocks(text).items():
                joined = '\n'.join(block)
                if ACQUISITION.search(joined):
                    with self.subTest(workflow=path.name, job=name):
                        self.assertIn('prepare_ubuntu_apt.sh', joined)

    def test_nightly_owns_the_moved_axes(self):
        text = read(NIGHTLY)
        self.assertIn('schedule:', text)
        self.assertIn('workflow_dispatch:', text)
        self.assertNotIn('pull_request:', text)
        self.assertEqual(len(re.findall(r'^\s*- \{version: "[^"]+", browser: firefox,', text, re.MULTILINE)), NIGHTLY_FIREFOX_PARTS)
        transport = '\n'.join(job_blocks(text)['signalfish'])
        self.assertIn('["firefox", "chromium-firefox"]', transport)
        self.assertIn('nightly-signalfish-${{ matrix.pair }}-results-${{ matrix.version }}-${{ matrix.part }}', transport)
        self.assertIn('--browser-pair "$BROWSER_PAIR"', transport)
        self.assertIn('spectator_launch.py', text)
        self.assertIn('handshake_launch.py', text)
        # The four registered upstream TLA+ controls execute in the model job on
        # both pins; the inventory registers them, so a removal is a lost gate.
        models = '\n'.join(job_blocks(text)['models'])
        self.assertIn('scripts/oracle/formal_controls.py', models)
        self.assertIn('nightly-formal-controls-${{ matrix.version }}', models)
        # The results directory uploads with `if: always()`; a failed run must not
        # publish a receipt left by an earlier one, and a launcher that loses the
        # output lock cannot invalidate it itself.
        step = models.split('      - name: Reproduce the four registered upstream TLA+ controls', 1)[1].split('      - name: ', 1)[0]
        self.assertLess(step.index('rm -f'), step.index('scripts/oracle/formal_controls.py'))        # Nightly runs the formal model check (default on); the flag that skips it
        # must never appear in the nightly invocation.
        self.assertNotIn('--formal off', text)
        for name, block in job_blocks(text).items():
            joined = '\n'.join(block)
            if ACQUISITION.search(joined):
                with self.subTest(job=name):
                    self.assertIn('prepare_ubuntu_apt.sh', joined)

    def test_nightly_seeded_p2p_runs_both_pins_and_uploads_failure_evidence(self):
        block = '\n'.join(job_blocks(active_lines(read(NIGHTLY)))['seeded-p2p'])
        self.assertIn('version: ["4.3", "4.7.2"]', block)
        self.assertIn('!inputs.webkit_recording', block)
        self.assertIn('nightly_p2p.py --version "$GODOT_VERSION"', block)
        self.assertNotIn('--players', block)
        self.assertIn('timeout-minutes: 100', block)
        self.assertIn('--defer-seal', block)
        self.assertRegex(block, r'(?s)Seal nightly P2P evidence\s+if: always\(\).*nightly_p2p.py --seal-only')
        self.assertRegex(block, r'(?s)actions/upload-artifact@[^\n]+\s+if: always\(\).*nightly-p2p-')
        job_minutes = int(re.search(r'^    timeout-minutes: (\d+)$', block, re.MULTILINE)[1])
        steps = re.split(r'^      - ', block.split('\n    steps:\n', 1)[1], flags=re.MULTILINE)[1:]
        step_minutes = 0
        for step in steps:
            bound = re.search(r'^        timeout-minutes: (\d+)$', step, re.MULTILINE)
            self.assertIsNotNone(bound, f'{step.splitlines()[0]} needs a deadline within the job budget')
            step_minutes += int(bound[1])
        self.assertGreater(job_minutes, step_minutes, 'Job deadline must leave room for all bounded steps')

    # Value: protects=focused dispatch and shared sealing; fails_when=the control enables normal axes or masks its exit; why_new=manual control; seam=workflow shell
    def test_nightly_p2p_failure_dispatch_keeps_the_workload_red(self):
        text = active_lines(read(NIGHTLY))
        jobs = {name: '\n'.join(lines) for name, lines in job_blocks(text).items()}
        self.assertRegex(text, r'(?m)^      p2p_failure_control:\n        description: .*\n        type: boolean\n        default: false$')
        for name in ('ownership', 'models', 'signalfish'):
            self.assertIn('!inputs.p2p_failure_control', jobs[name])
        workload = jobs['seeded-p2p']
        self.assertIn('inputs.p2p_failure_control || !inputs.webkit_recording', workload)
        self.assertIn('P2P_FAILURE_CONTROL: ${{ inputs.p2p_failure_control }}', workload)
        commands = workload.split('          P2P_FAILURE_CONTROL:', 1)[1].split('        run: |\n', 1)[1].split('\n      - name:', 1)[0]
        for enabled in ('true', 'false', ''):
            with self.subTest(enabled=enabled):
                mock = 'python3() { printf "%s\\n" "$@"; return 7; }\n'
                result = subprocess.run(['bash', '-e', '-o', 'pipefail', '-c', mock + commands],
                                        env={'P2P_FAILURE_CONTROL': enabled, 'GODOT_VERSION': '4.3'}, text=True, capture_output=True)
                self.assertEqual(result.returncode, 7, result.stderr)
                flags = result.stdout.splitlines()
                self.assertEqual('--failure-control' in flags, enabled == 'true')
                self.assertIn('--defer-seal', flags)

    def test_nightly_mixed_browser_jobs_run_asymmetric_recording(self):
        transport = '\n'.join(job_blocks(active_lines(read(NIGHTLY)))['signalfish'])
        step = transport.split('      - name: Verify real browser WebRTC on the pinned engine\n', 1)[1].split('      - name:', 1)[0]
        commands = step.split('        run: |\n', 1)[1]
        mock = 'xvfb-run() { printf "%s\\n" "$@"; }\n'
        godot = json.loads(read(ROOT / 'docs/reference/pins.json'))['godot']
        versions = json.loads(re.search(r'^        version: (\[[^\n]+\])$', transport, re.MULTILINE)[1])
        axes = self.recording_axes(transport)
        parts = axes['part'][1]
        pairs = axes['pair'][1]
        self.assertCountEqual(versions, [godot['minimum'], godot['current_stable']])
        self.assertCountEqual(parts, ['direct', 'mixed'])
        self.assertCountEqual(pairs, ['firefox', 'chromium-firefox'])
        self.assertNotIn('        exclude:', transport)
        self.assertIn('      BROWSER_PAIR: ${{ matrix.pair }}', transport)
        for version in versions:
            for pair in pairs:
                for part in parts:
                    with self.subTest(version=version, pair=pair, part=part):
                        run = commands.replace('${{ matrix.part }}', part).replace('${{ matrix.version }}', version)
                        result = subprocess.run(['bash', '-eu', '-c', mock + run],
                                                env={'BROWSER_PAIR': pair, 'SERVER_SOURCE': 'pinned-source'},
                                                check=True, capture_output=True, text=True, timeout=5)
                        args = result.stdout.splitlines()
                        self.assertEqual(args[args.index('--browser-pair') + 1], pair)
                        self.assertEqual(args[args.index('--version') + 1], version)
                        self.assertEqual(args.count('--label=recording-asymmetric'), int(part == 'mixed'))
                        self.assertEqual(args.count('--label=recording-pressure'), int(part == 'mixed' and pair == 'firefox'))

    # Value: protects=the playable mixed browser Nightly cells; fails_when=the job skips a shipped-scene witness or overwrites evidence; seam=workflow shell
    def test_nightly_playable_mixed_browsers_use_both_pinned_editors_and_own_receipts(self):
        transport = '\n'.join(job_blocks(active_lines(read(NIGHTLY)))['signalfish'])
        cases = {'Verify the playable mixed-browser match': 'online-mixed-browser',
                 'Verify wide playable mixed-browser recovery': 'online-wide-mixed-browser'}
        for name, witness in cases.items():
            step = transport.split(f'      - name: {name}\n', 1)[1].split('      - name:', 1)[0]
            self.assertIn("if: matrix.pair == 'chromium-firefox' && matrix.part == 'mixed'", step)
            self.assertIn('SERVER_SOURCE: ${{ steps.pinned.outputs.source }}', step)
            self.assertIn('GODOT_VERSION: ${{ matrix.version }}', step)
            commands = step.split('        run: |\n', 1)[1]
            mock = 'xvfb-run() { printf "%s\n" "$@"; return 7; }\n'
            for version in ('4.3', '4.7.2'):
                with self.subTest(witness=witness, version=version), tempfile.TemporaryDirectory() as directory:
                    path = Path(directory)
                    output = f'.cache/reference/results/{witness}'
                    result = subprocess.run(['bash', '-eu', '-c', mock + commands],
                                            env={'SERVER_SOURCE': 'pinned-source', 'GODOT_VERSION': version},
                                            cwd=path, capture_output=True, text=True, timeout=5)
                    self.assertEqual(result.returncode, 7, result.stderr)
                    receipt = json.loads((path / output / f'{witness}.json').read_text())
                    self.assertEqual(receipt, {'passed': False, 'failure': 'display_or_probe_startup'})
                    self.assertEqual(result.stdout.splitlines(), [
                        '-a', '-s', '-screen 0 1920x1080x24', 'python3', 'scripts/reference/signalfish_webrtc_probe.py',
                        f'--{witness}', '--version', version, '--offline',
                        '--server', '.cache/reference/results/signalfish-server-build/target/debug/signal-fish-server',
                        '--server-source', 'pinned-source', '--build-receipt', '.cache/reference/results/signalfish-server-build/build-receipt.json',
                        '--output', output,
                    ])

    @staticmethod
    def recording_axes(transport):
        pattern = r"^        (part|pair): \$\{\{ fromJSON\(inputs\.webkit_recording && '([^']+)' \|\| '([^']+)'\) \}\}$"
        return {name: (json.loads(focused), json.loads(normal)) for name, focused, normal in re.findall(pattern, transport, re.MULTILINE)}

    # Value: protects=hosted recording and controls; fails_when=a failed primary probe is hidden by tee or controls are skipped; why_new=manual axis; seam=workflow shell
    def test_webkit_dispatch_fails_closed_and_keeps_controls(self):
        text = active_lines(read(NIGHTLY))
        jobs = {name: '\n'.join(lines) for name, lines in job_blocks(text).items()}
        self.assertRegex(text, r'(?m)^      webkit_recording:\n        description: .*\n        type: boolean\n        default: false$')
        for name in ('ownership', 'models'):
            self.assertIn('if: ${{ !inputs.webkit_recording && !inputs.p2p_failure_control }}', jobs[name])
        transport = jobs['signalfish']
        self.assertEqual(self.recording_axes(transport), {
            'part': (['recording'], ['direct', 'mixed']),
            'pair': (['webkit'], ['firefox', 'chromium-firefox']),
        })
        self.assertIn("if: matrix.pair != 'webkit'", transport)
        step = transport.split('      - name: Verify stock WebKit rendering and recording controls\n', 1)[1].split('      - uses:', 1)[0]
        self.assertIn("if: matrix.pair == 'webkit'", step)
        self.assertIn('shell: bash', step)
        commands = step.split('        run: |\n', 1)[1]
        mock = """
        uname() { printf 'x86_64\\n'; }
        lsb_release() { printf '24.04\\n'; }
        lscpu() { :; }
        dpkg-query() { :; }
        xvfb-run() {
          test "$*" != "${*#*1920x1080x24}" || return 2
          if [[ "${DISPLAY_FAIL}" == 1 && "${@: -1}" == webkit-pinned ]]; then return 8; fi
          shift 3
          "$@"
        }
        xdpyinfo() { printf 'dimensions: 1920x1080\\n'; }
        python3() {
          printf 'probe %s\\n' "$*"
          printf '%s\\n' '{"probe_started":true}' > "${@: -1}/signalfish-webrtc.json"
          case "$*" in
            *webkit-pinned) return "${PROBE_EXIT}";;
          esac
        }
        export -f xdpyinfo python3
        """
        variants = [('webkit', 'pinned'), ('webkit', 'default'), ('chromium', 'pinned')]
        for display_fail, probe_exit in [('0', '0'), ('0', '9'), ('1', '0')]:
            with self.subTest(display_fail=display_fail, probe_exit=probe_exit), tempfile.TemporaryDirectory() as work:
                results = Path(work) / '.cache/reference/results'
                results.mkdir(parents=True)
                result = subprocess.run(['bash', '-e', '-o', 'pipefail', '-c', mock + commands],
                                        env={'GODOT_VERSION': '4.3', 'SERVER_SOURCE': 'pinned-source',
                                             'PROBE_EXIT': probe_exit, 'DISPLAY_FAIL': display_fail},
                                        cwd=work, capture_output=True, text=True, timeout=5)
                self.assertEqual(result.returncode, int(display_fail == '1' or probe_exit != '0'), result.stderr)
                probes = [line for line in result.stdout.splitlines() if line.startswith('probe ')]
                self.assertEqual(len(probes), 3 - int(display_fail), result.stdout)
                for line, (pair, profile) in zip(probes, variants[int(display_fail):]):
                    self.assertIn(f'--version 4.3 --label recording-asymmetric --browser-pair {pair} --render-profile {profile}', line)
                    self.assertIn(f'--output .cache/reference/results/{pair}-{profile}', line)
                for index, (pair, profile) in enumerate(variants):
                    receipt = results / f'{pair}-{profile}' / 'signalfish-webrtc.json'
                    expected = {'passed': False, 'failure': 'display_or_probe_startup'} if index < int(display_fail) else {'probe_started': True}
                    self.assertEqual(json.loads(read(receipt)), expected)

    def test_nightly_ownership_matrix_rows_and_artifacts_are_unique(self):
        # Both nightly phases reuse the compact -part-N suffixes, so the artifact
        # name must carry the phase itself: upload-artifact v4+ fails a job whose
        # name collides with an already-uploaded artifact of the same run.
        text = read(NIGHTLY)
        self.assertIn('nightly-ownership-${{ matrix.browser }}-results-${{ matrix.version }}-'
                      '${{ matrix.browser }}-${{ matrix.phase }}${{ matrix.part_suffix }}', text)
        rows = re.findall(r'version: "(4\.3|4\.7\.2)", browser: firefox, phase: (negative|positive), '
                          r'suite_part: "([1-4])"', text)
        self.assertEqual(len(rows), NIGHTLY_FIREFOX_PARTS)
        self.assertEqual(len(set(rows)), NIGHTLY_FIREFOX_PARTS, rows)
        webkit_pins = re.findall(r'version: "(4\.3|4\.7\.2)", browser: webkit, phase: both, suite_part: replay', text)
        self.assertEqual(webkit_pins, ['4.3', '4.7.2'])
        ownership = '\n'.join(job_blocks(text)['ownership'])
        self.assertIn('--web --browser "${{ matrix.browser }}"', ownership)
        self.assertIn('--phase "${{ matrix.phase }}" --suite-part "${{ matrix.suite_part }}"', ownership)
        self.assertIn('node "$playwright" install webkit', ownership)

    def test_scorecards_run_on_both_pins_in_qualification_and_nightly(self):
        qualify = '\n'.join(job_blocks(active_lines(read(QUALIFY)))['godot'])
        nightly = '\n'.join(job_blocks(active_lines(read(NIGHTLY)))['models'])
        self.assertIn('scripts/reference/onboarding_smoke.py', qualify)
        self.assertIn('scripts/reference/onboarding_smoke.py', nightly)
        self.assertIn('scripts/reference/hot_path_scorecard.py', nightly)

    def test_handshake_formal_check_is_tier_scoped(self):
        launcher = read(HANDSHAKE)
        self.assertIn("--formal", launcher)
        self.assertIn('formal_skipped', launcher)
        self.assertIn("args.formal == 'on'", launcher)
        parallel = read(PARALLEL)
        self.assertIn('--skip-formal', parallel)
        self.assertIn("'--formal', 'off'", parallel)

    def test_model_executables_stay_out_of_the_fast_tier(self):
        # `test-oracle` is the fast, tool-free negative-control tier: pure Python
        # over recorded fixtures. TLC and the pinned upstream trees belong to the
        # Nightly model job (and the probe targets a developer runs on demand),
        # which is why `formal-controls` is a probe target and not a prerequisite
        # of `test-oracle`. Moving a model check onto the fast path would need
        # Java and the verified source tree in the Gate environment.
        makefile = read(ROOT / 'Makefile')
        self.assertIn('formal-controls:', makefile)
        oracle_tier = makefile.split('\ntest-oracle:', 1)[1].split('\n\n', 1)[0]
        self.assertIn('parallel_unittests.py --start-dir scripts/oracle', oracle_tier)
        for model in ('formal_controls.py', 'spectator_launch.py', 'handshake_launch.py', 'queue_formal.py',
                      'rollback_formal.py', 'pacing_formal.py'):
            with self.subTest(model=model):
                self.assertNotIn(model, oracle_tier, f'{model} needs Java and the pinned tree; it belongs to Nightly')
        gate = read(GATE)
        self.assertNotIn('openjdk', gate)
        self.assertNotIn('tla2tools', gate)
        for model in ('formal_controls.py', 'spectator_launch.py'):
            with self.subTest(model=model):
                self.assertIn(model, read(NIGHTLY))

    def test_parallel_launcher_forwards_the_formal_skip_only_to_handshake(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location('parallel_launchers_under_test', PARALLEL)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        script = module.ORACLE_DIR / 'handshake_launch.py'
        other = module.ORACLE_DIR / 'p2p_launch.py'
        handshake_base = [module.sys.executable, str(script), '--godot', 'godot', '--output', 'out']
        p2p_base = [module.sys.executable, str(other), '--godot', 'godot', '--output', 'out']
        # Default: unchanged command shape for every launcher.
        self.assertEqual(module.launcher_command('handshake', script, 'godot', 'out'), handshake_base)
        self.assertEqual(module.launcher_command('p2p', other, 'godot', 'out'), p2p_base)
        # Skip flag: only the handshake launcher gains the formal-off arguments.
        self.assertEqual(module.launcher_command('handshake', script, 'godot', 'out', skip_formal=True),
                         handshake_base + ['--formal', 'off'])
        self.assertEqual(module.launcher_command('p2p', other, 'godot', 'out', skip_formal=True), p2p_base)


DRIFT_REPORT = WORKFLOWS / 'drift-report.yml'


class DriftReportWorkflowTests(unittest.TestCase):
    """The M2 schedule may only ever report: weekly and manual triggers, a
    minimal issue-writing scope, and no path that advances a pin."""

    def test_drift_report_triggers_and_scope(self):
        text = read(DRIFT_REPORT)
        active = active_lines(text)
        # Weekly plus explicit dispatches only; a push trigger would rerun the
        # report on every session push and the pull-request path owns review.
        self.assertIn('workflow_dispatch:', active)
        self.assertRegex(active, r'schedule:\n\s+- cron:')
        self.assertNotIn('push:', active)
        self.assertNotIn('pull_request:', active)
        # The reporter writes one deduplicated issue per source and nothing
        # else, so the token scope stays at issues-write over read-only contents.
        self.assertRegex(active, r'permissions:\n\s+contents: read\n\s+issues: write')
        for forbidden in ('contents: write', 'pull-requests: write', 'actions: write'):
            self.assertNotIn(forbidden, active)
        # Reporting-only: the workflow may not pass the reviewed operator's
        # advancement flags or rewrite the pins manifest.
        self.assertIn('drift_report.py', active)
        self.assertNotIn('--advance', active)
        self.assertNotRegex(active, r'drift\.py')
        # Serialized runs keep the observation order deterministic.
        self.assertIn('group: drift-report', active)
        # The Actions installation token cannot resolve `gh api user` (HTTP
        # 403), so the scheduled run names its reporting identity explicitly.
        self.assertNotIn('--reporting-identity', active)
        self.assertIn('  actions: read', active)
        self.assertIn('--checkout-sha "$GITHUB_SHA"', active)


    # Value: protects=observations link uploaded evidence; fails_when=publish precedes upload or reruns replace receipts; why_new=only trigger checks; seam=none
    def test_drift_publication_requires_an_immutable_upload(self):
        active = active_lines(read(DRIFT_REPORT))
        phases = ('--stage', 'uses: actions/upload-artifact@', '/actions/artifacts/$ARTIFACT_ID/zip', '--publish-staged')
        for phase in phases:
            self.assertIn(phase, active)
        stage, upload, download, publish = map(active.index, phases)
        self.assertLess(stage, upload)
        self.assertLess(upload, download)
        self.assertLess(download, publish)
        self.assertIn('name: drift-reports-${{ github.run_attempt }}', active)
        self.assertNotIn('overwrite:', active)
        self.assertIn("!cancelled() && steps.evidence.outcome == 'success' && steps.evidence.outputs.artifact-url != ''",
                      active[upload:publish])
        self.assertIn('ARTIFACT_URL: ${{ steps.evidence.outputs.artifact-url }}', active[upload:publish])
        self.assertIn('gh api "repos/$GITHUB_REPOSITORY/actions/artifacts/$ARTIFACT_ID/zip"', active[upload:publish])
        self.assertIn('ARTIFACT_ID: ${{ steps.evidence.outputs.artifact-id }}', active[download:publish])
        self.assertIn('--artifact-id "$ARTIFACT_ID" --run-id "$GITHUB_RUN_ID"', active[publish:])
        self.assertIn("!cancelled() && steps.receipt.outcome == 'success'", active[upload:publish])
        self.assertIn('--artifact-url "$ARTIFACT_URL"', active[publish:])
        self.assertIn('--artifact-archive "$RUNNER_TEMP/drift-reports.zip"', active[publish:])


if __name__ == '__main__':
    unittest.main()
