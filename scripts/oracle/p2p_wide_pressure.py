"""Qualify a single post-wrap shaped direction on eight wide-input endpoints."""

from collections import Counter
from contextlib import contextmanager
from functools import partial
import json
from time import monotonic_ns

from contract import advance_game_state, initial_game_state
from launch import qualify_cases
from p2p_artifact import replay_source
from p2p_contract import compare, fold_input, scenario_delays
from p2p_fleet import FIXTURE, delivery_control, qualify_plan, write_json
from p2p_receipts import InputReceipts
from source_wire import decode_trace


NAME = 'fleet_eight_peer_wide_pressure'
FIXTURE = FIXTURE.with_name('eight-peer-wide-pressure.json')
RING = 128
WIDTH = 64


@contextmanager
def record_phase(timings, name):
    start = monotonic_ns()
    try:
        yield
    finally:
        phase = timings.setdefault(name, {'wall_us': 0, 'calls': 0})
        phase['wall_us'] += (monotonic_ns() - start) // 1000
        phase['calls'] += 1


def sample(frame, peer):
    state = frame * 31 + peer * 7 + 1
    sample_bytes = bytearray()
    for _lane in range(WIDTH // 4):
        state = (state * 1_664_525 + 1_013_904_223) & 0xffff_ffff
        sample_bytes.extend(state.to_bytes(4, 'little'))
    return sample_bytes.hex()


def confirmed_history(trace, profile):
    """Check each confirmed input and state before the runtime can evict its history."""
    scenario = trace['scenario']
    players = scenario['players']
    if (players, scenario.get('input_width'), scenario.get('max_prediction')) != (8, WIDTH, 8) or 'layout' in scenario:
        raise ValueError('wide pressure requires eight independent 64-byte endpoints')
    delays = scenario_delays(scenario)
    if delays != profile['delays'] or len(set(delays)) < 2 or scenario.get('queue_capacity', RING) != RING:
        raise ValueError('wide pressure delay or history geometry')
    submitted = [{frame: '00' * WIDTH for frame in range(delay)} for delay in delays]
    receipts = InputReceipts(players, delays)
    applied = [{} for _ in delays]
    checked = [-1] * players
    canonical = []
    state = initial_game_state(players, 2)
    step_count = 0
    for op, record in zip(scenario['operations'], trace['records'], strict=True):
        peer = record['peer']
        index = record['index']
        kind = op['kind']
        if kind == 'step':
            step, slot = divmod(step_count, players)
            if peer != slot or op['now_us'] != step * profile['step_us']:
                raise ValueError(f'wide pressure visit order at operation {index}')
            source_frame = record['frame_before']
            frame = source_frame + delays[peer]
            previous = receipts.frames[peer][peer]
            next_frame = delays[peer] if previous == -1 else previous + 1
            # A stalled step can retry its retained stamp.
            if frame != next_frame and (previous == -1 or frame != previous):
                raise ValueError(f'wide pressure local submission is not contiguous at operation {index}')
            kept = submitted[peer].setdefault(frame, sample(source_frame, peer))
            if op['bytes'] != kept:
                raise ValueError(f'wide pressure original sample at operation {index}')
            receipts.submit(peer, peer, frame)
            step_count += 1
        elif kind == 'deliver':
            if record['error'] is not None:
                raise ValueError(f'wide pressure delivery refused at operation {index}')
            packet = trace['packets'][op['packet']]
            if packet['to'] != peer:
                raise ValueError(f'wide pressure packet addressed to another peer at operation {index}')
            body = packet['semantic']
            if body['kind'] == 'input':
                sender = packet['from']
                start = body['start_frame']
                if not body['frames']:
                    raise ValueError(f'wide pressure INPUT has no rows at operation {index}')
                for frame, row in enumerate(body['frames'], start=start):
                    if submitted[sender].get(frame) != row:
                        raise ValueError(f'wide pressure delivered input differs from original submission at operation {index}')
                receipts.deliver(peer, (sender,), start, len(body['frames']))
                outgoing = (trace['packets'][packet_id] for packet_id in record['outgoing'])
                acknowledgements = [(reply['from'], reply['to'], reply['semantic']['ack_frame'])
                                    for reply in outgoing if reply['semantic']['kind'] == 'input_ack']
                if acknowledgements != [(peer, sender, receipts.frames[peer][sender])]:
                    raise ValueError(f'wide pressure INPUT acknowledgement differs from receipt at operation {index}')
        if record['confirmed_frame'] > receipts.frontier(peer):
            raise ValueError(f'wide pressure confirmation exceeds contiguous receipt at operation {index}')
        if kind != 'step':
            continue
        frontier = min(record['confirmed_frame'], record['frame_after'] - 1)
        for request in record['requests']:
            if request['kind'] == 'advance':
                frame = request['frame']
                row = [entry['bytes'] for entry in request['inputs']]
                observed = row, request['state_bytes']
                if frame <= checked[peer] and observed != applied[peer][frame]:
                    raise ValueError(f'wide pressure rewrote confirmed row {frame} at operation {record["index"]}')
                applied[peer][frame] = observed
        if frontier < checked[peer]:
            raise ValueError(f'wide pressure confirmation regressed at operation {record["index"]}')
        while len(canonical) <= frontier:
            frame = len(canonical)
            if any(frame not in samples for samples in submitted):
                raise ValueError(f'wide pressure confirmed unsubmitted row {frame}')
            row = [samples[frame] for samples in submitted]
            state = advance_game_state(state, list(map(fold_input, row)), 2)
            canonical.append({'frame': frame, 'inputs': row, 'state_after': state.hex()})
        for frame in range(checked[peer] + 1, frontier + 1):
            expected = canonical[frame]
            if applied[peer].get(frame) != (expected['inputs'], expected['state_after']):
                raise ValueError(f'wide pressure canonical row {frame} at operation {record["index"]}')
        checked[peer] = frontier
    if step_count != profile['steps'] * players or min(checked) < RING:
        raise ValueError('wide pressure incomplete visits or confirmed wrap')
    return canonical[:min(checked) + 1]


def confirmation_control(trace, profile, operation, frame):
    records = trace['records']
    observed = records[operation]
    kind = trace['scenario']['operations'][operation]['kind']
    if kind not in ('deliver', 'poll') or frame <= observed['confirmed_frame']:
        raise ValueError('wide pressure control requires higher confirmation outside step')
    modified = dict(observed, confirmed_frame=frame)
    mutant = dict(trace, records=[*records[:operation], modified, *records[operation + 1:]])
    expected = f'wide pressure confirmation exceeds contiguous receipt at operation {operation}'
    try:
        confirmed_history(mutant, profile)
    except ValueError as error:
        if str(error) != expected:
            raise
    else:
        raise ValueError(f'wide pressure confirmation control survived operation {operation}')
    return {'operation': operation, 'kind': kind, 'peer': observed['peer'], 'confirmed_frame': observed['confirmed_frame'],
            'claimed_frame': frame, 'diagnostic': expected}


def contains_row(packet, frame):
    body = packet['semantic']
    return body['kind'] == 'input' and 0 <= frame - body['start_frame'] < len(body['frames'])


def inspect_flights(plan, profile, shaped):
    trace = plan['trace']
    ops = trace['scenario']['operations']
    packets = trace['packets']
    network = plan['network']
    pressure = plan['wide_pressure']
    step_us = profile['step_us']
    start_us = profile['start_step'] * step_us
    link = profile['bandwidth']
    route = link['from'], link['to']
    if pressure['profile'] != profile or pressure['shaped'] != shaped or any(pressure['bandwidth_unexpected_drops']):
        raise ValueError('wide pressure profile or unexpected bandwidth drops')
    for name, step in (('start', profile['start_step']), ('heal', profile['heal_step'])):
        index = pressure[name]['operation']
        clock = step * step_us
        if pressure[name]['now_us'] != clock or ops[index]['now_us'] != clock or ops[index - 1]['now_us'] != clock - step_us:
            raise ValueError(f'wide pressure {name} boundary')
    producers = {packet: (record['index'], ordinal)
                 for record in trace['records'] for ordinal, packet in enumerate(record['outgoing'])}
    deliveries = [(op['packet'], index) for index, op in enumerate(ops) if op['kind'] == 'deliver']
    arrivals = dict(deliveries)
    visits = {(op['now_us'], op['peer']): index for index, op in enumerate(ops) if op['kind'] == 'step'}
    if (network['sent'] != len(producers) or not len(arrivals) <= network['delivered'] <= network['sent']
            or len(arrivals) != len(deliveries)
            or any(network[key] for key in ('dropped_blocked', 'dropped_by_policy', 'duplicated', 'reordered'))):
        raise ValueError('wide pressure clean fabric inventory')
    dispositions = {}
    previous_origin = (-1, -1)
    step_ns = step_us * 1_000
    queue_at_heal = pressure['queue_at_heal']
    horizon_ns = profile['heal_step'] * step_ns + queue_at_heal['drain_delay_ns']
    for flight in pressure['dispositions']:
        packet_id = flight['packet']
        producer, ordinal = producers[packet_id]
        packet = packets[packet_id]
        sent_at = ops[producer]['now_us']
        arrival = arrivals.get(packet_id)
        if (not shaped or (packet['from'], packet['to']) != route or sent_at < start_us
                or sent_at * 1_000 >= horizon_ns or (producer, ordinal) <= previous_origin
                or producer != flight['producer'] or flight['bytes'] != packet['wire_bytes']):
            raise ValueError(f'wide pressure packet {packet_id} disposition or origin')
        previous_origin = (producer, ordinal)
        dispositions[packet_id] = dict(flight, ordinal=ordinal, now_us=sent_at, arrival_operation=arrival, message=packet['semantic'])
    stats = pressure['link']
    for packet in packets:
        packet_id = packet['id']
        sender, target = packet['from'], packet['to']
        producer, _ordinal = producers[packet_id]
        sent_at = ops[producer]['now_us']
        arrival = arrivals.get(packet_id)
        flight = dispositions.get(packet_id)
        delay = 0
        if flight is not None:
            delay = flight['departure_delay_ns']
            if flight['disposition'] == 'tail_drop' and delay is None and arrival is None:
                continue
            if (flight['disposition'] != 'queued' or type(delay) is not int
                    or not 0 < delay <= stats['bandwidth_max_queue_delay_ns'] or arrival is None):
                raise ValueError(f'wide pressure packet {packet_id} invalid queue disposition')
        due_steps = max(sender > target, (delay + step_ns - 1) // step_ns)
        due_at = sent_at + due_steps * step_us
        if due_at >= profile['steps'] * step_us and arrival is None:
            continue
        visit = visits.get((due_at, target))
        if arrival is None or visit is None or ops[arrival]['now_us'] != due_at or not producer < arrival < visit:
            raise ValueError(f'wide pressure packet {packet_id} missed its scheduled visit')

    counts = Counter(flight['disposition'] for flight in dispositions.values())
    dropped = [flight for flight in dispositions.values() if flight['disposition'] == 'tail_drop']
    if (stats.get('bandwidth_queued_datagrams', 0) != counts['queued']
            or stats.get('bandwidth_tail_drops', 0) != counts['tail_drop']
            or stats.get('bandwidth_tail_dropped_bytes', 0) != sum(flight['bytes'] for flight in dropped)
            or any(pressure['queue_at_end'].values())):
        raise ValueError('wide pressure queue accounting')
    at_heal = queue_at_heal['queued_bytes']
    high_water = stats.get('bandwidth_max_queue_bytes', 0)
    if shaped:
        if not counts['queued'] or not dropped or not 0 < at_heal <= high_water <= link['policy']['queue_capacity_bytes']:
            raise ValueError('wide pressure never reached bounded byte pressure')
    elif dispositions or at_heal or high_water or stats.get('bandwidth_admitted_datagrams', 0):
        raise ValueError('wide pressure unlimited control encountered byte pressure')
    return list(dispositions.values())


def recovery(plan, profile, rows, flights):
    trace = plan['trace']
    ops = trace['scenario']['operations']
    records = trace['records']
    packets = trace['packets']
    start = plan['wide_pressure']['start']['operation']
    heal = plan['wide_pressure']['heal']['operation']
    link = profile['bandwidth']
    sender, recipient = link['from'], link['to']
    deadline = (profile['heal_step'] + profile['recovery_steps']) * profile['step_us']
    frontiers = [-1] * trace['scenario']['players']
    for record in records[:start]:
        frontiers[record['peer']] = min(record['confirmed_frame'], record['frame_after'] - 1)
    at_start = min(frontiers)
    if at_start <= RING:
        raise ValueError('wide pressure began before the confirmed ring wrapped')

    dropped = next((flight for flight in flights if flight['disposition'] == 'tail_drop' and flight['message']['kind'] == 'input'), None)
    if dropped is None or dropped['producer'] >= heal:
        raise ValueError('wide pressure lacks a dropped input flight before healing')
    body = dropped['message']
    frame = body['start_frame'] + len(body['frames']) - 1
    if not RING <= frame < len(rows):
        raise ValueError('wide pressure missing row outside verified post-wrap history')
    original = rows[frame]['inputs'][sender]
    if body['frames'][-1] != original:
        raise ValueError('wide pressure dropped sample differs from submitted bytes')
    before_heal = None
    last_applied = None
    before_delivery = None
    previous_frontier = -1
    first_recovery = None
    delivery = None
    repair = None
    for index, (op, record) in enumerate(zip(ops, records, strict=True)):
        if record['peer'] != recipient or op['now_us'] > deadline:
            continue
        if index < heal:
            before_heal = record['confirmed_frame']
        if op['kind'] == 'deliver':
            packet = packets[op['packet']]
            if (packet['from'], packet['to']) == (sender, recipient) and packet['semantic']['kind'] == 'input':
                if index >= heal and first_recovery is None and record['confirmed_frame'] > previous_frontier:
                    first_recovery = index
                if contains_row(packet, frame) and delivery is None:
                    if index < heal or packet['semantic']['frames'][frame - packet['semantic']['start_frame']] != original:
                        raise ValueError('wide pressure first missing-row delivery is early or corrupt')
                    delivery = index
        for request in record['requests']:
            if request['kind'] != 'advance' or request['frame'] != frame:
                continue
            observed = [entry['bytes'] for entry in request['inputs']]
            if delivery is not None and repair is None:
                if (last_applied is None or last_applied[sender] == original or observed != rows[frame]['inputs']
                        or request['state_bytes'] != rows[frame]['state_after']
                        or not any(item['kind'] == 'load' and item['frame'] <= frame for item in record['requests'])
                        or record['confirmed_frame'] < frame):
                    raise ValueError('wide pressure first repair differs from the submitted canonical row')
                repair = index
            last_applied = observed
        if delivery is None:
            before_delivery = record['confirmed_frame']
        previous_frontier = record['confirmed_frame']
    if first_recovery is None or delivery is None or repair is None or before_delivery is None or before_heal is None:
        raise ValueError('wide pressure missing bounded delivery or correction')
    if not before_heal <= before_delivery < records[delivery]['confirmed_frame'] <= records[repair]['confirmed_frame']:
        raise ValueError('wide pressure delivery failed to raise the confirmation frontier')
    for op, record in zip(ops[start:], records[start:], strict=True):
        if op['now_us'] > deadline:
            break
        frontiers[record['peer']] = min(record['confirmed_frame'], record['frame_after'] - 1)
    if min(frontiers) < frame:
        raise ValueError('wide pressure mesh did not confirm the missing row by the deadline')
    return {'minimum_confirmed_at_pressure_start': at_start, 'confirmation_before_heal': before_heal,
            'confirmation_before_delivery': before_delivery, 'confirmation_after_delivery': records[delivery]['confirmed_frame'],
            'confirmation_after_repair': records[repair]['confirmed_frame'], 'missing_frame': frame,
            'original_sample': original, 'delivery_operation': delivery, 'delivery_packet': ops[delivery]['packet'],
            'first_recovery_operation': first_recovery, 'first_recovery_packet': ops[first_recovery]['packet'],
            'repair_operation': repair, 'deadline_us': deadline, 'confirmed_by_deadline': min(frontiers),
            'recovery_elapsed_us': ops[repair]['now_us'] - plan['wide_pressure']['heal']['now_us']}


def qualify_case(binary, planner, engine, source_revision, output, profile, case):
    start = monotonic_ns()
    phases = {}
    phase = partial(record_phase, phases)
    name, shaped = case
    (output / f'{name}-first-divergence.json').unlink(missing_ok=True)
    path = output / f'{name}-planner-input.json'
    with phase('evidence_publication'):
        planner_input_sha256 = write_json(path, {'wide_pressure': profile, 'shaped': shaped})
    plan, observed, evidence = qualify_plan(binary, planner, engine, path.read_text(encoding='utf-8'),
                                            partial(confirmed_history, profile=profile), source_revision, output, name, phase=phase)
    with phase('comparison_validation'):
        flights = inspect_flights(plan, profile, shaped)
        rows = json.loads((output / f'{name}-confirmed.json').read_text(encoding='utf-8'))
    evidence.update(plan['wide_pressure'], planner_input_sha256=planner_input_sha256, dispositions=flights)
    if shaped:
        with phase('comparison_validation'):
            evidence['recovery'] = recovered = recovery(plan, profile, rows, flights)
        control = delivery_control(name, engine, plan['trace'], observed, recovered['first_recovery_operation'], output, phase=phase)
        control_path = output / f'{name}-control-scenario.json'
        with phase('comparison_validation'):
            control_input = decode_trace(control_path.read_text(encoding='utf-8'))
        source_control = replay_source(binary, control_path, control_input, output, f'{name}-control', source_revision=source_revision, phase=phase)
        with phase('comparison_validation'):
            actual_control = decode_trace((output / f'{name}-control-godot.json').read_text(encoding='utf-8'))
            compare(actual_control, source_control, control_input, source_revision=source_revision)
            evidence['control'] = dict(control, diagnostic=f"operation {control['operation']}: confirmed_frame mismatch")
            operations = observed['scenario']['operations']
            startup = next(index for index, operation in enumerate(operations) if operation['kind'] == 'deliver')
            startup_peer = observed['records'][startup]['peer']
            if any(op['kind'] == 'step' and op['peer'] == startup_peer for op in operations[:startup]):
                raise ValueError('wide pressure startup delivery followed the first recipient step')
            post_wrap = recovered['first_recovery_operation']
            evidence['confirmation_controls'] = {
                'startup_delivery': confirmation_control(observed, profile, startup, 0),
                'post_wrap_delivery': confirmation_control(observed, profile, post_wrap, recovered['missing_frame']),
            }
    else:
        with phase('comparison_validation'):
            heal = plan['wide_pressure']['heal']['operation']
            recipient = profile['bandwidth']['to']
            evidence['confirmation_before_heal'] = next(
                record['confirmed_frame'] for record in reversed(plan['trace']['records'][:heal]) if record['peer'] == recipient
            )
    wall_us = (monotonic_ns() - start) // 1000
    return evidence, rows, {'wall_us': wall_us, 'other_us': wall_us - sum(item['wall_us'] for item in phases.values()), 'phases': phases}


def qualify(binary, planner, engine, source_revision, output, jobs):
    start = monotonic_ns()
    profile = decode_trace(FIXTURE.read_text(encoding='utf-8'))
    unlimited_name = f'{NAME}_unlimited'
    cases = {NAME: True, unlimited_name: False}
    run = partial(qualify_case, binary, planner, engine, source_revision, output, profile)
    (shaped, shaped_rows, shaped_timing), (unlimited, unlimited_rows, unlimited_timing) = qualify_cases(run, cases, jobs)
    phases = {}
    with record_phase(phases, 'comparison_validation'):
        if (unlimited_rows[:len(shaped_rows)] != shaped_rows
                or unlimited['confirmation_before_heal'] <= shaped['recovery']['confirmation_before_heal']):
            raise ValueError('wide pressure unlimited control must lead at heal and confirm the same prefix')
    return {NAME: shaped, unlimited_name: unlimited}, {
        'wall_us': (monotonic_ns() - start) // 1000, 'phases': phases,
        'cases': {NAME: shaped_timing, unlimited_name: unlimited_timing},
    }


def report(cases):
    shaped = cases[NAME]
    unlimited = cases[f'{NAME}_unlimited']
    print(f'{NAME}: {shaped["confirmed_rows"]} confirmed rows and ordered requests match twice; '
          f'{shaped["link"]["bandwidth_queued_datagrams"]} queued, {shaped["link"]["bandwidth_tail_drops"]} tail dropped, '
          f'{shaped["queue_at_heal"]["queued_bytes"]} bytes at heal and 0 at finish; '
          f'repaired row {shaped["recovery"]["missing_frame"]} in {shaped["recovery"]["recovery_elapsed_us"]} us', flush=True)
    print(f'{NAME}_unlimited: {unlimited["confirmed_rows"]} confirmed rows match twice; '
          f'no byte pressure; omission at {shaped["control"]["diagnostic"]}', flush=True)
