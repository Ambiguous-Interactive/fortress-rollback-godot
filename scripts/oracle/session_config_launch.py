#!/usr/bin/env python3
"""Compare pinned Rust and Godot session defaults and startup boundaries."""

import json
from pathlib import Path
import sys

from launch import CACHE, ROOT, execute, executable_fingerprint, git_identity, load_manifest, require_unchanged, setup_rust, sources
from coverage_bundle import native_cases
from engine_path import resolve_engine
from fetch import MANIFEST, digest
from receipt_arguments import OwnedReceiptParser
from replay_launch import verified_engine
from source_build import prepare_source_build, source_build_environment, upstream_inventory
from source_wire import decode_trace

SUITE = 'res://tests/unit/test_session_config.gd'
OBSERVED_FIELDS = {
    'defaults': set('players prediction check_distance input_delay queue snapshot_slots dense_snapshots checksum_interval checksum_history'.split()),
    'bounds': set(('queue_minimum raw_delay_maximum raw_delay_rejection session_delay_118 session_delay_119 session_delay_120 '
                   'lockstep_prediction lockstep_history prediction_128 prediction_129 check_distance_below_window check_distance_at_window '
                   'checksum_interval_off checksum_interval_one checksum_interval_zero_as_on checksum_history_zero checksum_history_one '
                   'checksum_history_4097').split()),
}
CASES = OBSERVED_FIELDS.keys()
SEED = 1701
# The Rust adapter and Godot suite check the originating codes before this comparison.
# Keep the two observations for each reviewed difference and each equivalent rejection.
REVIEWED_PAIRS = {
    ('defaults', 'checksum_history'): (32, 128),
    ('bounds', 'raw_delay_rejection'): ('FrameDelayTooLarge', 'invalid_queue_configuration'),
    ('bounds', 'prediction_129'): (129, 'invalid_session_configuration'),
    ('bounds', 'session_delay_119'): (119, 'invalid_session_configuration'),
    ('bounds', 'session_delay_120'): ('max_prediction + input_delay', 'invalid_session_configuration'),
    ('bounds', 'check_distance_at_window'): ('CheckDistanceTooLarge', 8),
    ('bounds', 'checksum_interval_zero_as_on'): ('desync_detection.interval', 'disabled'),
    ('bounds', 'checksum_history_zero'): ('max_checksum_history', 'invalid_lifecycle_options'),
    ('bounds', 'checksum_history_4097'): (True, False),
}


def compare(rust, godot):
    compared = 0
    for case, fields in OBSERVED_FIELDS.items():
        for label, observations in [('Rust', rust), ('Godot', godot)]:
            observed = observations.get(case)
            if type(observed) is not dict:
                raise ValueError(f'{label} {case}: missing or invalid configuration observations')
            if observed.keys() != fields:
                raise ValueError(f'{label} {case}: missing {sorted(fields - observed.keys())}, unexpected {sorted(observed.keys() - fields)}')
        for field, upstream in sorted(rust[case].items()):
            local = godot[case][field]
            expected = REVIEWED_PAIRS.get((case, field), (upstream, upstream))
            # JSON encodes bool independently of numbers. Python equality alone does not.
            if tuple((type(value), value) for value in (upstream, local)) != tuple((type(value), value) for value in expected):
                raise ValueError(f'{case}.{field}: got Rust {upstream!r}, Godot {local!r}, expected {expected!r}')
            compared += 1
    return compared


def observed_godot(receipt, path, commit, version, fingerprint):
    if native_cases(receipt, path, commit, digest(MANIFEST), version, fingerprint['sha256'], SEED) != {(SUITE, case) for case in CASES}:
        raise ValueError('Godot did not complete both configuration cases')
    observed = {}
    for record in receipt['runs'][0]['result']['records']:
        states = record['runs'][0]['states']
        if len(states) != 1 or states[0]['frame'] != 0:
            raise ValueError(f'{record["case"]}: Godot observation missing or duplicated')
        observed[record['case']] = decode_trace(bytes.fromhex(states[0]['bytes']).decode('utf-8'))
    return observed


def run(args):
    args.output.mkdir(parents=True, exist_ok=True)
    receipt_path = args.output / 'receipt.json'
    receipt_path.unlink(missing_ok=True)
    manifest = load_manifest()
    pin = manifest['sources']['fortress']
    revision = pin['revision']
    identity = git_identity()
    if identity['working_tree_dirty']:
        raise ValueError('configuration evidence requires a clean checkout')
    engine = resolve_engine(args.godot)
    engine_pin, fingerprint = verified_engine(engine, manifest, args.offline)
    upstream = sources({**manifest, 'sources': {'fortress': pin}}, args.offline)['fortress']
    upstream_hashes = upstream_inventory(upstream)
    oracle = ROOT / 'scripts/oracle/rust/Cargo.toml'
    adapter = prepare_source_build(oracle, upstream, revision, CACHE)
    adapter_hashes = upstream_inventory(adapter.parent)
    cargo, _ = setup_rust(manifest, args.offline)
    environment = source_build_environment(adapter, upstream, revision)
    target = CACHE / 'target' / f'session-config-{revision}'
    environment['CARGO_TARGET_DIR'] = str(target)
    cargo_command = [str(cargo), '+' + manifest['rust']['version']]
    locked = ['--locked', '--no-default-features', '--manifest-path', str(adapter)]
    if args.offline:
        locked.append('--offline')
    enabled_features, _ = execute(cargo_command + ['tree', *locked, '--depth', '0', '--invert', 'fortress-rollback', '--format', '{f}', '--prefix', 'none'],
                                  args.output / 'feature-tree.log', environment=environment)
    if enabled_features.strip():
        raise ValueError(f'Fortress features differ from the baseline: {enabled_features.strip()}')
    execute(cargo_command + ['build', *locked, '--bin', 'session_config'], args.output / 'build.log', timeout=600, environment=environment)
    binary = target / 'debug/session_config'
    binary_fingerprint = executable_fingerprint(binary)
    rust_runs = []
    for repeat in (1, 2):
        stdout, stderr = execute([str(binary)], args.output / f'rust-{repeat}.log')
        value = decode_trace(stdout)
        if stderr or set(value) != CASES | {'source_revision'} or value.pop('source_revision') != revision:
            raise ValueError('Rust configuration observations are incomplete or from another pin')
        rust_runs.append(value)
    require_unchanged('Rust fresh-process observation', rust_runs[0], rust_runs[1])
    native = args.output / 'native.json'
    execute([sys.executable, 'scripts/run_godot_tests.py', '--godot', str(engine), '--suite', SUITE, '--jobs', '1',
             '--seed', str(SEED), '--verify-inventory', '--results', str(native)], args.output / 'godot.log', timeout=720)
    receipt = decode_trace(native.read_text())
    version = receipt['engine']
    if not version.startswith(engine_pin + '.stable'):
        raise ValueError('Godot configuration observations name a different editor pin')
    godot = observed_godot(receipt, native, identity['commit'], version, fingerprint)
    compared = compare(rust_runs[0], godot)
    require_unchanged('Godot executable', fingerprint, executable_fingerprint(engine))
    require_unchanged('Rust executable', binary_fingerprint, executable_fingerprint(binary))
    require_unchanged('pinned Fortress tree', upstream_hashes, upstream_inventory(upstream))
    require_unchanged('Rust oracle source', adapter_hashes, upstream_inventory(adapter.parent))
    require_unchanged('checkout identity', identity, git_identity())
    result = {
        **identity, 'passed': True, 'upstream_revision': revision, 'archive_sha256': pin['archive']['digest'],
        'rust_version': manifest['rust']['version'], 'rust_binary_sha256': binary_fingerprint['sha256'], 'oracle_lock_sha256': digest(oracle.with_name('Cargo.lock')),
        'default_features': False, 'features': [], 'engine': version, 'engine_sha256': fingerprint['sha256'], 'native_receipt_sha256': digest(native),
        'rust': rust_runs[0], 'godot': godot, 'fields_compared': compared, 'repeat_equal': True,
    }
    receipt_path.write_text(json.dumps(result, indent=2) + '\n')
    print(f'Session configuration: {version}, {compared} observations, {len(REVIEWED_PAIRS)} reviewed pairs, Rust and Godot repeated')


def main():
    parser = OwnedReceiptParser(description=__doc__, receipt='receipt.json')
    parser.add_argument('--godot', required=True)
    parser.add_argument('--offline', action='store_true')
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    args.output = args.output.absolute()
    with parser.claim_output(args.output):
        run(args)


if __name__ == '__main__':
    main()
