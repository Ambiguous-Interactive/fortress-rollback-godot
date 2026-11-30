"""Bind the spectator coverage receipt to the actual model, tools and observations."""
import hashlib
import re
import subprocess

import spectator_host_loss

from engine_path import resolve_engine
from fetch import digest
from launch import executable_fingerprint
from replay_launch import compare, verified_engine
from spectator_model import CONFIG, REQUIRED_INVARIANTS, SPEC, _read_outcome, mutate
from spectator_runtime import TRACE_CONFIG, illegal_advance, projected_module, validate_bundle
from spectator_startup import expected_rust, repair_model, validate_delay_bundle
from spectator_roster import validate_bundle as validate_roster
from spectator_status import expected_bundle as expected_status
from spectator_reordered import expected_bundle as expected_reordered
from source_wire import decode_trace
from tlc_artifact import ARTIFACT

OBSERVERS = {
    'delayed': validate_delay_bundle,
    'roster': validate_roster,
    'statuses': lambda trace: compare(trace, expected_status()),
    'reordered': lambda trace: compare(trace, expected_reordered()),
    'host_loss': spectator_host_loss.validate_godot,
}
SPECTATOR_SOURCE = 'src/sessions/p2p_spectator_session.rs'


def source_inventory(root, tlc_path):
    paths = [*(root / 'scripts/oracle').glob('*.py'), root / 'tests/oracle/spectator_trace.gd',
             *(root / 'addons/fortress_rollback').rglob('*.gd'),
             *(root / 'scripts/reference').glob('*.py'), *(root / 'scripts/oracle/rust').rglob('*.rs'),
             root / 'scripts/oracle/rust/Cargo.toml', root / 'scripts/oracle/rust/Cargo.lock',
             root / 'docs/reference/pins.json', root / 'project.godot', root / tlc_path]
    return {path.relative_to(root).as_posix(): digest(path) for path in sorted(paths)}


def bound_file(path, expected):
    if path.resolve() != path.absolute() or not path.is_file():
        raise ValueError(f'spectator receipt lacks evidence file: {path.parent.name}/{path.name}')
    content = path.read_bytes()
    if hashlib.sha256(content).hexdigest() != expected:
        raise ValueError(f'spectator receipt evidence digest differs: {path.parent.name}/{path.name}')
    return content


def observation(path, report):
    return decode_trace(bound_file(path, report.get('observations_sha256')))


def comparison_error(runtime, revision, observations):
    if not observations.is_dir():
        return 'spectator receipt has incomplete Godot and Rust observations'
    for label, validate in {'': validate_bundle, **OBSERVERS}.items():
        godot = runtime[label] if label else runtime
        rust = godot.get('rust')
        if not completed_report(rust) or rust.get('upstream_revision') != revision:
            return 'spectator receipt has incomplete Rust observations'
        directory = observations / label
        try:
            actual = observation(directory / 'observed.json', godot)
            pinned = observation(directory / 'rust-observed.json', rust)
            validate(actual)
            if label == 'host_loss':
                compare(pinned, spectator_host_loss.expected_rust())
                controls = godot['controls']
                if type(controls) is not dict or controls.keys() != spectator_host_loss.CONTROLS.keys():
                    raise ValueError('incomplete host-loss control inventory')
                for name, diagnostic in spectator_host_loss.CONTROLS.items():
                    evidence = controls[name]
                    if evidence['diagnostic'] != diagnostic:
                        raise ValueError(f'wrong recorded {name} diagnostic')
                    mutant = decode_trace(bound_file(directory / f'{name}.json', evidence['observations_sha256']))
                    spectator_host_loss.reject_control(name, mutant)
            else:
                compare(pinned, expected_rust(actual))
        except (OSError, ValueError, TypeError, KeyError) as error:
            return f'spectator receipt observation mismatch in {label or "playback"}: {error}'
        if type(rust.get('workloads')) is not int or rust['workloads'] != len(actual):
            return 'spectator receipt workload count differs from the observed comparisons'
    return None


def trace_controls(preplay, speed):
    if preplay:
        return {'aligned': True, 'preplay_divergence': False, 'hidden_startup': False}
    if speed == 1:
        return {'aligned': True, 'positive': True, 'illegal_advance': False}
    return {'aligned': True}


def trace_error(runtime):
    expected = [(capacity, speed) for _ in (True, False) for capacity in (2, 3) for speed in (1, 2)]
    traces = runtime.get('traces')
    if (type(traces) is not list or any(type(trace) is not dict or any(type(trace.get(key)) is not int for key in ('capacity', 'speed'))
                                        for trace in traces)
            or [(trace['capacity'], trace['speed']) for trace in traces] != expected):
        return 'spectator receipt has incomplete runtime trace inventory'
    required = {'passed', 'returncode', 'trace_sha256', 'model_sha256', 'config_sha256', 'log_sha256'}
    extras = {'preplay_divergence': {'difference'}, 'illegal_advance': {'observation_index', 'deadlock_cursor'}}
    for index, trace in enumerate(traces):
        preplay = index < 4
        controls = trace_controls(preplay, trace['speed'])
        if set(trace) != {'capacity', 'speed', *controls} | ({'full_ring'} if preplay else set()):
            return f'spectator receipt has unexpected fields for runtime trace {index}'
        for name, accepted in controls.items():
            outcome = trace.get(name)
            if (type(outcome) is not dict or set(outcome) != required | extras.get(name, set()) or outcome.get('passed') is not True
                    or type(outcome.get('returncode')) is not int or (outcome['returncode'] == 0) != accepted):
                return f'spectator receipt lacks the completed {name} check for runtime trace {index}'
    return None


def verify_projection(observations, prefix, recorded, trace, model, control, accepted):
    mode = 'pinned' if control in ('positive', 'preplay_divergence') else control.replace('_', '-')
    directory = observations / (prefix + '-' + mode)
    source = bound_file(directory / SPEC.name, recorded['model_sha256']).decode('utf-8')
    aligned = control in ('aligned', 'hidden_startup')
    if source != (repair_model(model) if aligned else model):
        raise ValueError(f'spectator {directory.name} model differs from the expected pinned projection')
    cursor = 3
    if control == 'preplay_divergence':
        compare(recorded['difference'],
                {'field': 'framesBehind', 'observed': 1, 'model': 0, 'currentFrame': -1, 'lastRecvFrame': 0, 'deadlock_cursor': 3})
    if control == 'illegal_advance':
        trace, target, cursor = illegal_advance(trace)
        if (recorded['observation_index'], recorded['deadlock_cursor']) != (target, cursor):
            raise ValueError('spectator runtime receipt changed the targeted illegal advance')
    generated = bound_file(directory / 'SpectatorRuntime.tla', recorded['trace_sha256']).decode('utf-8')
    if generated != projected_module(trace, aligned, control == 'hidden_startup'):
        raise ValueError(f'spectator {directory.name} projection differs from original observations')
    config = bound_file(directory / 'SpectatorRuntime.cfg', recorded['config_sha256']).decode('utf-8')
    if config != TRACE_CONFIG:
        raise ValueError(f'spectator {directory.name} TLC configuration differs')
    log = bound_file(directory / 'tlc.log', recorded['log_sha256']).decode('utf-8')
    if accepted:
        consumed = re.search(r'(\d+) distinct states found, 0 states left on queue', log)
        if ('No error has been found' not in log or not consumed or int(consumed[1]) != len(trace['observations']) + 2):
            raise ValueError(f'spectator {directory.name} TLC log did not consume the projection')
    else:
        cursor_history = re.findall(r'^cursor = (\d+)$', log, re.MULTILINE)
        if 'Deadlock reached' not in log or not cursor_history or int(cursor_history[-1]) != cursor:
            raise ValueError(f'spectator {directory.name} TLC log rejected a different transition')


def verify_formal_evidence(formal, runtime, observations, model_sha256):
    model = bound_file(observations / 'preplay-2-speed-1-pinned' / SPEC.name, model_sha256).decode('utf-8')
    output = observations.parent
    mutant = bound_file(output / 'mutant' / SPEC.name, formal['mutant_sha256']).decode('utf-8')
    if mutate(model) != mutant:
        raise ValueError('spectator formal mutant differs from the reviewed change')
    bound_file(output / 'mutant' / CONFIG.name, formal['config_sha256'])
    for label in ('pinned', 'mutant'):
        recorded = formal[label]
        if type(recorded) is not dict or type(recorded.get('returncode')) is not int:
            raise ValueError(f'spectator formal {label} has an invalid TLC outcome')
        log = bound_file(output / f'{label}.log', recorded['log_sha256']).decode('utf-8')
        derived = _read_outcome(recorded['returncode'], log, label, expect_ok=label == 'pinned')
        if recorded != {**derived, 'log_sha256': recorded['log_sha256']}:
            raise ValueError(f'spectator formal {label} outcome differs from its TLC log')

    original = observation(observations / 'observed.json', runtime)
    for recorded, trace in zip(runtime['traces'], original, strict=True):
        preplay = trace['preplay']
        label = 'preplay' if preplay else 'started'
        prefix = f"{label}-{trace['capacity']}-speed-{trace['speed']}"
        if preplay:
            full = [state for state in trace['observations'] if state['current'] == -1 and state['backlog'] == trace['capacity']]
            if len(full) != 1 or recorded['full_ring'] != full[0]:
                raise ValueError('spectator receipt full-ring record differs from original observations')
        for name, accepted in trace_controls(preplay, trace['speed']).items():
            verify_projection(observations, prefix, recorded[name], trace, model, name, accepted)


def validated_engine(godot, manifest, cache):
    path = resolve_engine(godot)
    pin, fingerprint = verified_engine(path, manifest, True, cache=cache)
    version = subprocess.check_output([str(path), '--version'], encoding='utf-8', timeout=30).strip()
    if not version.startswith(pin + '.stable') or executable_fingerprint(path) != fingerprint:
        raise ValueError('spectator verifier engine changed or reported a version other than its pin')
    return version, fingerprint['sha256']


def completed_report(report):
    return (type(report) is dict and report.get('complete') is True
            and type(report.get('repetitions')) is int and report['repetitions'] == 2)


def receipt_error(receipt, root, manifest, pinned_files, godot, engine, cache, observations):
    revision = manifest['sources']['fortress']['revision']
    if receipt.get('upstream_revision') != revision:
        return 'spectator receipt upstream revision differs from the pinned source'
    tlc = manifest['artifacts'][ARTIFACT]
    files = source_inventory(root, tlc['repository_path'])
    if receipt.get('source_sha256') != files:
        return 'spectator receipt source inventory differs from the candidate'
    formal = receipt.get('formal')
    model_sha256 = pinned_files[SPEC.as_posix()]
    fields = {'complete', 'java_version', 'spec', 'config', 'spec_sha256', 'config_sha256', 'TLC_sha256',
              'required_invariants', 'pinned', 'mutant', 'mutant_sha256'}
    if (type(formal) is not dict or set(formal) != fields or formal.get('complete') is not True
            or not isinstance(formal.get('java_version'), str) or not formal['java_version']
            or formal.get('spec') != SPEC.as_posix() or formal.get('config') != CONFIG.as_posix()
            or formal.get('spec_sha256') != model_sha256 or formal.get('config_sha256') != pinned_files[CONFIG.as_posix()]
            or formal.get('TLC_sha256') != tlc['digest'] or formal.get('required_invariants') != REQUIRED_INVARIANTS
            or files[tlc['repository_path']] != tlc['digest']):
        return 'spectator receipt formal model differs from the pin'
    runtime = receipt.get('runtime')
    if not completed_report(runtime):
        return 'spectator receipt did not complete the Godot runtime projection'
    if runtime.get('engine_version') != engine:
        return 'spectator receipt Godot version differs from the declared engine gate'
    if runtime.get('pinned_runtime_sha256') != pinned_files[SPECTATOR_SOURCE]:
        return 'spectator receipt upstream runtime digest differs from the pinned source'
    if any(not completed_report(runtime.get(key)) for key in OBSERVERS):
        return 'spectator receipt has incomplete runtime comparisons'
    if error := trace_error(runtime) or comparison_error(runtime, revision, observations):
        return error
    try:
        verify_formal_evidence(formal, runtime, observations, model_sha256)
    except (OSError, ValueError, TypeError, KeyError) as error:
        return f'spectator receipt formal evidence differs: {error}'
    if (engine, runtime.get('engine_sha256')) != validated_engine(godot, manifest, cache):
        return 'spectator receipt engine bytes differ from the verifying pinned executable'
    return None
