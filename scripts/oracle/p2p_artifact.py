"""Replay a submitted P2P schedule and confirm a bounded reduction of a named disagreement."""

import hashlib
import json
import subprocess

from launch import execute, ROOT
from fetch import digest
from p2p_contract import compare, validate, validate_scenario
from p2p_shrink import DEFAULT_BUDGET, minimize, original_diagnostic_position, packet_origins, require_delivery_origins
from p2p_topology import minimize_topology
from source_wire import decode_trace


PREFIX = 'FORTRESS_P2P_RESULT '
OBSERVER = ROOT / 'tests/oracle/p2p_trace.gd'


class ObservationError(ValueError):
    """A successful Godot process emitted invalid observer evidence."""


def parse_godot(stdout, stderr):
    if any(marker in stdout + stderr for marker in ('SCRIPT ERROR:', 'ERROR:', 'Parse Error:')):
        raise ObservationError('Godot engine error')
    rows = [line[len(PREFIX):] for line in stdout.splitlines() if line.startswith(PREFIX)]
    if len(rows) != 1:
        raise ObservationError('missing/duplicate Godot completion')
    try:
        return decode_trace(rows[0])
    except ValueError as error:
        raise ObservationError(str(error)) from error


def read_scenario(path):
    """Capture exact artifact bytes before launching either runtime."""
    with path.open('rb') as stream:
        contents = stream.read(32000001)
    if len(contents) > 32000000:
        raise ValueError('scenario artifact size bound')
    value = decode_trace(contents.decode('utf-8'))
    validate_scenario(value)
    return value, hashlib.sha256(contents).hexdigest()


def replay_source(binary, submitted, scenario, output, name, *, source_revision, log_label='rust'):
    results = []
    contents = submitted.read_text(encoding='utf-8')
    for repeat in (1, 2):
        stdout, stderr = execute([str(binary)], output / f'{name}-{log_label}-{repeat}.log', contents)
        if stderr.strip():
            raise ValueError('source stderr')
        value = decode_trace(stdout)
        validate(value, scenario, True, source_revision=source_revision)
        results.append(value)
    if results[0] != results[1]:
        raise ValueError('source process repeat mismatch')
    verified, stderr = execute([str(binary), '--validate-trace'], output / f'{name}-raw-validate.log', json.dumps(results[0]))
    validation = decode_trace(verified)
    if (stderr.strip() or type(validation) is not dict or set(validation) != {'complete', 'packets'}
            or validation['complete'] is not True or type(validation['packets']) is not int
            or validation['packets'] != len(results[0]['packets'])):
        raise ValueError('raw compression validator completion')
    (output / f'{name}-source.json').write_text(json.dumps(results[0], indent=2) + '\n', encoding='utf-8')
    return results[0]


def observe_godot(engine, submitted, log, observer=OBSERVER):
    stdout, stderr = execute([str(engine), '--headless', '--path', str(ROOT), '--script',
                             str(observer.resolve()), '--', '--scenario', str(submitted.resolve())], log)
    return parse_godot(stdout, stderr)


def comparison_diagnostic(actual, expected, scenario, source_revision):
    try:
        compare(actual, expected, scenario, source_revision=source_revision)
    except ValueError as disagreement:
        return str(disagreement)
    return None


def replay_godot(name, engine, submitted, scenario, expected, failure, output, source_revision, observer=OBSERVER):
    observations = []
    artifacts = []
    for repeat in (1, 2):
        log = output / f'{name}-godot-{repeat}.log'
        try:
            actual = observe_godot(engine, submitted, log, observer)
        except ObservationError as error:
            diagnostic = str(error)
            observations.append(log.read_bytes())
            artifacts.append(log)
        else:
            artifact = output / f'{name}-actual-{repeat}.json'
            artifact.write_text(json.dumps(actual, indent=2) + '\n', encoding='utf-8')
            diagnostic = comparison_diagnostic(actual, expected, scenario, source_revision)
            observations.append(actual)
            artifacts.append(artifact)
        if diagnostic != failure:
            raise ValueError(f'{name}: expected diagnostic {failure!r} on repeat {repeat}, observed {diagnostic!r}')
    if observations[0] != observations[1]:
        raise ValueError(f'{name}: Godot repeat mismatch')
    return {'actual_artifact': artifacts[0].name, 'actual_sha256': digest(artifacts[0])}


def replay(binary, engine, scenario, output, failure, reduce, *, source_revision, observer=OBSERVER, topology=False):
    name = 'artifact'
    report_path = output / f'{name}-minimized-report.json'
    report_path.unlink(missing_ok=True)
    submitted = output / f'{name}-scenario.json'
    submitted.write_text(json.dumps(scenario, indent=2) + '\n', encoding='utf-8')
    expected = replay_source(binary, submitted, scenario, output, name, source_revision=source_revision)
    actual = replay_godot(name, engine, submitted, scenario, expected, failure, output, source_revision, observer)
    receipt = {'name': name, 'outcome': 'matched' if failure is None else 'reproduced',
               'diagnostic': failure, 'operations': len(scenario['operations']), 'packets': len(expected['packets']),
               'scenario_sha256': digest(submitted), 'source_sha256': digest(output / f'{name}-source.json'),
               **actual, 'fresh_process_repeat_equal': True}
    if reduce or topology:
        receipt['minimized'] = shrink(name, binary, engine, scenario, expected, failure, output,
                                      source_revision=source_revision, observer=observer, topology=topology)
    print(f'{name}: {receipt["outcome"]} on both fresh Rust and Godot runs', flush=True)
    return receipt


def shrink(name, binary, engine, scenario, expected, failure, output, *, source_revision, observer=OBSERVER, topology=False):
    """Reduce only while replay keeps the same diagnostic, then confirm the result twice."""
    operations = scenario['operations']
    origins = packet_origins(expected, range(len(operations)))

    def probe(candidate, check_origins):
        try:
            validate_scenario(candidate)
            stdout, stderr = execute([str(binary)], output / f'{name}-shrink-source.log', json.dumps(candidate))
            if stderr.strip():
                return None, None
            value = decode_trace(stdout)
            validate(value, candidate, True, source_revision=source_revision)
            check_origins(value)
            submitted = output / f'{name}-shrink-scenario.json'
            submitted.write_text(json.dumps(candidate, indent=2) + '\n', encoding='utf-8')
            try:
                actual = observe_godot(engine, submitted, output / f'{name}-shrink-godot.log', observer)
            except ObservationError as error:
                return str(error), value
        except (ValueError, subprocess.TimeoutExpired, OSError):
            return None, None
        return comparison_diagnostic(actual, value, candidate, source_revision), value

    def operation_probe(candidate, kept):
        def check_origins(trace):
            require_delivery_origins(scenario['operations'], candidate['operations'], kept, origins, trace)
        diagnosis, trace = probe(candidate, check_origins)
        if original_diagnostic_position(diagnosis, trace, kept) != failure_position:
            return None
        return diagnosis

    budget = DEFAULT_BUDGET
    initial_failure = failure
    projection = None
    topology_probes = 0
    if topology:
        def roster_probe(candidate):
            return probe(candidate.scenario, candidate.check)

        projection, expected, failure, topology_probes = minimize_topology(scenario, expected, origins, failure, roster_probe, budget)
        scenario = projection.scenario
        origins = packet_origins(expected, range(len(scenario['operations'])))
        budget -= topology_probes
    failure_position = original_diagnostic_position(failure, expected, range(len(scenario['operations'])))

    counts = [len(record['outgoing']) for record in expected['records']]
    reduced, kept, message, stats = minimize(scenario, counts, failure, operation_probe, budget)
    stats.update(probes=stats['probes'] + topology_probes, removed=len(operations) - len(reduced['operations']), original_operations=len(operations))
    reduced_name = f'{name}-minimized'
    submitted = output / f'{reduced_name}-scenario.json'
    submitted.write_text(json.dumps(reduced, indent=2) + '\n', encoding='utf-8')
    report_path = output / f'{reduced_name}-report.json'
    report = {'case': name, 'original_failure': initial_failure, 'minimized_failure': message, 'statistics': stats}
    if projection is not None:
        report['topology'] = {'slots': projection.slots, 'endpoints': projection.endpoints,
                              'retained_operations': [projection.positions[index] for index in kept], 'probes': topology_probes}
    try:
        reduced_source = replay_source(binary, submitted, reduced, output, reduced_name, source_revision=source_revision, log_label='source')
        require_delivery_origins(scenario['operations'], reduced['operations'], kept, origins, reduced_source)
        if original_diagnostic_position(message, reduced_source, kept) != failure_position:
            raise ValueError('fresh confirmation changed the original diagnostic position')
        actual = replay_godot(reduced_name, engine, submitted, reduced, reduced_source, message, output, source_revision, observer)
    except (ValueError, subprocess.TimeoutExpired, OSError) as error:
        report.update({'outcome': 'aborted', 'error': str(error)})
        report_path.write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
        raise ValueError(f'{name}: differential confirmation aborted: {error}; original failure: {initial_failure}') from error
    report.update({'outcome': 'reproduced', 'scenario_sha256': digest(submitted),
                   'source_sha256': digest(output / f'{reduced_name}-source.json'), **actual})
    report_path.write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
    return report


def confirm_reduction(binary, engine, scenario, output, *, source_revision):
    """Corrupt the observed delay-raise frontier in a disposable copy of the live observer."""
    output = output / 'control-confirmed-frontier-reduction'
    output.mkdir(exist_ok=True)
    observer = output / 'observer.gd'
    contents = OBSERVER.read_text(encoding='utf-8')
    anchor = '"confirmed_frame": peer.status().confirmed_frame,'
    mutation = '"confirmed_frame": maxi(-1, peer.status().confirmed_frame - 1) if op.kind == "delay" else peer.status().confirmed_frame,'
    delays = [index for index, operation in enumerate(scenario['operations']) if operation['kind'] == 'delay']
    if contents.count(anchor) != 1 or len(delays) != 1:
        raise ValueError('confirmed-frontier reduction control boundary')
    observer.write_text(contents.replace(anchor, mutation), encoding='utf-8')
    failure = f'operation {delays[0]}: confirmed_frame mismatch'
    result = replay(binary, engine, scenario, output, failure, True, source_revision=source_revision, observer=observer)
    reduced = result['minimized']
    if reduced['minimized_failure'] != 'operation 3: confirmed_frame mismatch' or reduced['statistics']['final_operations'] != 4:
        raise ValueError('confirmed-frontier reduction control did not retain the four-operation witness')
    result['observer_sha256'] = digest(observer)
    return result
