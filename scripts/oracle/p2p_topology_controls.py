"""Check roster reduction with real observations and changed-origin controls."""
import json

import p2p_artifact as artifact
from p2p_shrink import packet_origins
from p2p_topology import project


def schedule(layout, peers, packet, *, delays=None):
    count = sum(layout) if layout is not None else 3
    operations = [dict(kind='step', peer=peer, now_us=time, bytes='01000000') for time, peer in enumerate(peers, 1)]
    operations.append(dict(kind='deliver', packet=packet, now_us=73))
    scenario = dict(format=1, players=count, input_delay=0, max_prediction=4, operations=operations)
    if layout is not None:
        scenario['layout'] = layout
    if delays is not None:
        scenario['delays'] = delays
    return scenario


def qualify(binary, engine, output, *, source_revision):
    root = output / 'control-topology-reduction'
    root.mkdir(exist_ok=True)
    observer = root / 'observer.gd'
    source = artifact.OBSERVER.read_text(encoding='utf-8')
    anchor = '"confirmed_frame": peer.status().confirmed_frame,'
    if source.count(anchor) != 1:
        raise ValueError('topology reduction control boundary')
    mutation = '"confirmed_frame": peer.status().confirmed_frame + (1 if op.kind == "deliver" and op.now_us == 73 else 0),'
    observer.write_text(source.replace(anchor, mutation), encoding='utf-8')

    results = {}
    for name, scenario, slots, endpoints in (
        ('endpoint', schedule(None, (1,), 1, delays=[2, 0, 1]), {1: 0, 2: 1}, {1: 0, 2: 1}),
        ('local-slot', schedule([2, 1], (0, 1), 0), {1: 0, 2: 1}, {0: 0, 1: 1}),
    ):
        directory = root / name
        directory.mkdir(exist_ok=True)
        first = len(scenario['operations']) - 1
        result = artifact.replay(binary, engine, scenario, directory, f'operation {first}: confirmed_frame mismatch', False,
                                 source_revision=source_revision, observer=observer, topology=True)
        reduced = result['minimized']
        roster = reduced['topology']
        if (roster['slots'] != slots or roster['endpoints'] != endpoints or roster['retained_operations'] != [first - 1, first]
                or reduced['minimized_failure'] != 'operation 1: confirmed_frame mismatch'):
            raise ValueError(f'{name}: topology reduction did not retain the intended two-operation witness')
        results[name] = result

    directory = root / 'changed-origin'
    directory.mkdir(exist_ok=True)
    original = schedule([1, 2, 1], (1, 0, 3), 0)
    submitted = directory / 'original-scenario.json'
    submitted.write_text(json.dumps(original) + '\n', encoding='utf-8')
    trace = artifact.replay_source(binary, submitted, original, directory, 'original', source_revision=source_revision)
    diagnostic = 'operation 3: confirmed_frame mismatch'
    artifact.replay_godot('original', engine, submitted, original, trace, diagnostic, directory, source_revision, observer)
    projected = project(original, packet_origins(trace, range(len(original['operations']))), {2})
    submitted = directory / 'resolved-scenario.json'
    submitted.write_text(json.dumps(projected.scenario) + '\n', encoding='utf-8')
    changed = artifact.replay_source(binary, submitted, projected.scenario, directory, 'resolved', source_revision=source_revision)
    try:
        projected.check(changed)
    except ValueError as error:
        if str(error) != 'operation 3: projected delivery packet origin changed':
            raise
        results['changed-origin'] = dict(rejection=str(error), unchecked_diagnostic=diagnostic)
    else:
        raise ValueError('topology mutation survived the delivery origin check')
    # This deliberate bypass proves that the equal diagnostic alone would accept the wrong delivery.
    artifact.replay_godot('unchecked', engine, submitted, projected.scenario, changed, diagnostic, directory, source_revision, observer)
    results['observer_sha256'] = artifact.digest(observer)
    print('topology reduction: endpoint and local slot removed; changed delivery origin rejected', flush=True)
    return results
