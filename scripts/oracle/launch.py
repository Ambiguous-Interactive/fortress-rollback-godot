#!/usr/bin/env python3
"""Compare pinned upstream requests with the production Godot session and independent game."""
from concurrent.futures import ProcessPoolExecutor, ThreadPoolExecutor
import hashlib
import json
from multiprocessing import get_context
import os
from pathlib import Path
import platform
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts/reference'))

import owned_process  # noqa: E402
from contract import REVISION, fields, integer, validate_scenario, validate_trace  # noqa: E402
from source_build import prepare_source_build, source_build_environment, upstream_inventory  # noqa: E402
from source_wire import decode_trace  # noqa: E402
from corpus import scenarios, validate_history  # noqa: E402
from controls import negative_controls  # noqa: E402
from session_compare import compare_result, negative_controls as session_negative_controls  # noqa: E402
from engine_path import resolve_engine  # noqa: E402
from fetch import CACHE, digest, load_manifest, sources  # noqa: E402
from receipt_arguments import OwnedReceiptParser  # noqa: E402
from run import rust_environment, setup_rust  # noqa: E402


def git_identity(root=ROOT):
    """Repository identity captured before execution, so a receipt names what ran."""
    environment = {name: value for name, value in os.environ.items()
                   if name not in ('GIT_DIR', 'GIT_WORK_TREE', 'GIT_INDEX_FILE', 'GIT_OBJECT_DIRECTORY', 'GIT_ALTERNATE_OBJECT_DIRECTORIES')}
    return {'commit': subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=root, text=True, env=environment).strip(),
            'working_tree_dirty': bool(subprocess.check_output(['git', 'status', '--porcelain'], cwd=root, text=True, env=environment))}


def require_unchanged(label, original, current):
    """Reject a run whose evidence inputs changed between capture and publication."""
    if original != current:
        raise ValueError('evidence identity changed: ' + label + '; rerun')


def executable_fingerprint(path):
    """Compare the bytes and file identity across an oracle run."""
    def identity(status):
        return status.st_dev, status.st_ino, status.st_ctime_ns, status.st_mode

    with path.open('rb') as executable:
        original = identity(os.fstat(executable.fileno()))
        sha256 = hashlib.file_digest(executable, 'sha256').hexdigest()
        label = f'executable while hashing ({path})'
        require_unchanged(label, original, identity(os.fstat(executable.fileno())))
        require_unchanged(label, original, identity(path.stat()))
    return {'sha256': sha256, 'file': original}


def execute(command, log, input_text=None, timeout=120, *, environment=None):
    """Run one bounded engine or oracle step whose descendant tree stays owned.

    The started command, any terminated escapees and a timeout marker land in
    the same log the previous subprocess.run shape wrote, and the partial
    output a deadline captured still travels with the raised TimeoutExpired.
    """
    log.write_text('COMMAND_STARTED: ' + repr(command) + '\n')
    if environment is None:
        environment = rust_environment()
    try:
        returncode, stdout, stderr = owned_process.run_split(command, environment, log, timeout,
                                                             cwd=ROOT, input_text=input_text)
    except subprocess.TimeoutExpired:
        raise  # The owned path recorded the partial output and timeout marker; the Linux fallback does not log.
    except OSError as error:
        log.write_text(f'TOOL_FAILURE: {error}\n')
        raise
    log.write_text(stdout + stderr)
    if returncode:
        raise ValueError(f'process failed ({returncode}); see {log}')
    return stdout, stderr


def qualify_cases(qualify, cases, jobs):
    if jobs == 1 or len(cases) < 2:
        yield from map(qualify, cases.items())
        return
    with ProcessPoolExecutor(max_workers=jobs, mp_context=get_context('spawn')) as workers:
        yield from workers.map(qualify, cases.items())


def oracle_result(stdout, stderr, scenario, *, source_revision=REVISION):
    if stderr.strip():
        raise ValueError('oracle emitted unexpected stderr')
    return validate_trace(decode_trace(stdout), scenario, source_revision=source_revision)


def game_result(stdout, stderr, trace):
    if any(marker in stdout + stderr for marker in ('SCRIPT ERROR:', 'ERROR:', 'Parse Error:')):
        raise ValueError('Godot engine error')
    prefix = 'FORTRESS_ORACLE_GAME_RESULT '
    records = [line[len(prefix):] for line in stdout.splitlines() if line.startswith(prefix)]
    if len(records) != 1:
        raise ValueError('game missing or duplicate completion')
    value = decode_trace(records[0])
    fields(value, 'format complete passed count request_count request_counts records engine_version errors', 'game result')
    integer(value['format'], 1, 1, 'game result format')
    if value.get('complete') is not True or value.get('passed') is not True:
        raise ValueError('game boundary replay failed')
    if value['errors'] != [] or not isinstance(value['engine_version'], str) or not value['engine_version']:
        raise ValueError('game errors or missing engine identity')
    integer(value['count'], len(trace['operations']), len(trace['operations']), 'game operation count')
    if not isinstance(value['records'], list) or len(value['records']) != value['count']:
        raise ValueError('game missing operation records')
    for index, (record, operation) in enumerate(zip(value['records'], trace['operations'])):
        fields(record, 'index kind passed frame', 'game operation')
        integer(record['index'], index, index, 'game operation index')
        integer(record['frame'], operation['frame_after'], operation['frame_after'], 'game operation frame')
        if record['kind'] != operation['kind'] or record['passed'] is not True:
            raise ValueError('game operation mismatch')
    count = sum(len(operation['requests']) for operation in trace['operations'])
    if type(value.get('request_count')) is not int or value['request_count'] != count:
        raise ValueError('game replay did not consume every request')
    fields(value['request_counts'], 'save load advance', 'game request counts')
    for kind, actual in value['request_counts'].items():
        expected = sum(request['kind'] == kind for operation in trace['operations'] for request in operation['requests'])
        integer(actual, expected, expected, 'game request kind count')
    return value


def run_scenario(name, scenario, binary, engine, output, *, source_revision=REVISION):
    validate_scenario(scenario, source_revision=source_revision)
    fixture = output / f'{name}-scenario.json'
    fixture.write_text(json.dumps(scenario, indent=2) + '\n')
    runs = []
    for repeat in (1, 2):
        stdout, stderr = execute([str(binary)], output / f'{fixture.stem}-rust-{repeat}.log', fixture.read_text())
        runs.append(oracle_result(stdout, stderr, scenario, source_revision=source_revision))
    if runs[0] != runs[1]:
        raise ValueError(f'{fixture.name}: upstream fresh-process trace divergence')
    validate_history(runs[0], scenario)
    trace_path = output / f'{fixture.stem}-trace.json'
    trace_path.write_text(json.dumps(runs[0], indent=2) + '\n')
    game_runs = []
    for repeat in (1, 2):
        stdout, stderr = execute([str(engine), '--headless', '--path', str(ROOT), '--script',
            'res://tests/oracle/replay_trace.gd', '--', '--trace', str(trace_path.resolve())],
            output / f'{fixture.stem}-godot-{repeat}.log')
        game_runs.append(game_result(stdout, stderr, runs[0]))
    if game_runs[0] != game_runs[1]:
        raise ValueError(f'{fixture.name}: game fresh-process replay divergence')
    session_runs = []
    for repeat in (1, 2):
        stdout, stderr = execute([str(engine), '--headless', '--path', str(ROOT), '--script',
            'res://tests/oracle/session_trace.gd', '--', '--trace', str(trace_path.resolve())],
            output / f'{fixture.stem}-session-{repeat}.log')
        session_runs.append(compare_result(stdout, stderr, runs[0], source_revision=source_revision))
    if session_runs[0] != session_runs[1]:
        raise ValueError(f'{fixture.name}: production session fresh-process divergence')
    session_controls = session_negative_controls(session_runs[0], runs[0], source_revision=source_revision)
    result = {'scenario': fixture.name, 'scenario_sha256': digest(fixture),
                  'trace_sha256': digest(trace_path), 'operations': len(runs[0]['operations']),
                  'requests': sum(len(op['requests']) for op in runs[0]['operations']),
                  'game': game_runs[0], 'session': session_runs[0], 'session_negative_controls': session_controls, 'repeat_equal': True}
    print(f'{name}: runtime trace, game boundaries and production session passed twice', flush=True)
    return result, runs[0]


def versioned_controls(binary, engine, control_cases, output):
    if set(control_cases) != {1, 2}:
        raise ValueError('oracle: missing format-specific control witness')
    controls = {}
    for version in (1, 2):
        directory = output / f'controls-v{version}'
        directory.mkdir(parents=True, exist_ok=True)
        controls[str(version)] = negative_controls(
            binary, [str(engine), '--headless', '--path', str(ROOT), '--script',
                     'res://tests/oracle/replay_trace.gd'],
            *control_cases[version], directory, rust_environment())
    return controls


def main():
    parser = OwnedReceiptParser(description=__doc__, receipt='receipt.json')
    parser.add_argument('--godot', required=True, help='engine name on PATH or a path to it')
    parser.add_argument('--offline', action='store_true')
    parser.add_argument('--jobs', default='4', help='independent scenario workers (default: 4)')
    parser.add_argument('--output', type=Path, default=CACHE / 'results/oracle')
    args = parser.parse_args()
    try:
        args.jobs = int(args.jobs)
    except ValueError:
        parser.error('workers must be an integer in 1..8')
    if not 1 <= args.jobs <= 8:
        parser.error('workers must be an integer in 1..8')
    with parser.claim_output(args.output):
        return run(args)


def run(args):
    args.output.mkdir(parents=True, exist_ok=True)
    receipt = args.output / 'receipt.json'
    receipt.unlink(missing_ok=True)
    identity = git_identity()
    source_paths = sorted(list((ROOT / 'scripts/oracle').rglob('*.py')) + [ROOT / 'scripts/reference/receipt_arguments.py', ROOT / 'scripts/reference/local_ownership.py',
                          ROOT / 'scripts/reference/engine_path.py'] + list((ROOT / 'scripts/oracle/rust/src').glob('*.rs'))
                          + list((ROOT / 'tests/oracle').glob('*.gd')) + list((ROOT / 'addons/fortress_rollback/core').glob('*.gd'))
                          + [ROOT / 'docs/reference/pins.json', ROOT / 'scripts/reference/fetch.py', ROOT / 'scripts/reference/run.py',
                             ROOT / 'scripts/reference/owned_process.py', ROOT / 'scripts/oracle/rust/Cargo.toml', ROOT / 'scripts/oracle/rust/Cargo.lock'])
    source_hashes = {str(path.relative_to(ROOT)): digest(path) for path in source_paths}
    engine = resolve_engine(args.godot)
    engine_fingerprint = executable_fingerprint(engine)
    manifest = load_manifest()
    trees = sources(manifest, args.offline)
    source_revision = manifest['sources']['fortress']['revision']
    cargo_manifest = prepare_source_build(ROOT / 'scripts/oracle/rust/Cargo.toml', trees['fortress'], source_revision, CACHE)
    environment = source_build_environment(cargo_manifest, trees['fortress'], source_revision)
    adapter_hashes = upstream_inventory(cargo_manifest.parent)
    upstream_hashes = upstream_inventory(trees['fortress'])
    cargo, _ = setup_rust(manifest, args.offline)
    toolchain = '+' + manifest['rust']['version']
    version, _ = execute([str(cargo), toolchain, '--version'], args.output / 'cargo-version.log')
    rustc_version, _ = execute([str(cargo.with_name('rustc')), toolchain, '--version'], args.output / 'rustc-version.log')
    command = [str(cargo), toolchain, 'build', '--locked', '--bin', 'fortress-development-oracle',
               '--manifest-path', str(cargo_manifest)]
    if args.offline:
        command.append('--offline')
    execute(command, args.output / 'build.log', timeout=600, environment=environment)
    binary = CACHE / 'target/debug/fortress-development-oracle'
    binary_fingerprint = executable_fingerprint(binary)
    engine_version, _ = execute([str(engine), '--version'], args.output / 'engine-version.log')
    cases = []
    control_cases = {}
    inventory = list(scenarios(source_revision=source_revision))
    with ThreadPoolExecutor(max_workers=args.jobs) as workers:
        results = workers.map(lambda case: run_scenario(*case, binary, engine, args.output, source_revision=source_revision), inventory)
        try:
            for (_, scenario), (result, trace) in zip(inventory, results):
                cases.append(result)
                if scenario['players'] == 2 and scenario['check_distance'] == 2:
                    control_cases[scenario['format']] = scenario, trace
        except Exception:
            workers.shutdown(wait=True, cancel_futures=True)
            raise
    controls = versioned_controls(binary, engine, control_cases, args.output)
    require_unchanged('local source inventory', source_hashes,
                      {str(path.relative_to(ROOT)): digest(path) for path in source_paths})
    require_unchanged('upstream source inventory', upstream_hashes, upstream_inventory(trees['fortress']))
    require_unchanged('Cargo adapter inventory', adapter_hashes, upstream_inventory(cargo_manifest.parent))
    require_unchanged('repository identity', identity, git_identity())
    require_unchanged('Rust oracle executable', binary_fingerprint, executable_fingerprint(binary))
    require_unchanged('Godot executable', engine_fingerprint, executable_fingerprint(engine))
    report = {'format': 1, 'passed': True, 'commit': identity['commit'],
        'working_tree_dirty': identity['working_tree_dirty'],
        'upstream_revision': source_revision, 'upstream_archive_sha256': manifest['sources']['fortress']['archive']['digest'],
        'upstream_source_sha256': upstream_hashes, 'upstream_lock_sha256': upstream_hashes['Cargo.lock'],
        'oracle_lock_sha256': digest(ROOT / 'scripts/oracle/rust/Cargo.lock'),
        'manifest_sha256': source_hashes['docs/reference/pins.json'], 'cargo': version.strip(), 'rustc': rustc_version.strip(),
        'binary_sha256': binary_fingerprint['sha256'], 'engine': engine_version.strip(), 'engine_sha256': engine_fingerprint['sha256'],
        'engine_path': str(engine),
        'platform': platform.platform(), 'features': [], 'default_features': False, 'cases': cases, 'negative_controls': controls['1'], 'versioned_negative_controls': controls,
        'source_sha256': source_hashes,
        'limitations': ['Sync-test public API only; no P2P, transport or protocol parity.',
                        'Production Godot sync-test session parity only; P2P parity remains a separate gate.',
                        'Confirmation unavailable through upstream public sync-test API.']}
    receipt.write_text(json.dumps(report, indent=2) + '\n')
    return 0


if __name__ == '__main__':
    sys.exit(main())
