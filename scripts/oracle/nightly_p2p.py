#!/usr/bin/env python3
"""Run the reviewed rotating-loss schedules and retain their replay evidence."""
import argparse
import json
import os
from pathlib import Path
import platform
import re
import shlex
import subprocess
import sys
from tempfile import NamedTemporaryFile

from launch import CACHE, ROOT, digest, git_identity, require_unchanged
from fetch import MANIFEST, load_manifest, sources, fetch, prepare_zip
from parallel_launchers import prefetch_oracle_crates
from run import capture, rust_environment, setup_rust
from p2p_mutation_controls import CONTROLS, bracketed_scenario

SEEDS = ROOT / 'scripts/oracle/nightly_p2p_seeds.json'
GENERATOR = ROOT / 'scripts/oracle/p2p_mixed.py'
LAUNCHER = 'scripts/oracle/p2p_launch.py'
CASE_TIMEOUT = 660
MAX_RECEIPT_SEED = 2**53 - 1


def reviewed_seeds(path):
    rows = json.loads(path.read_text(encoding='utf-8'))
    if not isinstance(rows, list) or len(rows) != 7:
        raise ValueError('nightly seed inventory must contain seven workloads')
    for players, row in enumerate(rows, 2):
        if (not isinstance(row, dict) or row.keys() != {'players', 'seed'}
                or type(row['players']) is not int or row['players'] != players
                or not isinstance(row['seed'], str) or not re.fullmatch(r'0|[1-9][0-9]{0,15}', row['seed'])
                or int(row['seed']) > MAX_RECEIPT_SEED):
            raise ValueError(f'invalid nightly workload for {players} players')
    return rows


def prepare_editor(version, offline, pins, log):
    arch = {'aarch64': 'arm64', 'x86_64': 'x86_64'}[platform.machine()]
    name = f'Godot_v{version}-stable_linux.{arch}'
    archive = fetch(pins['artifacts'][name + '.zip'], name + '.zip', offline)
    directory = CACHE / 'editors' / version
    directory.mkdir(parents=True, exist_ok=True)
    prepare_zip(archive, directory, executable_members=(name,))
    editor = directory / name
    sources(pins, offline)
    cargo, environment = setup_rust(pins, offline)
    if not offline:
        prefetch_oracle_crates(cargo, environment, ROOT / 'scripts/oracle/rust/Cargo.toml', pins['rust']['version'], log)
    return editor


def case_artifacts(directory, stem):
    return {key: directory / f'{stem}-{suffix}.json'
            for key, suffix in [('scenario_sha256', 'scenario'), ('source_sha256', 'source'), ('actual_sha256', 'actual')]}


def verify_case(directory, version, row, identity):
    receipt = json.loads((directory / 'receipt.json').read_text(encoding='utf-8'))
    stem = f'mesh_{row["players"]}_mixed_fault_wrap'
    if (receipt['complete'] is not True or receipt['passed'] is not True
            or not receipt['engine'].startswith(version + '.stable')
            or any(receipt[key] != value for key, value in identity.items())
            or len(receipt['cases']) != 1):
        raise ValueError('nightly receipt identity or completion mismatch')
    case = receipt['cases'][0]
    if (case['name'] != stem or case['fresh_process_repeat_equal'] is not True
            or case['generation'] != {'seed': int(row['seed']), 'players': row['players']}
            or any(case[key] != digest(path) for key, path in case_artifacts(directory, stem).items())):
        raise ValueError('nightly workload or artifact identity mismatch')


def checkpoint(output, summary):
    with NamedTemporaryFile(prefix='.summary-', dir=output, mode='w', encoding='utf-8', delete=False) as staged:
        staged.write('\n'.join(summary) + '\n')
    Path(staged.name).replace(output / 'summary.md')


def seal(output):
    summary = output / 'summary.md'
    if not summary.is_file():
        raise ValueError('nightly P2P did not publish a summary checkpoint')
    sums = output / 'SHA256SUMS'
    paths = sorted(path.relative_to(output) for path in output.rglob('*') if path.is_file())
    file_hashes = (f'{digest(output / path)}  {path}\n' for path in paths
                   if path != Path(sums.name) and not any(part.startswith('.') for part in path.parts))
    sums.write_text(''.join(file_hashes), encoding='utf-8')
    if destination := os.environ.get('GITHUB_STEP_SUMMARY'):
        with Path(destination).open('a', encoding='utf-8') as stream:
            stream.write(summary.read_text(encoding='utf-8'))
            stream.write(f'\nArtifact SHA256SUMS SHA-256 `{digest(sums)}`\n')


def reproduction_command(args, players, output):
    command = ['python3', 'scripts/oracle/nightly_p2p.py', '--version', args.version, '--output', output]
    if players is not None:
        command.extend(('--players', str(players)))
    if args.failure_control:
        command.append('--failure-control')
    if args.offline:
        command.append('--offline')
    return shlex.join(command)


def qualify_case(args, row, editor, pins, checkout, output, summary):
    players, seed = row['players'], row['seed']
    directory = output / f'players-{players}'
    replay_output = f'.cache/reference/results/p2p-replay-{args.version}-{players}'
    directory.mkdir()
    common = [sys.executable, LAUNCHER, '--offline', '--godot', str(editor.relative_to(ROOT))]
    command = common + ['--seed', seed, '--players', str(players), '--output', str(directory)]
    regenerate = reproduction_command(args, players, f'{replay_output}-generated')
    scenario = case_artifacts(directory, f'mesh_{players}_mixed_fault_wrap')['scenario_sha256']
    replay = shlex.join(['python3', *common[1:]])
    replay += f' --scenario "$artifact/{scenario.relative_to(output)}" --output {shlex.quote(replay_output)}'
    summary.extend((f'\n### {players} players, seed {seed}\n', 'Regenerate the schedule from the recorded checkout.',
                    f'\n```sh\n{regenerate}\n```',
                    'If the artifact contains the saved schedule, set `artifact` to its unpacked directory and replay with the pinned tools.',
                    f'\n```sh\n(cd "$artifact" && sha256sum -c SHA256SUMS) && \\\n  {replay}\n```'))
    status_line = len(summary)
    summary.append(f'\nWorkload started. See `players-{players}/launch.log` for any retained output.')
    checkpoint(output, summary)
    try:
        status, _ = capture(command, rust_environment(), directory / 'launch.log', CASE_TIMEOUT, cwd=ROOT)
        if status != 0:
            raise ValueError(f'launcher exited {status}, see launch.log')
        verify_case(directory, args.version, row, {**checkout, 'manifest_sha256': digest(MANIFEST),
                    'engine_sha256': digest(editor), 'upstream_revision': pins['sources']['fortress']['revision']})
    except (OSError, ValueError, KeyError, TypeError, subprocess.TimeoutExpired) as error:
        summary[status_line] = (f'\nFailed. See `players-{players}/launch.log`. {type(error).__name__}.')
        print(f'{players} players, seed {seed}: failed: {error}', flush=True)
        passed = False
    else:
        summary[status_line] = '\nPassed on both fresh Rust and Godot runs.'
        print(f'{players} players, seed {seed}: verified', flush=True)
        passed = True
    checkpoint(output, summary)
    return passed


def run_failure_control(args, editor, checkout, output, summary):
    control = CONTROLS['confirmed-prefix']
    expected = f'operation {len(control.operations)}: {control.diagnostic}'
    scenario = args.scenario
    if scenario is None:
        scenario = output / 'control-scenario.json'
        scenario.write_text(json.dumps(bracketed_scenario(control), indent=2) + '\n', encoding='utf-8')
    scenario = scenario.resolve(strict=True)
    directory = output / 'control'
    directory.mkdir()
    common = [LAUNCHER, '--offline', '--godot', str(editor.relative_to(ROOT))]
    command = [sys.executable, *common, '--confirmed-prefix-control', '--scenario', str(scenario), '--output', str(directory)]
    replay = reproduction_command(args, None, f'.cache/reference/results/nightly-p2p-{args.version}-control-replay')
    stock = shlex.join(['python3', LAUNCHER, '--offline'])
    portable_editor = f'.cache/reference/editors/{args.version}/Godot_v{args.version}-stable_linux.$editor_arch'
    summary.extend((
        f'\nThe confirmed-prefix control must fail at `{expected}` on both fresh runs.',
        'Verify the GitHub upload digest before unpacking. Set `artifact` to the unpacked directory.',
        'The control must exit 1 and report the exact divergence above. The stock replay must pass.',
        f'\n```sh\n(cd "$artifact" && sha256sum --strict -c SHA256SUMS) || exit 1\n'
        f'{replay} --scenario "$artifact/control/artifact-scenario.json"\n'
        'editor_arch=$(uname -m | sed \'s/^aarch64$/arm64/\')\n'
        f'{stock} --godot "{portable_editor}" --scenario "$artifact/control/artifact-scenario.json" '
        f'--output .cache/reference/results/nightly-p2p-{args.version}-stock\n```',
        '\nFailure control started. See `control/launch.log` for any retained output.',
    ))
    checkpoint(output, summary)
    status, _ = capture(command, rust_environment(), directory / 'launch.log', CASE_TIMEOUT, cwd=ROOT)
    receipt = json.loads((directory / 'failure-control.json').read_text(encoding='utf-8'))
    cases = receipt['cases']
    engine = receipt['engine']
    if (status != 1 or receipt['passed'] is not False or receipt['complete'] is not True
            or not isinstance(engine, str) or not engine.startswith(args.version + '.stable')
            or any(receipt[key] != value for key, value in checkout.items()) or len(cases) != 1):
        raise ValueError('failure control did not produce a complete failed workload')
    case = cases[0]
    artifacts = {
        'artifact-scenario.json': case['scenario_sha256'],
        'artifact-source.json': case['source_sha256'],
        'artifact-actual-1.json': case['actual_sha256'],
        'artifact-actual-2.json': case['actual_sha256'],
        'mutation.diff': case['mutation']['patch_sha256'],
    }
    if (case['outcome'] != 'reproduced' or case['diagnostic'] != expected
            or case['fresh_process_repeat_equal'] is not True or case['artifact_sha256'] != digest(scenario)
            or any(digest(directory / name) != value for name, value in artifacts.items())):
        raise ValueError('failure control did not reproduce the intended divergence')
    return expected


def run(args, output, summary):
    checkout = git_identity()
    if checkout['working_tree_dirty']:
        raise ValueError('nightly P2P evidence requires a clean checkout')
    pins = load_manifest()
    revision = pins['sources']['fortress']['revision']
    inputs = (MANIFEST,) if args.failure_control else (SEEDS, GENERATOR, MANIFEST)
    identities = {path: digest(path) for path in inputs}
    summary.extend((f'Checkout `{checkout["commit"]}`, Fortress `{revision}`.\n',
                    *(f'- `{path.relative_to(ROOT)}` SHA-256 `{value}`' for path, value in identities.items())))
    full = reproduction_command(args, args.players, f'.cache/reference/results/nightly-p2p-{args.version}-reproduction')
    summary.extend(('\nOpen a clean checkout at the recorded commit and run this command.',
                    f'\n```sh\ngit checkout --detach {checkout["commit"]}\n{full}\n```'))
    setup_line = len(summary)
    summary.append('\nPreparing the pinned editor and Rust dependencies.')
    checkpoint(output, summary)
    editor = prepare_editor(args.version, args.offline, pins, output / 'cargo-fetch.log')
    summary[setup_line] = '\nPrepared the pinned editor and Rust dependencies.'
    if args.failure_control:
        expected = run_failure_control(args, editor, checkout, output, summary)
    else:
        rows = [row for row in reviewed_seeds(SEEDS) if args.players in (None, row['players'])]
        results = [qualify_case(args, row, editor, pins, checkout, output, summary) for row in rows]
    require_unchanged('checkout', checkout, git_identity())
    require_unchanged('nightly source manifests', identities, {path: digest(path) for path in identities})
    if args.failure_control:
        summary[-1] = f'\nFailed as intended on both fresh runs. First divergence: `{expected}`.'
        return 1
    print(f'nightly P2P {args.version}: {sum(results)}/{len(results)} reviewed seed workloads verified', flush=True)
    return 0 if all(results) else 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--version', choices=('4.3', '4.7.2'))
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--players', type=int, choices=range(2, 9), help='reproduce a single workload')
    parser.add_argument('--failure-control', action='store_true', help='run the intentionally failing confirmed-prefix control')
    parser.add_argument('--scenario', type=Path, help='replay a saved failure-control schedule')
    parser.add_argument('--offline', action='store_true')
    sealing = parser.add_mutually_exclusive_group()
    sealing.add_argument('--defer-seal', action='store_true', help='leave final artifact publication to a later workflow step')
    sealing.add_argument('--seal-only', action='store_true', help='seal an existing workload, even if its process was interrupted')
    args = parser.parse_args()
    output = args.output.resolve()
    if args.seal_only:
        if args.version or args.players or args.offline or args.failure_control or args.scenario:
            parser.error('--seal-only accepts only --output')
        seal(output)
        return 0
    if not args.version:
        parser.error('--version is required to run workloads')
    if (args.scenario and not args.failure_control) or (args.failure_control and args.players is not None):
        parser.error('--scenario requires --failure-control, which cannot be combined with --players')
    workload = 'P2P failure control' if args.failure_control else 'rotating-loss P2P'
    summary = [f'## Nightly {workload} on Godot {args.version}\n']
    try:
        output.mkdir(parents=True)
        checkpoint(output, summary)
        try:
            status = run(args, output, summary)
        except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
            print(f'nightly P2P setup or evidence failed: {error}', file=sys.stderr)
            summary.append(f'\nSetup or evidence verification failed ({type(error).__name__}). See the job log.')
            status = 2 if args.failure_control else 1
        checkpoint(output, summary)
        if not args.defer_seal:
            seal(output)
    except (OSError, ValueError) as error:
        print(f'nightly P2P evidence publication failed: {error}', file=sys.stderr)
        return 2 if args.failure_control else 1
    if args.failure_control and status == 1:
        print(f'{args.version}: {summary[-1].strip()}', flush=True)
    return status


if __name__ == '__main__':
    sys.exit(main())
