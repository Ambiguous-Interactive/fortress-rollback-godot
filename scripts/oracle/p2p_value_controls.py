"""Exercise staged value reduction against live Rust and Godot peers."""
import json

import p2p_artifact as artifact
from p2p_shrink import candidate, kept_positions, packet_origins, require_delivery_origins


def qualify(binary, engine, output, *, source_revision):
    directory = output / 'control-value-reduction'
    directory.mkdir(exist_ok=True)
    samples = [1, 2, 129, 129]
    operations = [dict(kind='step', peer=0, now_us=index + 1, bytes='00' * 31 + f'{value:02x}')
                  for index, value in enumerate(samples)]
    operations.append(dict(kind='deliver', packet=2, now_us=5))
    scenario = dict(format=1, players=2, input_delay=2, input_width=32, max_prediction=2, operations=operations)
    submitted = directory / 'original-scenario.json'
    submitted.write_text(json.dumps(scenario) + '\n', encoding='utf-8')
    source = artifact.replay_source(binary, submitted, scenario, directory, 'original', source_revision=source_revision)
    artifact.replay_godot('original', engine, submitted, scenario, source, None, directory, source_revision)
    staged, retry = source['records'][2:4]
    flight = source['packets'][2]['semantic']
    if (any(record['frame_before'] != 2 or record['frame_after'] != 2 for record in (staged, retry))
            or staged['outgoing'] != [2] or retry['outgoing']
            or flight['start_frame'] + len(flight['frames']) - 1 != 4
            or flight['frames'][-1] != operations[2]['bytes']):
        raise ValueError('value reduction control missed delayed stalled sample and retry')

    observer = directory / 'observer.gd'
    contents = artifact.OBSERVER.read_text(encoding='utf-8')
    anchor = '"confirmed_frame": peer.status().confirmed_frame,'
    if contents.count(anchor) != 1:
        raise ValueError('value reduction control boundary')
    mutation = ('"confirmed_frame": peer.status().confirmed_frame'
                ' + (1 if op.kind == "deliver" and (records.size() == 4 or op.now_us == 17) else 0),')
    observer.write_text(contents.replace(anchor, mutation), encoding='utf-8')
    failure = 'operation 4: confirmed_frame mismatch'
    result = artifact.replay(binary, engine, scenario, directory, failure, True, source_revision=source_revision, observer=observer)
    reduced = json.loads((directory / 'artifact-minimized-scenario.json').read_text(encoding='utf-8'))
    if (len(reduced['operations']) != 5 or result['minimized']['statistics']['reduced_inputs'] != 3
            or any(step['bytes'] != '00' * 32 for step in reduced['operations'][:4])):
        raise ValueError('value reduction did not simplify all staged groups')

    result['retargeted_delivery'] = changed_origin(binary, engine, directory, source_revision, observer)
    print('value reduction: three 32-byte samples reduced, including both stalled submissions; retargeted delivery rejected', flush=True)
    return result


def changed_origin(binary, engine, directory, source_revision, observer):
    """Removing an incomplete local step can change who completes later rows."""
    operations = [dict(kind='step', peer=slot, now_us=index + 1, bytes='00' * 32)
                  for index, slot in enumerate((0, 1, 0, 1, 0))]
    operations.append(dict(kind='deliver', packet=1, now_us=17))
    original = dict(format=1, players=3, layout=[2, 1], input_delay=2, input_width=32, max_prediction=2, operations=operations)
    path = directory / 'origin-scenario.json'
    path.write_text(json.dumps(original) + '\n', encoding='utf-8')
    source = artifact.replay_source(binary, path, original, directory, 'origin', source_revision=source_revision)
    artifact.replay_godot('origin', engine, path, original, source, 'operation 5: confirmed_frame mismatch', directory, source_revision, observer)

    counts = [len(record['outgoing']) for record in source['records']]
    retained = kept_positions(operations, {0})
    drifted = candidate(original, counts, {0})
    if drifted is None or len(drifted['operations']) != len(retained):
        raise ValueError('retargeting control did not retain its candidate delivery')
    submitted = directory / 'retargeted-scenario.json'
    submitted.write_text(json.dumps(drifted) + '\n', encoding='utf-8')
    source_drift = artifact.replay_source(binary, submitted, drifted, directory, 'retargeted', source_revision=source_revision)
    try:
        require_delivery_origins(operations, drifted['operations'], retained, packet_origins(source, range(len(operations))), source_drift)
    except ValueError as error:
        if str(error) != 'operation 4: reduced delivery packet origin changed':
            raise
        rejection = str(error)
    else:
        raise ValueError('value reduction accepted another emitted packet')
    failure = 'operation 4: confirmed_frame mismatch'
    artifact.replay_godot('unchecked', engine, submitted, drifted, source_drift, failure, directory, source_revision, observer)
    return {'rejection': rejection, 'unchecked_diagnostic': failure}
