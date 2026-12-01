#!/usr/bin/env python3
"""Observe pinned Rust ReplaySession and production Godot playback against independent frame history."""
import copy
import hashlib
import json
from pathlib import Path
import platform
import re
import struct
import subprocess
import zipfile

from launch import ROOT, CACHE, execute, digest, executable_fingerprint, load_manifest, require_unchanged, sources, setup_rust
from engine_path import resolve_engine
from fetch import fetch
from receipt_arguments import OwnedReceiptParser
from source_build import prepare_source_build, source_build_environment, upstream_inventory
from source_wire import RECOVERY_REVISION, REVIEWED_REVISION, decode_trace

# Preserve the original source label in portable fixtures and serialized controls.
REVISION = REVIEWED_REVISION


def state_bytes(state):
    return struct.pack('<IIII', *state)


def advance(state, row):
    frame, accumulator, rng, pending = state
    for slot, value in enumerate(row):
        accumulator = (accumulator * 33 + value + slot) & 0xffffffff
        rng = (rng * 1664525 + 1013904223) & 0xffffffff
        pending = ((pending + accumulator) & 0xffffffff) ^ rng
    return frame + 1, accumulator, rng, pending


def corpus():
    workloads = [(players, count, mode) for players in (2, 8) for count in (0, 1, 7)
                 for mode in ('plain', 'all', 'sparse', 'first-mismatch', 'last-mismatch')
                 if count != 0 or mode == 'plain']
    workloads += [(players, 64, mode) for players in range(2, 9)
                  for mode in ('plain', 'sparse', 'middle-mismatch')]
    workloads += [(players, count, 'terminal-mismatch') for players in (2, 8) for count in (0, 1, 7)]
    workloads += [(players, count, 'terminal-all') for players in (2, 8) for count in (0, 1, 7)]
    cases = []
    for players, count, mode in workloads:
        seed = 0xffffffff
        state = (0, seed, seed, 0)
        rows, checksums = [], []
        mismatch = {'first-mismatch': 0, 'last-mismatch': count - 1, 'middle-mismatch': count // 2}.get(mode, -1)
        for frame in range(count):
            row = [(seed + frame * 1234567 + slot * 0x1020304) & 0xffffffff for slot in range(players)]
            saved = bytearray(state_bytes(state))
            if frame == mismatch:
                saved[15] ^= 0x80
            checksums.append(None if mode in ('sparse', 'middle-mismatch') and frame % 2 else saved.hex())
            rows.append(row)
            state = advance(state, row)
        cases.append(dict(name=f'{players}p-{count}-{mode}', players=players, seed=seed,
                          validate=mode != 'plain', frames=rows, checksums=checksums))
    return cases + width_corpus()


def width_corpus():
    return [width_case(players, width, mode) for players in (2, 8) for width in (1, 2)
            for mode in ("sparse", "middle-mismatch")]


def width_case(players, width, mode):
    mask = (1 << (width * 8)) - 1
    rows = [[(mask - frame * 37 - slot * 131) & mask for slot in range(players)] for frame in range(64)]
    state = (0, 0xffffffff, 0xffffffff, 0)
    checksums = []
    for frame, row in enumerate(rows):
        saved = bytearray(state_bytes(state))
        if mode == "middle-mismatch" and frame == 32:
            saved[15] ^= 0x80
        checksums.append(saved.hex() if frame % 2 == 0 else None)
        state = advance(state, row)
    return dict(name=f"{players}p-64-u{width * 8}-{mode}", players=players, width=width, seed=0xffffffff,
                validate=True, frames=rows, checksums=checksums)


def encoded(case, version=5):
    """Independent FRRP packing; Rust consumes the original rows, Godot the actual file bytes."""
    width = case.get('width', 4)
    data = b'FRRP' + struct.pack('<HBIIIHBB', version, case['players'], width, len(case['frames']), 0, 0, 8, 0)
    data += b'\0' * width
    for text in ('oracle', '0.1.0', 'fortress-rollback ' + REVISION, str(case['seed']), 'replay-parity-v1'):
        data += bytes([len(text)]) + text.encode('ascii')
    for row, checksum in zip(case['frames'], case['checksums']):
        packed = b''.join(value.to_bytes(width, 'little') for value in row)
        statuses = bytes([1] * case['players']) if version >= 5 else b''
        data += packed + statuses + bytes([checksum is not None])
        if checksum is not None:
            data += bytes.fromhex(checksum)
        # Every frame carries the digest of its own input row.
        data += hashlib.sha256(packed + statuses).digest()[:16]
    if version == 6:
        state = (0, case['seed'], case['seed'], 0)
        for row in case['frames']:
            state = advance(state, row)
        terminal = bytearray(state_bytes(state))
        if case['name'].endswith('-terminal-mismatch'):
            terminal[15] ^= 0x80
        data += terminal
    return data


def expected(case, rust, expert=False, version=5):
    state = (0, case['seed'], case['seed'], 0)
    records, events = [], []
    failure = -1
    for frame, (row, checksum) in enumerate(zip(case['frames'], case['checksums'])):
        saved = state_bytes(state).hex()
        if case['validate'] and (rust or checksum is not None):
            records.append(dict(kind='save', frame=frame, bytes=saved, inputs=[]))
        if case['validate'] and checksum is not None and saved != checksum:
            if not rust:
                failure = frame
                break
            events.append(dict(frame=frame, expected=checksum, actual=saved))
        state = advance(state, row)
        records.append(dict(kind='advance', frame=frame, bytes=state_bytes(state).hex(),
                            inputs=[dict(value=value, status='confirmed') for value in row]))
    if not rust and version == 6 and case['validate'] and failure < 0:
        records.append(dict(kind='save', frame=len(case['frames']), bytes=state_bytes(state).hex(), inputs=[]))
        if case['name'].endswith('-terminal-mismatch'):
            failure = len(case['frames'])
    result = dict(name=case['name'] + (f'-v{version}' if version != 5 else '') + ('-expert' if expert else ''), initial_frame=-1 if rust else 0,
                  current_frame=len(case['frames']) - 1 if rust else state[0],
                  complete=True if rust else failure < 0, records=records, bytes=state_bytes(state).hex())
    if rust:
        result.update(exhausted=True, events=events)
    else:
        result.update(code=16 if failure < 0 else 18, failure_frame=failure, format_version=version)
    if case.get('width', 4) != 4:
        result['input_width'] = case['width']
        if not rust:
            result['failure_comparison'] = 'state_checksum' if failure >= 0 else ''
    return result


def compare(actual, wanted, path='result'):
    """Exact schema and numeric types, before value comparison (bool is not int)."""
    if type(actual) is not type(wanted):
        raise ValueError(f'{path}: type mismatch')
    if isinstance(wanted, dict):
        if actual.keys() != wanted.keys():
            raise ValueError(f'{path}: field mismatch')
        for key in wanted:
            compare(actual[key], wanted[key], f'{path}.{key}')
    elif isinstance(wanted, list):
        if len(actual) != len(wanted):
            raise ValueError(f'{path}: count mismatch')
        for index, (value, target) in enumerate(zip(actual, wanted)):
            compare(value, target, f'{path}[{index}]')
    elif actual != wanted:
        raise ValueError(f'{path}: value mismatch: expected {wanted!r}, actual {actual!r}')


def godot_expected(cases):
    return dict(format=1, cases=[expected(case, False, expert, version) for case in cases for version in (5, 4, 6) for expert in (False, True)])


def acceptance_evidence(observed):
    """Require the observed full-roster workloads, independently of the generated corpus."""
    evidence = []
    for players in range(2, 9):
        for mode in ('plain', 'sparse', 'middle-mismatch'):
            name = f'{players}p-64-{mode}'
            for runtime in ('rust', 'godot'):
                for suffix in ('', '-expert', '-v4', '-v4-expert', '-v6', '-v6-expert') if runtime == 'godot' else ('',):
                    matches = [case for case in observed[runtime]['cases'] if case['name'] == name + suffix]
                    if len(matches) != 1:
                        raise ValueError(f'{runtime}:{name + suffix}: missing or duplicate acceptance workload')
                    case = matches[0]
                    if runtime == 'godot' and (type(case.get('format_version')) is not int or case['format_version'] != (4 if '-v4' in suffix else (6 if '-v6' in suffix else 5))):
                        raise ValueError(f'{runtime}:{name + suffix}: incorrect replay format version')
                    failed = runtime == 'godot' and mode == 'middle-mismatch'
                    count = 32 if failed else 64
                    advances = [record for record in case['records'] if record['kind'] == 'advance']
                    if ([record['frame'] for record in advances] != list(range(count)) or
                            any(type(record['frame']) is not int or len(record['inputs']) != players for record in advances)):
                        raise ValueError(f'{runtime}:{name + suffix}: incomplete player/frame workload')
                    save_frames = [] if mode == 'plain' else list(range(64) if runtime == 'rust' else range(0, count + int(failed), 2))
                    if '-v6' in suffix and mode != 'plain' and not failed:
                        save_frames.append(count)
                    saves = [record for record in case['records'] if record['kind'] == 'save']
                    schedule = []
                    for frame in range(count + int(failed)):
                        if frame in save_frames:
                            schedule.append(('save', frame))
                        if frame < count:
                            schedule.append(('advance', frame))
                    if '-v6' in suffix and mode != 'plain' and not failed:
                        schedule.append(('save', count))
                    if ([record['frame'] for record in saves] != save_frames or
                            any(type(record['frame']) is not int for record in saves) or
                            [(record['kind'], record['frame']) for record in case['records']] != schedule):
                        raise ValueError(f'{runtime}:{name + suffix}: incorrect save frame inventory or request order')
                    if runtime == 'godot' and case['failure_frame'] != (32 if failed else -1):
                        raise ValueError(f'{runtime}:{name + suffix}: missing interior stop')
                    if runtime == 'rust' and [event['frame'] for event in case['events']] != ([32] if mode == 'middle-mismatch' else []):
                        raise ValueError(f'{runtime}:{name + suffix}: missing interior event')
            evidence.append(name)
    return evidence


def width_acceptance_evidence(observed):
    """Bind typed source widths and actual decoded widths to original intermediate histories."""
    evidence = []
    for players in (2, 8):
        for width in (1, 2):
            for mode in ('sparse', 'middle-mismatch'):
                case = width_case(players, width, mode)
                for runtime in ('rust', 'godot'):
                    for version, expert in ((5, False),) if runtime == 'rust' else (
                            (version, expert) for version in (4, 5, 6) for expert in (False, True)):
                        wanted = expected(case, runtime == 'rust', expert, version)
                        matches = [item for item in observed[runtime]['cases'] if item['name'] == wanted['name']]
                        if len(matches) != 1:
                            raise ValueError('missing or duplicate width workload')
                        compare(matches[0], wanted, 'width.' + runtime + '.' + wanted['name'])
                evidence.append(case['name'])
    return evidence


def terminal_acceptance_evidence(observed):
    """Require paired historical absence and terminal comparisons, independent of generated expectations."""
    evidence = []
    inventory = {case['name']: case for case in observed['godot']['cases']}
    if len(inventory) != len(observed['godot']['cases']):
        raise ValueError('duplicate replay terminal workload')
    for players in (2, 8):
        for count in (0, 1, 7):
            for mode in ('terminal-all', 'terminal-mismatch'):
                name = f'{players}p-{count}-{mode}'
                for expert in ('', '-expert'):
                    historical = inventory.get(name + expert)
                    terminal = inventory.get(name + '-v6' + expert)
                    if historical is None or terminal is None:
                        raise ValueError('missing replay terminal workload')
                    failed = mode == 'terminal-mismatch'
                    if (historical['code'] != 16 or historical['failure_frame'] != -1 or not historical['complete']
                            or terminal['code'] != (18 if failed else 16) or terminal['failure_frame'] != (count if failed else -1)
                            or terminal['complete'] != (not failed) or terminal['current_frame'] != count
                            or terminal['format_version'] != 6 or terminal['bytes'] != historical['bytes']):
                        raise ValueError('incorrect terminal comparison outcome')
                    final = dict(kind='save', frame=count, bytes=historical['bytes'], inputs=[])
                    if terminal['records'] != historical['records'] + [final]:
                        raise ValueError('missing or reordered terminal SAVE')
                evidence.append(name)
    return evidence


def controls(observed, wanted):
    inventory = {case['name']: index for index, case in enumerate(wanted['cases'])}
    plain = inventory['2p-1-plain']
    temporal = inventory['2p-7-plain']
    final_mismatch = inventory['2p-1-last-mismatch']
    sparse = inventory['2p-7-sparse']
    middle = inventory['5p-64-middle-mismatch']
    full_roster = inventory['5p-64-plain']
    return reject_mutations(observed, wanted, (
        ('intermediate-state', ('cases', temporal, 'records', 0, 'bytes'), '00' * 16),
        ('confirmed-status', ('cases', plain, 'records', 0, 'inputs', 0, 'status'), 'predicted'),
        ('frame-offset', ('cases', plain, 'current_frame'), 1),
        ('bool-alias', ('format',), True),
        ('missing-final-desync', ('cases', final_mismatch, 'events'), []),
        ('invented-event', ('cases', plain, 'events'), [{'frame': 0, 'expected': '00' * 16, 'actual': '00' * 16}]),
        ('missing-interior-desync', ('cases', middle, 'events'), []),
        ('missing-middle-player', ('cases', full_roster, 'records', 32, 'inputs'),
         observed['cases'][full_roster]['records'][32]['inputs'][:2] + observed['cases'][full_roster]['records'][32]['inputs'][3:]),
        ('missing-sparse-save', ('cases', sparse, 'records'),
         [record for record in observed['cases'][sparse]['records'] if not (record['kind'] == 'save' and record['frame'] == 1)]),
    ))


def expert_controls(observed, wanted):
    """Reject interface-specific faults at independently named trace boundaries."""
    compare(observed, wanted)
    inventory = {case['name']: index for index, case in enumerate(wanted['cases'])}
    validated = inventory['2p-7-all-expert']
    mismatch = inventory['2p-1-first-mismatch-expert']
    records = observed['cases'][validated]['records']
    interior = inventory['5p-64-middle-mismatch-expert']
    callback_interior = inventory['5p-64-middle-mismatch']
    legacy_callback = inventory['5p-64-sparse-v4']
    legacy_expert = inventory['5p-64-sparse-v4-expert']
    return reject_mutations(observed, wanted, (
        ('legacy-callback-format', ('cases', legacy_callback, 'format_version'), 5),
        ('legacy-expert-format', ('cases', legacy_expert, 'format_version'), 5),
        ('legacy-callback-input-status', ('cases', legacy_callback, 'records', 1, 'inputs', 0, 'status'), 'predicted'),
        ('legacy-expert-missing-save', ('cases', legacy_expert, 'records'), observed['cases'][legacy_expert]['records'][1:]),
        ('expert-interior-failure-frame', ('cases', interior, 'failure_frame'), 33),
        ('callback-interior-failure-frame', ('cases', callback_interior, 'failure_frame'), 33),
        ('expert-missing-save', ('cases', validated, 'records'), records[1:]),
        ('expert-duplicate-advance', ('cases', validated, 'records'), records + [records[-1]]),
        ('expert-frame-offset', ('cases', validated, 'records', 0, 'frame'), 1),
        ('expert-intermediate-state', ('cases', validated, 'records', 1, 'bytes'), '00' * 16),
        ('expert-input-status', ('cases', validated, 'records', 1, 'inputs', 0, 'status'), 'predicted'),
        ('expert-advance-after-desync', ('cases', mismatch, 'records'),
         observed['cases'][mismatch]['records'] + [records[1]]),
    ))


def reject_mutations(observed, wanted, mutations, *, compare_result=compare, prefix='result'):
    controls = []
    for name, path, replacement in mutations:
        changed = copy.deepcopy(observed)
        target = changed
        for key in path[:-1]:
            target = target[key]
        target[path[-1]] = replacement
        diagnostic = prefix + ''.join(f'[{key}]' if isinstance(key, int) else '.' + key for key in path)
        try:
            compare_result(changed, wanted)
        except ValueError as error:
            if not str(error).startswith(diagnostic + ':'):
                raise ValueError(f'{name}: rejected at unintended boundary: {error}') from error
            controls.append(name)
        else:
            raise ValueError(f'{name}: mutation was accepted')
    return controls


def fingerprints():
    paths = [*Path(ROOT / 'scripts/oracle').glob('*.py'), ROOT / 'scripts/oracle/rust/src/bin/replay.rs',
             ROOT / 'scripts/oracle/rust/src/bin/replay/remote.rs', ROOT / 'scripts/oracle/rust/src/source_revision.rs',
             ROOT / 'scripts/oracle/rust/Cargo.toml', ROOT / 'scripts/oracle/rust/Cargo.lock',
             ROOT / 'docs/reference/pins.json']
    pending = [ROOT / 'tests/oracle/replay_session_trace.gd', ROOT / 'tests/oracle/replay_remote_trace.gd']
    scripts = set()
    while pending:
        path = pending.pop()
        if path in scripts:
            continue
        scripts.add(path)
        pending.extend(ROOT / match[6:] for match in re.findall(r'(?:preload|load)\("(res://[^"\n]+\.gd)"\)', path.read_text()))
    paths += list(scripts)
    paths += [ROOT / 'scripts/oracle/launch.py', ROOT / 'scripts/reference/fetch.py',
              ROOT / 'scripts/reference/run.py', ROOT / 'scripts/reference/receipt_arguments.py',
              ROOT / 'scripts/reference/local_ownership.py', ROOT / 'scripts/reference/engine_path.py',
              ROOT / 'scripts/reference/owned_process.py']
    return {str(path.relative_to(ROOT)): digest(path) for path in sorted(set(paths))}


def rejection_controls(binary, engine, cases, output):
    """Exercise standalone process bounds, rather than trusting launcher-only validation."""
    command = [str(engine), '--headless', '--path', str(ROOT), '--script', 'res://tests/oracle/replay_session_trace.gd']
    controls = [
        ('rust-byte-limit', [str(binary)], 'x' * 2097153, 'bundle exceeds byte limit'),
        ('rust-empty-bundle', [str(binary)], '[]', 'invalid case count'),
        ('rust-case-limit', [str(binary)], json.dumps([cases[0]] * 65), 'invalid case count'),
    ]
    invalid_file = output / 'oversized.json'
    invalid_file.write_text('x' * 2097153)
    controls.append(('godot-byte-limit', command + ['--', '--bundle', str(invalid_file.resolve())], None, 'invalid bundle file'))
    substituted = output / 'substituted-v4.json'
    case = cases[0]
    substituted.write_text(json.dumps([dict(name=case['name'], seed=case['seed'], validate=case['validate'],
                                           replay=encoded(case).hex(), replay_v4=encoded(case).hex(), replay_v6=encoded(case, 6).hex())]))
    controls.append(('godot-substituted-v4', command + ['--', '--bundle', str(substituted.resolve())], None, 'invalid replay version'))
    for name, invocation, input_text, diagnostic in controls:
        log = output / f'{name}.log'
        try:
            execute(invocation, log, input_text)
        except ValueError:
            text = log.read_text()
            if diagnostic not in text or 'FORTRESS_REPLAY_RESULT ' in text:
                raise ValueError(f'{name}: missing intended standalone rejection')
        else:
            raise ValueError(f'{name}: standalone accepted invalid input')
    return [name for name, *_ in controls]


def verified_engine(engine, manifest, offline, *, cache=CACHE):
    fingerprint = executable_fingerprint(engine)
    arch = {'aarch64': 'arm64', 'x86_64': 'x86_64'}[platform.machine()]
    for version in (manifest['godot']['minimum'], manifest['godot']['current_stable']):
        name = f'Godot_v{version}-stable_linux.{arch}.zip'
        archive = fetch(manifest['artifacts'][name], name, offline, cache=cache)
        with zipfile.ZipFile(archive) as package:
            files = [entry for entry in package.infolist() if not entry.is_dir()]
            if len(files) != 1:
                raise ValueError('unexpected engine archive contents')
            if hashlib.sha256(package.read(files[0])).hexdigest() == fingerprint['sha256']:
                return version, fingerprint
    raise ValueError('engine differs from both verified pinned archives')


def pinned_editor(path, manifest, cache):
    pin, fingerprint = verified_engine(path, manifest, True, cache=cache)
    version = subprocess.check_output([str(path), '--version'], encoding='utf-8', timeout=30).strip()
    if not version.startswith(pin + '.stable') or executable_fingerprint(path) != fingerprint:
        raise ValueError('coverage verifier engine changed or reported a version other than its pin')
    return version, fingerprint


def main():
    parser = OwnedReceiptParser(description=__doc__, receipt='replay.json')
    parser.add_argument('--godot', required=True, help='engine name on PATH or a path to it')
    parser.add_argument('--output', type=Path, default=CACHE / 'results/replay')
    parser.add_argument('--offline', action='store_true')
    args = parser.parse_args()
    with parser.claim_output(args.output):
        return run(args)


def run(args):
    args.output.mkdir(parents=True, exist_ok=True)
    receipt = args.output / 'replay.json'
    receipt.unlink(missing_ok=True)
    engine = resolve_engine(args.godot)
    frozen = fingerprints()
    manifest = load_manifest()
    revision = manifest['sources']['fortress']['revision']
    if revision not in (REVISION, RECOVERY_REVISION):
        raise ValueError('replay adapter revision differs from pinned source')
    version, engine_fingerprint = verified_engine(engine, manifest, args.offline)
    trees = sources(manifest, args.offline)
    cargo, _ = setup_rust(manifest, args.offline)
    cargo_manifest = prepare_source_build(ROOT / 'scripts/oracle/rust/Cargo.toml', trees['fortress'], revision, CACHE)
    environment = source_build_environment(cargo_manifest, trees['fortress'], revision)
    source_hashes = upstream_inventory(trees['fortress'])
    adapter_hashes = upstream_inventory(cargo_manifest.parent)
    recovery = revision == RECOVERY_REVISION
    toolchain = '+' + manifest['rust']['version']
    cargo_version, _ = execute([str(cargo), toolchain, '--version'], args.output / 'cargo-version.log')
    rust_version, _ = execute([str(cargo.with_name('rustc')), toolchain, '--version'], args.output / 'rustc-version.log')
    command = [str(cargo), toolchain, 'build', '--locked', '--bin', 'replay',
               '--manifest-path', str(cargo_manifest)]
    if recovery:
        command.extend(['--features', 'replay-recovery'])
    if args.offline:
        command.append('--offline')
    execute(command, args.output / 'build.log', timeout=600, environment=environment)
    test_command = list(command)
    test_command[2] = 'test'
    execute(test_command, args.output / 'observer-tests.log', timeout=600, environment=environment)
    binary = CACHE / 'target/debug/replay'
    binary_fingerprint = executable_fingerprint(binary)
    cases = corpus()
    scenario = json.dumps(cases, indent=2) + '\n'
    scenario_path = args.output / 'cases.json'
    scenario_path.write_text(scenario, encoding='utf-8')
    bundle = [dict(name=case['name'], seed=case['seed'], validate=case['validate'], replay=encoded(case).hex(),
                   replay_v4=encoded(case, 4).hex(), replay_v6=encoded(case, 6).hex()) for case in cases]
    fixture = args.output / 'files.json'
    fixture_text = json.dumps(bundle, indent=2) + '\n'
    fixture.write_text(fixture_text, encoding='utf-8')
    observations = []
    for repeat in (1, 2):
        stdout, stderr = execute([str(binary)], args.output / f'rust-{repeat}.log', scenario)
        if stderr.strip():
            raise ValueError('Rust replay emitted unexpected stderr')
        rust = decode_trace(stdout)
        wanted = dict(format=1, cases=[expected(case, True) for case in cases])
        compare(rust, wanted)
        stdout, stderr = execute([str(engine), '--headless', '--path', str(ROOT), '--script',
            'res://tests/oracle/replay_session_trace.gd', '--', '--bundle', str(fixture.resolve())], args.output / f'godot-{repeat}.log')
        if any(marker in stdout + stderr for marker in ('SCRIPT ERROR:', 'ERROR:', 'Parse Error:')):
            raise ValueError('Godot replay engine error')
        prefix = 'FORTRESS_REPLAY_RESULT '
        lines = [line[len(prefix):] for line in stdout.splitlines() if line.startswith(prefix)]
        if len(lines) != 1:
            raise ValueError('missing or duplicate Godot replay completion')
        godot = decode_trace(lines[0])
        compare(godot, godot_expected(cases))
        observations.append(dict(rust=rust, godot=godot))
    compare(observations[0], observations[1])
    acceptance = acceptance_evidence(observations[0])
    terminal_acceptance = terminal_acceptance_evidence(observations[0])
    width_acceptance = width_acceptance_evidence(observations[0])
    from replay_width import controls as width_controls
    width_negative = width_controls(binary, engine, args.output, execute)
    negative = controls(observations[0]['rust'], wanted)
    negative += expert_controls(observations[0]['godot'], godot_expected(cases))
    rejected = rejection_controls(binary, engine, cases, args.output)
    from replay_recording import observe as observe_recording
    recording = observe_recording(binary, engine, ROOT, args.output, execute)
    from replay_remote import observe as observe_remote
    remote_recording = observe_remote(binary, engine, ROOT, args.output, execute, recovery=recovery)
    cases_sha256 = hashlib.sha256(scenario.encode('utf-8')).hexdigest()
    files_sha256 = hashlib.sha256(fixture_text.encode('utf-8')).hexdigest()
    require_unchanged('replay scenarios', cases_sha256, digest(scenario_path))
    require_unchanged('replay fixture', files_sha256, digest(fixture))
    require_unchanged('Cargo adapter inventory', adapter_hashes, upstream_inventory(cargo_manifest.parent))
    require_unchanged('upstream source inventory', source_hashes, upstream_inventory(trees['fortress']))
    require_unchanged('local source inventory', frozen, fingerprints())
    require_unchanged('Rust oracle executable', binary_fingerprint, executable_fingerprint(binary))
    require_unchanged('Godot executable', engine_fingerprint, executable_fingerprint(engine))
    receipt.write_text(json.dumps(dict(format=1, passed=True, repeat_equal=True, engine=version,
        engine_sha256=engine_fingerprint['sha256'], engine_path=str(engine), engine_fingerprint=engine_fingerprint,
        binary_sha256=binary_fingerprint['sha256'], binary_path=str(binary), binary_fingerprint=binary_fingerprint,
        cargo=cargo_version.strip(), rustc=rust_version.strip(), features=['replay-recovery'] if recovery else [],
        upstream_revision=revision, upstream_lock_sha256=source_hashes['Cargo.lock'], source_sha256=frozen,
        upstream_archive_sha256=manifest['sources']['fortress']['archive']['digest'], upstream_source_sha256=source_hashes,
        cases_sha256=cases_sha256, files_sha256=files_sha256,
        acceptance_workloads=acceptance, terminal_acceptance_workloads=terminal_acceptance, width_acceptance_workloads=width_acceptance,
        width_negative_controls=width_negative, negative_controls=negative,
        standalone_rejections=rejected, observations=observations[0], recording=recording, remote_recording=remote_recording,
        limitations=[('All-local and two-peer symmetric/asymmetric recording; source final recovery covered in asymmetric and pressure schedules.'
                      if recovery else 'All-local and two-peer symmetric/asymmetric recording; pinned source cannot repair/export final rows without new local input.'),
                     'Native sequential version-4/version-5/version-6 replay; browser replay coverage is in ownership and online probes.',
                     'Godot callback and expert playback check only present checksums and stop before mismatching advances.',
                     'No snapshot seek acceleration or network-fault replay.']), indent=2) + '\n')
    print(f'Replay: {len(cases)} pinned upstream cases and three portable versions and both interfaces passed twice; {len(negative)} negative controls rejected.')


if __name__ == '__main__':
    main()
