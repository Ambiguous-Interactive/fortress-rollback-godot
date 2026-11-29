"""Bind the spectator coverage receipt to the actual model, tools and observations."""
import hashlib
import json
import subprocess

from engine_path import resolve_engine
from fetch import digest
from replay_launch import compare, verified_engine
from spectator_model import CONFIG, SPEC
from spectator_runtime import validate_bundle
from spectator_startup import expected_rust, validate_delay_bundle
from spectator_roster import validate_bundle as validate_roster
from spectator_status import expected_bundle as expected_status
from spectator_reordered import expected_bundle as expected_reordered
from tlc_artifact import ARTIFACT

OBSERVERS = {
    'delayed': validate_delay_bundle,
    'roster': validate_roster,
    'statuses': lambda trace: compare(trace, expected_status()),
    'reordered': lambda trace: compare(trace, expected_reordered()),
}
SPECTATOR_SOURCE = 'src/sessions/p2p_spectator_session.rs'


def source_inventory(root, tlc_path):
    paths = [*(root / 'scripts/oracle').glob('*.py'), root / 'tests/oracle/spectator_trace.gd',
             *(root / 'addons/fortress_rollback').rglob('*.gd'),
             *(root / 'scripts/reference').glob('*.py'), *(root / 'scripts/oracle/rust').rglob('*.rs'),
             root / 'scripts/oracle/rust/Cargo.toml', root / 'scripts/oracle/rust/Cargo.lock',
             root / 'docs/reference/pins.json', root / tlc_path]
    return {path.relative_to(root).as_posix(): digest(path) for path in sorted(paths)}


def observation(path, report):
    if path.resolve() != path.absolute() or not path.is_file():
        raise ValueError(f'spectator receipt lacks observation file: {path.name}')
    content = path.read_bytes()
    if hashlib.sha256(content).hexdigest() != report.get('observations_sha256'):
        raise ValueError(f'spectator receipt observation digest differs: {path.name}')
    return json.loads(content)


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
            compare(pinned, expected_rust(actual))
        except (OSError, ValueError, TypeError, KeyError) as error:
            return f'spectator receipt observation mismatch in {label or "playback"}: {error}'
        if type(rust.get('workloads')) is not int or rust['workloads'] != len(actual):
            return 'spectator receipt workload count differs from the observed comparisons'
    return None


def trace_error(runtime, model_sha256):
    expected = [(capacity, speed) for _ in (True, False) for capacity in (2, 3) for speed in (1, 2)]
    traces = runtime.get('traces')
    if (type(traces) is not list or any(type(trace) is not dict or any(type(trace.get(key)) is not int for key in ('capacity', 'speed'))
                                        for trace in traces)
            or [(trace['capacity'], trace['speed']) for trace in traces] != expected):
        return 'spectator receipt has incomplete runtime trace inventory'
    for index, trace in enumerate(traces):
        controls = {'aligned': True}
        if index < 4:
            controls.update(preplay_divergence=False, hidden_startup=False)
        elif trace['speed'] == 1:
            controls.update(positive=True, illegal_advance=False)
        for name, accepted in controls.items():
            outcome = trace.get(name)
            if (type(outcome) is not dict or outcome.get('passed') is not True or type(outcome.get('returncode')) is not int
                    or (outcome['returncode'] == 0) != accepted):
                return f'spectator receipt lacks the completed {name} check for runtime trace {index}'
            if name in ('preplay_divergence', 'positive', 'illegal_advance') and outcome.get('model_sha256') != model_sha256:
                return f'spectator receipt {name} used a model other than the pinned model'
    return None


def validated_engine(godot, manifest, cache):
    path = resolve_engine(godot)
    pin, fingerprint = verified_engine(path, manifest, True, cache=cache)
    version = subprocess.check_output([str(path), '--version'], encoding='utf-8', timeout=30).strip()
    if not version.startswith(pin + '.stable') or digest(path) != fingerprint['sha256']:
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
    if (type(formal) is not dict or formal.get('complete') is not True or formal.get('spec_sha256') != model_sha256
            or formal.get('config_sha256') != pinned_files[CONFIG.as_posix()] or formal.get('TLC_sha256') != tlc['digest']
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
    if error := trace_error(runtime, model_sha256) or comparison_error(runtime, revision, observations):
        return error
    if (engine, runtime.get('engine_sha256')) != validated_engine(godot, manifest, cache):
        return 'spectator receipt engine bytes differ from the verifying pinned executable'
    return None
