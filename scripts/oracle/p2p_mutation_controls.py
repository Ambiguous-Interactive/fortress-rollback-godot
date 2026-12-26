"""Qualify first-divergence reduction against individual production peer faults."""

from contextlib import contextmanager
from dataclasses import dataclass
from difflib import unified_diff
import json
from pathlib import Path
from shutil import copy2, copytree
from tempfile import TemporaryDirectory

import p2p_artifact as artifact
from p2p_shrink import packet_origins


def step(time, peer=0):
    return dict(kind='step', peer=peer, now_us=time, bytes='15000000')


def deliver(time, packet):
    return dict(kind='deliver', now_us=time, packet=packet)


def poll(time):
    return dict(kind='poll', peer=1, now_us=time)


@dataclass(frozen=True)
class Control:
    boundary: str
    path: str
    original: str
    mutant: str
    operations: tuple
    diagnostic: str


CONTROLS = {
    'queue': Control(
        'Input queue repeat-last prediction',
        'core/input_queue.gd',
        '_prediction_bytes = _last_actual.duplicate()',
        '_prediction_bytes = _neutral.duplicate()',
        (step(2), deliver(3, 0), step(4, 1), step(5, 1)),
        'requests mismatch',
    ),
    'off-by-one': Control(
        'Session forward admission at the prediction limit',
        'core/session.gd',
        'return ahead < _config.max_prediction_frames',
        'return ahead <= _config.max_prediction_frames',
        (step(2), step(3), step(4)),
        'error mismatch',
    ),
    'duplicate-ack': Control(
        'Input endpoint standalone ACK admission',
        'protocol/input_endpoint.gd',
        '\t\t_ack(plan, message.ack_frame)\n\t\t_trace(plan, "receive_ack",',
        '\t\tvar is_duplicate: bool = message.ack_frame == plan.state.last_acked_frame and message.ack_frame >= 0\n'
        '\t\t_ack(plan, message.ack_frame + int(is_duplicate))\n\t\t_trace(plan, "receive_ack",',
        (step(2), deliver(3, 0), deliver(4, 1), step(5), deliver(200006, 1)),
        'outgoing mismatch',
    ),
    'confirmed-prefix': Control(
        'Session callback input projection during resimulation',
        'core/session.gd',
        'inputs._statuses[player] = _input_status(player, step.y, inputs._statuses[player])',
        'var corrected_remote: bool = step.y < _current and inputs._statuses[player] == Queue.Status.CONFIRMED and (_local_mask & (1 << player)) == 0\n'
        '\t\t\tif corrected_remote:\n'
        '\t\t\t\tinputs._bytes[player] = _config.neutral_input\n'
        '\t\t\tinputs._statuses[player] = _input_status(player, step.y, inputs._statuses[player])',
        (step(2), step(3, 1), deliver(4, 0), step(5, 1)),
        'submitted confirmed prefix frame 0 slot 0',
    ),
}


@contextmanager
def apply_control(project, control, output):
    path = 'addons/fortress_rollback/' + control.path
    target = project / path
    original = target.read_text(encoding='utf-8')
    if original.count(control.original) != 1:
        raise ValueError(f'mutation boundary changed: {control.boundary}')
    mutant = original.replace(control.original, control.mutant)
    patch = output / 'mutation.diff'
    patch.write_text(''.join(unified_diff(original.splitlines(keepends=True), mutant.splitlines(keepends=True),
                                         fromfile='a/' + path, tofile='b/' + path)), encoding='utf-8')
    original_hash = artifact.digest(target)
    target.write_text(mutant, encoding='utf-8')
    try:
        yield dict(boundary=control.boundary, path=path, patch=patch.name, patch_sha256=artifact.digest(patch),
                   original_sha256=original_hash, mutated_sha256=artifact.digest(target))
    finally:
        target.write_text(original, encoding='utf-8')


def bracketed_scenario(control):
    # Idle polls bracket the smallest intended witness and must disappear.
    operations = [poll(1), *control.operations, poll(control.operations[-1]['now_us'] + 1)]
    return dict(format=1, players=2, input_delay=0, max_prediction=2, operations=operations)


def verify_control(binary, engine, project, output, control, source_revision):
    observer = project / 'tests/oracle/p2p_trace.gd'
    options = dict(source_revision=source_revision, observer=observer, project=project)
    last = len(control.operations)
    scenario = bracketed_scenario(control)
    unmutated = output / 'unmutated'
    unmutated.mkdir(exist_ok=True)
    matched = artifact.replay(binary, engine, scenario, unmutated, None, False, **options)
    with apply_control(project, control, output) as mutation:
        failure = f'operation {last}: {control.diagnostic}'
        reproduced = artifact.replay(binary, engine, scenario, output, failure, True, **options)
    if reproduced['source_sha256'] != matched['source_sha256'] or reproduced['actual_sha256'] == matched['actual_sha256']:
        raise ValueError(f'mutation did not isolate Godot observation: {control.boundary}')

    minimized = reproduced['minimized']
    retained = minimized['retained_operations']
    if (retained != list(range(1, last + 1)) or minimized['original_diagnostic_operation'] != last
            or minimized['minimized_failure'] != f'operation {last - 1}: {control.diagnostic}'):
        raise ValueError(f'mutation reduction changed its witness: {control.boundary}')

    submitted = output / 'artifact-minimized-scenario.json'
    reduced, _ = artifact.read_scenario(submitted)
    expected = json.loads((output / 'artifact-minimized-source.json').read_text(encoding='utf-8'))
    matched_minimized = artifact.replay_godot('minimized-unmutated', engine, submitted, reduced, expected, None,
                                             unmutated, source_revision, observer, project=project)
    origins = packet_origins(expected, retained)
    deliveries = {str(position): origins[op['packet']] for position, op in zip(retained, reduced['operations'], strict=True) if op['kind'] == 'deliver'}
    diagnostic_index = retained.index(minimized['original_diagnostic_operation'])
    outgoing = [origins[packet] for packet in expected['records'][diagnostic_index]['outgoing']]
    return dict(**mutation, delivery_origins=deliveries,
                diagnostic_outgoing_origins=outgoing, unmutated=matched, minimized_unmutated=matched_minimized, mutant=reproduced)


@contextmanager
def disposable_project():
    scratch = artifact.ROOT / '.cache/scratch'
    scratch.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(prefix='p2p-mutations-', dir=scratch) as directory:
        project = Path(directory)
        copy2(artifact.ROOT / 'project.godot', project)
        for relative in ('addons/fortress_rollback', 'tests/oracle'):
            copytree(artifact.ROOT / relative, project / relative)
        yield project


def replay_confirmed_prefix_control(binary, engine, scenario, output, *, source_revision):
    control = CONTROLS['confirmed-prefix']
    if scenario != bracketed_scenario(control):
        raise ValueError('confirmed-prefix control requires its fixed scenario')
    failure = f'operation {len(control.operations)}: {control.diagnostic}'
    with disposable_project() as project, apply_control(project, control, output) as mutation:
        result = artifact.replay(binary, engine, scenario, output, failure, False, source_revision=source_revision,
                                 observer=project / 'tests/oracle/p2p_trace.gd', project=project)
    return dict(result, mutation=mutation)


def qualify(binary, engine, output, *, source_revision):
    output = output / 'control-peer-mutations'
    output.mkdir(exist_ok=True)
    results = {}
    with disposable_project() as project:
        for name, control in CONTROLS.items():
            case_output = output / name
            case_output.mkdir(exist_ok=True)
            results[name] = verify_control(binary, engine, project, case_output, control, source_revision)
            print(f'{name}: {results[name]["mutant"]["minimized"]["minimized_failure"]}', flush=True)
    return results
