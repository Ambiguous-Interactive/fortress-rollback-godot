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

from launch import CACHE, ROOT, digest, git_identity, require_unchanged
from fetch import MANIFEST, load_manifest, sources, fetch, prepare_zip
from parallel_launchers import prefetch_oracle_crates
from run import capture, rust_environment, setup_rust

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


def qualify_case(args, row, editor, pins, checkout, output, summary):
    players, seed = row['players'], row['seed']
    directory = output / f'players-{players}'
    replay_output = f'.cache/reference/results/p2p-replay-{args.version}-{players}'
    directory.mkdir()
    common = [sys.executable, LAUNCHER, '--offline', '--godot', str(editor.relative_to(ROOT))]
    command = common + ['--seed', seed, '--players', str(players), '--output', str(directory)]
    regenerate = ['python3', 'scripts/oracle/nightly_p2p.py', '--version', args.version, '--players', str(players),
                  '--output', f'{replay_output}-generated']
    summary.extend((f'\n### {players} players, seed {seed}\n', 'Regenerate the schedule from the recorded checkout.',
                    f'\n```sh\n{shlex.join(regenerate)}\n```'))
    try:
        status, _ = capture(command, rust_environment(), directory / 'launch.log', CASE_TIMEOUT, cwd=ROOT)
        if status != 0:
            raise ValueError(f'launcher exited {status}, see launch.log')
        verify_case(directory, args.version, row, {**checkout, 'manifest_sha256': digest(MANIFEST),
                    'engine_sha256': digest(editor), 'upstream_revision': pins['sources']['fortress']['revision']})
    except (OSError, ValueError, KeyError, TypeError, subprocess.TimeoutExpired) as error:
        summary.append(f'\nFailed. See `players-{players}/launch.log`. {type(error).__name__}.')
        print(f'{players} players, seed {seed}: failed: {error}', flush=True)
        passed = False
    else:
        summary.append('\nPassed on both fresh Rust and Godot runs.')
        print(f'{players} players, seed {seed}: verified', flush=True)
        passed = True
    scenario = case_artifacts(directory, f'mesh_{players}_mixed_fault_wrap')['scenario_sha256']
    if scenario.is_file():
        # Download and unpack with the manifest intact. The exact observed schedule can be
        # replayed even if a later generator changes. The CLI consumes two fresh runs.
        prefix = shlex.join(['python3', *common[1:]])
        formatted = f'{prefix} --scenario "$artifact/{scenario.relative_to(output)}" --output {shlex.quote(replay_output)}'
        summary.extend(('Set `artifact` to the unpacked artifact path. After preparing the pinned tools, replay the saved schedule.',
                        f'\n```sh\n(cd "$artifact" && sha256sum -c SHA256SUMS) && \\\n  {formatted}\n```'))
    return passed


def run(args, output, summary):
    checkout = git_identity()
    if checkout['working_tree_dirty']:
        raise ValueError('nightly P2P evidence requires a clean checkout')
    pins = load_manifest()
    revision = pins['sources']['fortress']['revision']
    identities = {path: digest(path) for path in (SEEDS, GENERATOR, MANIFEST)}
    summary.extend((f'Checkout `{checkout["commit"]}`, Fortress `{revision}`.\n',
                    *(f'- `{path.relative_to(ROOT)}` SHA-256 `{value}`' for path, value in identities.items())))
    rows = [row for row in reviewed_seeds(SEEDS) if args.players in (None, row['players'])]
    full = ['python3', 'scripts/oracle/nightly_p2p.py', '--version', args.version,
            '--output', f'.cache/reference/results/nightly-p2p-{args.version}-reproduction']
    if args.players is not None:
        full.extend(('--players', str(args.players)))
    if args.offline:
        full.append('--offline')
    summary.extend(('\nOpen a clean checkout at the recorded commit and run this command.',
                    f'\n```sh\ngit checkout --detach {checkout["commit"]}\n{shlex.join(full)}\n```'))
    editor = prepare_editor(args.version, args.offline, pins, output / 'cargo-fetch.log')
    results = [qualify_case(args, row, editor, pins, checkout, output, summary) for row in rows]
    require_unchanged('checkout', checkout, git_identity())
    require_unchanged('nightly source manifests', identities, {path: digest(path) for path in identities})
    print(f'nightly P2P {args.version}: {sum(results)}/{len(results)} reviewed seed workloads verified', flush=True)
    return 0 if all(results) else 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--version', required=True, choices=('4.3', '4.7.2'))
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--players', type=int, choices=range(2, 9), help='reproduce a single workload')
    parser.add_argument('--offline', action='store_true')
    args = parser.parse_args()
    output = args.output.resolve()
    output.mkdir(parents=True)
    summary = [f'## Nightly rotating-loss P2P on Godot {args.version}\n']
    try:
        return run(args, output, summary)
    except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
        print(f'nightly P2P setup or evidence failed: {error}', file=sys.stderr)
        summary.append(f'\nSetup or evidence verification failed ({type(error).__name__}). See the job log.')
        return 1
    finally:
        (output / 'summary.md').write_text('\n'.join(summary) + '\n', encoding='utf-8')
        paths = sorted(path for path in output.rglob('*') if path.is_file() and not path.name.startswith('.'))
        (output / 'SHA256SUMS').write_text(''.join(f'{digest(path)}  {path.relative_to(output)}\n' for path in paths), encoding='utf-8')
        if destination := os.environ.get('GITHUB_STEP_SUMMARY'):
            with Path(destination).open('a', encoding='utf-8') as stream:
                stream.write((output / 'summary.md').read_text(encoding='utf-8'))
                stream.write(f'\nArtifact SHA256SUMS SHA-256 `{digest(output / "SHA256SUMS")}`\n')


if __name__ == '__main__':
    sys.exit(main())
