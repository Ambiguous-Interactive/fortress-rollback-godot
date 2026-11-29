"""Run the post-wrap gameplay witness through individually altered addon copies."""

from dataclasses import dataclass
from difflib import unified_diff
import json

import p2p_artifact as artifact
from p2p_mutation_controls import disposable_project
from p2p_shrink import packet_origins


@dataclass(frozen=True)
class Control:
    operation: int
    peer: int
    frame: int
    receipt: int
    packet_kind: str
    diagnostic: str
    script: str
    original: str
    replacement: str


CONTROLS = {
    'repair_load': Control(
        775, 1, 128, 768, 'input', 'unrecognized error', 'session.gd',
        '\t\t_plan.append(Vector2i(Kind.LOAD, rollback))',
        '\t\tif rollback != 128:\n\t\t\t_plan.append(Vector2i(Kind.LOAD, rollback))',
    ),
    'early_confirmation': Control(
        777, 0, 129, 782, 'input', 'operation 777: confirmed_frame mismatch', 'session.gd',
        '\tresult.confirmed_frame = _confirmed()',
        '\tresult.confirmed_frame = _confirmed()\n\tif _current == 131 and result.confirmed_frame == 128:\n\t\tresult.confirmed_frame = 129',
    ),
    'mismatch_event': Control(
        1099, 0, 180, 1098, 'checksum_report', 'terminal extension outside final desync policy', 'peer_session.gd',
        '\t\tresult.append(_owned_event(_fatal_event))',
        '\t\tif _fatal_event.kind != "desync_detected":\n\t\t\tresult.append(_owned_event(_fatal_event))',
    ),
}


def packet_evidence(control, source, origins):
    receipt = source['scenario']['operations'][control.receipt]
    packet_id = receipt['packet']
    packet = source['packets'][packet_id]
    message = packet['semantic']
    in_flight = (message['start_frame'] <= control.frame < message['start_frame'] + len(message['frames'])
                 if message['kind'] == 'input' else message.get('frame') == control.frame)
    if receipt['kind'] != 'deliver' or packet['to'] != control.peer or message['kind'] != control.packet_kind or not in_flight:
        raise ValueError(f'wrapped control {control.operation}: unrelated packet receipt')
    producer, ordinal, sender, recipient, kind = origins[packet_id]
    return dict(packet=packet_id, producer=producer, ordinal=ordinal, sender=sender, recipient=recipient, kind=kind,
                receipt=control.receipt, receipt_clock_us=receipt['now_us'])


def require_localized(name, control, observed, clean, packet):
    index = control.operation
    before = clean['records'][:index]
    packet_count = sum(len(record['outgoing']) for record in before)
    if observed['records'][:index] != before or observed['packets'][:packet_count] != clean['packets'][:packet_count]:
        raise ValueError(f'wrapped control {name}: changed the clean prefix before operation {index}')
    original, changed = clean['records'][index], observed['records'][index]
    if changed['peer'] != control.peer or original['peer'] != control.peer:
        raise ValueError(f'wrapped control {name}: wrong gameplay endpoint')
    if name == 'repair_load':
        localized = (control.receipt < index and original['requests'] and original['requests'][0]['kind'] == 'load'
                     and original['requests'][0]['frame'] == control.frame
                     and changed['error'] == 'CALLBACK_FAILED' and changed['requests'] == []
                     and changed['frame_after'] == changed['frame_before'])
    elif name == 'early_confirmation':
        localized = (index < control.receipt and original['confirmed_frame'] == control.frame - 1
                     and clean['records'][control.receipt]['confirmed_frame'] == control.frame
                     and changed == dict(original, confirmed_frame=control.frame))
    else:
        mismatch = next((event for event in original['events'] if event['kind'] == 'desync_detected'), None)
        localized = (control.receipt == index - 1 and mismatch is not None and mismatch['frame'] == control.frame
                     and mismatch['peer'] == packet['sender']
                     and changed['error'] == 'DESYNC' and changed['events'] == [e for e in original['events'] if e != mismatch]
                     and changed['extension_events'] == original['extension_events'])
    if not localized:
        raise ValueError(f'wrapped control {name}: comparison failed without the intended gameplay observation')


def qualify_wrapped(binary, engine, scenario, directory, source, clean, *, source_revision):
    output = directory / 'control-wrapped-gameplay'
    output.mkdir(exist_ok=True)
    evidence = output / 'evidence.json'
    evidence.unlink(missing_ok=True)
    origins = packet_origins(source, range(len(scenario['operations'])))
    results = {}
    with disposable_project() as project:
        observer = project / 'tests/oracle/p2p_trace.gd'
        for name, control in CONTROLS.items():
            case = output / name
            case.mkdir(exist_ok=True)
            packet = packet_evidence(control, source, origins)
            prefix = dict(scenario, operations=scenario['operations'][:control.operation + 1])
            submitted = case / 'scenario.json'
            submitted.write_text(json.dumps(prefix, indent=2) + '\n', encoding='utf-8')
            expected = artifact.replay_source(binary, submitted, prefix, case, name, source_revision=source_revision)
            unmodified = artifact.replay_godot('clean', engine, submitted, prefix, expected, None,
                                               case, source_revision, observer, project=project)
            baseline = json.loads((case / unmodified['actual_artifact']).read_text(encoding='utf-8'))
            packet_count = sum(len(record['outgoing']) for record in clean['records'][:control.operation + 1])
            if baseline['records'] != clean['records'][:control.operation + 1] or baseline['packets'] != clean['packets'][:packet_count]:
                raise ValueError(f'wrapped control {name}: disposable project does not preserve the clean trace')
            path = 'addons/fortress_rollback/core/' + control.script
            target = project / path
            original = target.read_text(encoding='utf-8')
            if original.count(control.original) != 1:
                raise ValueError(f'wrapped control {name}: changed addon boundary')
            replacement = original.replace(control.original, control.replacement)
            patch = case / 'change.diff'
            patch.write_text(''.join(unified_diff(original.splitlines(keepends=True), replacement.splitlines(keepends=True),
                                                 fromfile='a/' + path, tofile='b/' + path)), encoding='utf-8')
            target.write_text(replacement, encoding='utf-8')
            try:
                affected = artifact.replay_godot(name, engine, submitted, prefix, expected, control.diagnostic,
                                                case, source_revision, observer, project=project)
            finally:
                target.write_text(original, encoding='utf-8')
            observed = json.loads((case / affected['actual_artifact']).read_text(encoding='utf-8'))
            require_localized(name, control, observed, clean, packet)
            results[name] = dict(operation=control.operation, peer=control.peer, game_frame=control.frame, packet=packet,
                                 diagnostic=control.diagnostic, repeats=2,
                                 scenario_sha256=artifact.digest(submitted), source_sha256=artifact.digest(case / f'{name}-source.json'),
                                 patch_sha256=artifact.digest(patch), unmodified=unmodified, affected=affected)
            print(f'wrapped gameplay {name}: operation {control.operation}, peer {control.peer}, frame {control.frame}, '
                  f'flight {packet["packet"]} from operation {packet["producer"]}: {control.diagnostic}', flush=True)
    evidence.write_text(json.dumps(results, indent=2) + '\n', encoding='utf-8')
    return ['gameplay_' + name for name in results]
