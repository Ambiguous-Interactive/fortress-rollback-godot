"""Wide endpoint rows through rotating one-way faults and queue reuse."""
from collections import Counter
from copy import deepcopy
from hashlib import blake2b, blake2s

from contract import advance_game_state, initial_game_state
from p2p_contract import fold_input, scenario_delays, slots_of

WIDE_CASE = 'mesh_8_mixed_fault_wrap_width_64'
PROFILES = {
    'mesh_2_mixed_fault_wrap': ((1, 1), (2, 0), 32),
    'mesh_3_mixed_fault_wrap': ((2, 1), (2, 0), 32),
    'mesh_4_mixed_fault_wrap': ((2, 1, 1), (2, 0, 1), 32),
    'mesh_5_mixed_fault_wrap': ((2, 2, 1), (2, 0, 1), 32),
    'mesh_6_mixed_fault_wrap': ((2, 2, 1, 1), (0, 2, 1, 0), 32),
    'mesh_7_mixed_fault_wrap': ((3, 2, 1, 1), (2, 1, 0, 2), 32),
    'mesh_8_mixed_fault_wrap': ((3, 2, 2, 1), (2, 0, 1, 0), 32),
    WIDE_CASE: ((3, 2, 2, 1), (2, 0, 1, 0), 64),
}
WINDOW = 8
RING = 128
ROUNDS = 152
FIRST_FAULT = 8
PERIOD = 7
RELEASE = 2
PROGRESS_BOUND = 6


def profile(name):
    layout, delays, width = PROFILES[name]
    return {'format': 1, 'players': sum(layout), 'layout': list(layout), 'delays': list(delays),
            'input_delay': 0, 'input_width': width, 'max_prediction': WINDOW}


def row(frame, slot, width, seed=None):
    digest = blake2s if width == 32 else blake2b
    key = f'{frame}:{slot}' if seed is None else f'{seed}:{frame}:{slot}'
    return digest(key.encode('ascii'), digest_size=width).hexdigest()


def fault_plan(machine_count, seed=None):
    links = [(sender, target) for sender in range(machine_count) for target in range(machine_count) if sender != target]
    if seed is not None:
        links.sort(key=lambda link: (blake2s(f'{seed}:{link[0]}:{link[1]}'.encode('ascii')).digest(), link))
    return {round_: links[index % len(links)]
            for index, round_ in enumerate(range(FIRST_FAULT, ROUNDS - PROGRESS_BOUND - RELEASE, PERIOD))}


def is_input_to(packet, link):
    return (packet['from'], packet['to']) == link and packet['semantic']['kind'] == 'input'


def build(name, binary, observe, *, seed=None):
    """Derive packet IDs from the pinned engine. The checked volume is replayed from hints in CI."""
    scenario = {**profile(name), 'operations': []}
    operations = scenario['operations']
    machines = slots_of(scenario)
    plan = fault_plan(len(machines), seed)
    cursor = 0
    held = []

    def append(kind, **fields):
        operations.append(dict(kind=kind, now_us=len(operations) + 1, **fields))

    for round_ in range(ROUNDS):
        for slots in machines:
            for slot in slots:
                append('step', peer=slot, bytes=row(round_, slot, scenario['input_width'], seed))
        trace = observe(binary, scenario)
        link = plan.get(round_)
        holding = plan.get(round_ - 1) or plan.get(round_ - RELEASE)
        pending = trace['packets'][cursor:]
        cursor = len(trace['packets'])
        for packet in pending:
            if is_input_to(packet, link):
                continue
            if is_input_to(packet, holding):
                held.append(packet['id'])
            else:
                append('deliver', packet=packet['id'])
        if round_ - RELEASE in plan:
            if len(held) != 2:
                raise ValueError(f'mixed fault round {round_}: expected two retained flights')
            for packet in reversed(held):
                append('deliver', packet=packet)
            append('deliver', packet=held[-1])
            held.clear()
    # A final drain services the ACKs emitted by the final round's deliveries.
    trace = observe(binary, scenario)
    for packet in trace['packets'][cursor:]:
        append('deliver', packet=packet['id'])
    for slots in machines:
        append('poll', peer=slots[0])
    return scenario


def evidence(name, trace, scenario, *, seed=None):
    """Bind loss and healing to real flights, original rows and confirmed callback bytes."""
    if {key: value for key, value in scenario.items() if key != 'operations'} != profile(name):
        raise ValueError('mixed fault profile')
    operations = scenario['operations']
    records = trace['records']
    packets = trace['packets']
    players = scenario['players']
    machines = slots_of(scenario)
    delays = scenario_delays(scenario)
    plan = fault_plan(len(machines), seed)
    width = scenario['input_width']
    original = [['00' * width if frame < delay else row(frame - delay, slot, width, seed) for slot, delay in enumerate(delays)]
                for frame in range(ROUNDS + max(delays))]
    canonical = [initial_game_state(players, 2)]
    for inputs in original:
        canonical.append(advance_game_state(canonical[-1], list(map(fold_input, inputs)), 2))

    received = [[-1] * players for _ in machines]
    pending = [[set() for _ in range(players)] for _ in machines]
    applied = [{} for _ in machines]
    saved = [{} for _ in machines]
    verified = [0] * len(machines)
    confirmed = [-1] * len(machines)
    loads = [{} for _ in machines]
    arrivals = {}
    steps = 0
    sent = [[] for _ in range(ROUNDS + 1)]
    delivered = [[] for _ in sent]
    faults = []
    requests = Counter()
    max_row = 0
    max_compressed = 0

    for op, record in zip(operations, records, strict=True):
        index = record['index']
        endpoint = record['peer']
        round_ = steps // players
        if op['kind'] == 'step':
            slot = steps % players
            if (round_ >= ROUNDS or op['peer'] != slot or record['frame_before'] != round_
                    or op['bytes'] != original[round_ + delays[slot]][slot]):
                raise ValueError(f'operation {index}: mixed fault original sample schedule')
            # Only submitted local samples (and their initial delay padding) count as received.
            received[endpoint][slot] = round_ + delays[slot]
            steps += 1
        if op['kind'] == 'deliver':
            packet = packets[op['packet']]
            if packet['to'] != endpoint:
                raise ValueError(f'operation {index}: mixed fault recipient')
            body = packet['semantic']
            if body['kind'] == 'input':
                if steps == 0 or steps % players:
                    raise ValueError(f'operation {index}: mixed fault input outside round delivery')
                delivered[round_].append(packet['id'])
                slots = machines[packet['from']]
                arrivals.setdefault(packet['id'], (index, received[endpoint][slots[0]]))
                # The agreed delay pads the startup prefix with zeroes. Bind that
                # implicit prefix to delivery of the first stamped remote sample.
                for slot in slots:
                    if body['start_frame'] == delays[slot] and received[endpoint][slot] == -1:
                        received[endpoint][slot] = delays[slot] - 1
                for frame, inputs in enumerate(body['frames'], body['start_frame']):
                    if not 0 <= frame < len(original) or inputs != ''.join(original[frame][slot] for slot in slots):
                        raise ValueError(f'operation {index}: mixed fault flight differs from original input')
                    max_row = max(max_row, len(inputs) // 2)
                    for slot in slots:
                        if frame > received[endpoint][slot]:
                            pending[endpoint][slot].add(frame)
                        while received[endpoint][slot] + 1 in pending[endpoint][slot]:
                            received[endpoint][slot] += 1
                            pending[endpoint][slot].remove(received[endpoint][slot])
                if 'raw' in packet:
                    max_compressed = max(max_compressed, len(packet['raw']['body']['Input']['bytes']))
        # Steps emit round r flights; deliveries just after the final step of r
        # land in bin r + 1. Their ACKs do not enter the input flight inventory.
        emitted_input = [packet_id for packet_id in record['outgoing'] if packets[packet_id]['semantic']['kind'] == 'input']
        if emitted_input and op['kind'] != 'step':
            raise ValueError(f'operation {index}: mixed fault input emitted outside step')
        sent[round_].extend(emitted_input)
        frontier = record['confirmed_frame']
        if frontier > min(received[endpoint]):
            raise ValueError(f'operation {index}: mixed fault confirmation exceeds contiguous receipt')
        if frontier < confirmed[endpoint] or record['frame_after'] - frontier - 1 > WINDOW:
            raise ValueError(f'operation {index}: mixed fault confirmation or prediction bound')
        confirmed[endpoint] = frontier

        callback_requests = record['requests']
        for request_index, request in enumerate(callback_requests):
            requests[request['kind']] += 1
            frame = request['frame']
            state = bytes.fromhex(request['state_bytes'])
            if request['kind'] == 'save':
                saved[endpoint][frame] = state
            elif request['kind'] == 'load':
                if saved[endpoint].get(frame) != state:
                    raise ValueError(f'operation {index}: mixed fault LOAD differs from saved state')
                replay_index = request_index + 1
                replay = callback_requests[replay_index] if replay_index < len(callback_requests) else None
                if op['kind'] != 'step' or replay is None or (replay['kind'], replay['frame']) != ('advance', frame):
                    raise ValueError(f'operation {index}: mixed fault LOAD lacks immediate replay of frame {frame}')
                loads[endpoint].setdefault(frame, []).append((index, replay['state_bytes']))
            else:
                input_samples = [sample['bytes'] for sample in request['inputs']]
                observed = input_samples, state
                if frame < verified[endpoint] and observed != applied[endpoint][frame]:
                    raise ValueError(f'operation {index}: mixed fault rewrote confirmed frame {frame}')
                applied[endpoint][frame] = observed
        if op['kind'] == 'step' and record['frame_after'] == round_ + 1:
            # A late delivery can unlock confirmation before its next advance
            # repairs speculative state. Check original inputs as well as game
            # state, since two different wide inputs can give the same fold.
            for frame in range(verified[endpoint], frontier + 1):
                input_samples, state = applied[endpoint].get(frame, (None, None))
                if input_samples != original[frame]:
                    raise ValueError(f'operation {index}: mixed fault confirmed input row {frame}')
                if state != canonical[frame + 1]:
                    raise ValueError(f'operation {index}: mixed fault canonical confirmed boundary {frame + 1}')
            verified[endpoint] = frontier + 1
        if op['kind'] == 'step' and slot == players - 1:
            fault = round_ - RELEASE - PROGRESS_BOUND
            if fault in plan:
                sender, target = plan[fault]
                missing = fault + scenario['delays'][sender]
                if min(verified) <= missing:
                    raise ValueError(f'mixed fault round {fault}: bounded confirmation after release')
                faults.append({'round': fault, 'from': sender, 'to': target, 'corrected_frame': missing,
                               'minimum_verified_frame': min(verified) - 1, 'deadline_operation': index})

    held = []
    dropped_flights = {}
    release_flights = {}
    for round_ in range(ROUNDS):
        drop = plan.get(round_)
        hold = plan.get(round_ - 1) or plan.get(round_ - RELEASE)
        expected = []
        for packet in sent[round_]:
            if is_input_to(packets[packet], hold):
                held.append(packet)
            elif is_input_to(packets[packet], drop):
                dropped_flights[round_] = packet
            else:
                expected.append(packet)
        if (drop is not None and sum(is_input_to(packets[packet], drop) for packet in sent[round_]) != 1
                or hold is not None and sum(is_input_to(packets[packet], hold) for packet in sent[round_]) != 1):
            raise ValueError(f'mixed fault round {round_}: expected affected flight')
        if round_ - RELEASE in plan:
            older, newer = held
            release_flights[round_ - RELEASE] = newer
            expected.extend([newer, older, newer])
            held.clear()
        if delivered[round_ + 1] != expected:
            raise ValueError(f'mixed fault round {round_}: loss, reversal or duplication evidence')

    for fault in faults:
        round_ = fault['round']
        missing = fault['corrected_frame']
        original_row = ''.join(original[missing][slot] for slot in machines[fault['from']])
        fault['lost_row'] = original_row
        for label, packet_id in (('dropped', dropped_flights[round_]), ('release', release_flights[round_])):
            body = packets[packet_id]['semantic']
            offset = missing - body['start_frame']
            if not 0 <= offset < len(body['frames']) or body['frames'][offset] != original_row:
                raise ValueError(f'mixed fault round {round_}: {label} flight differs from original lost row')
            fault[f'{label}_packet'] = packet_id
            fault[f'{label}_start_frame'] = body['start_frame']
        fault['release_round'] = round_ + RELEASE
        release_operation, received_before = arrivals[release_flights[round_]]
        if received_before != missing - 1:
            raise ValueError(f'mixed fault round {round_}: lost row was not next at release')
        fault['release_operation'] = release_operation
        fault['received_before_release'] = received_before
        repairs = ((index, state) for index, state in loads[fault['to']].get(missing, []) if release_operation < index <= fault['deadline_operation'])
        repair = next(repairs, None)
        if repair is None:
            raise ValueError(f'mixed fault round {round_}: missing correction of the lost row')
        index, state = repair
        if bytes.fromhex(state) != canonical[missing + 1]:
            raise ValueError(f'operation {index}: mixed fault repair differs from canonical frame {missing}')
        fault['repair_operation'] = index

    if (steps != ROUNDS * players or len(faults) != len(plan) or max_row != width * max(scenario['layout'])
            or min(verified) <= RING or not any(fault['corrected_frame'] >= RING for fault in faults)):
        raise ValueError('mixed fault missing wide confirmed wrap')
    if len(set(plan.values())) != len(machines) * (len(machines) - 1):
        raise ValueError('mixed fault missing directed link')
    result = {'verified_rows': verified, 'requests': dict(sorted(requests.items())), 'maximum_packet_row_bytes': max_row,
              'progress_bound_rounds': PROGRESS_BOUND, 'faults': faults}
    if width == 64:
        result.update(input_width=width, maximum_encoded_packet_bytes=max(packet['wire_bytes'] for packet in packets))
    if max_compressed:
        result['maximum_compressed_input_bytes'] = max_compressed
    return result


def controls(name, trace, scenario, *, seed=None):
    """Mutate the same exercised post-wrap delivery, confirmation and repair."""
    marks = evidence(name, trace, scenario, seed=seed)
    wrapped = next(fault for fault in marks['faults'] if fault['corrected_frame'] >= RING)
    target = wrapped['to']
    frame = wrapped['corrected_frame']
    records = trace['records']
    repair = records[wrapped['repair_operation']]
    index = wrapped['release_operation']
    declared = []

    def rejects(label, expected, mutate):
        mutated = deepcopy(trace)
        mutate(mutated)
        try:
            evidence(name, mutated, scenario, seed=seed)
        except ValueError as failure:
            if str(failure) != expected:
                raise ValueError(f'{label}: {failure}') from failure
            declared.append({'control': label, 'diagnostic': expected})
        else:
            raise ValueError(f'{label}: mixed fault control survived')

    def corrupt_input(mutated, packet_id):
        body = mutated['packets'][packet_id]['semantic']
        row_index = frame - body['start_frame']
        original = body['frames'][row_index]
        body['frames'][row_index] = original[:-2] + f'{int(original[-2:], 16) ^ 1:02x}'

    rejects('post_wrap_corrupt_flight', f'operation {index}: mixed fault flight differs from original input',
            lambda mutated: corrupt_input(mutated, wrapped['release_packet']))
    rejects('post_wrap_corrupt_dropped_flight', f"mixed fault round {wrapped['round']}: dropped flight differs from original lost row",
            lambda mutated: corrupt_input(mutated, wrapped['dropped_packet']))
    prior = next(record for record in reversed(records[:index]) if record['peer'] == target)
    rejects('post_wrap_false_confirmation', f"operation {prior['index']}: mixed fault confirmation exceeds contiguous receipt",
            lambda mutated: mutated['records'][prior['index']].update(confirmed_frame=frame))

    def corrupt_load(mutated):
        load = next(request for request in mutated['records'][repair['index']]['requests'] if request['kind'] == 'load' and request['frame'] == frame)
        state = load['state_bytes']
        load['state_bytes'] = state[:-2] + f'{int(state[-2:], 16) ^ 1:02x}'

    rejects('post_wrap_corrupt_load', f"operation {repair['index']}: mixed fault LOAD differs from saved state", corrupt_load)

    def move_load(mutated):
        requests = mutated['records'][repair['index']]['requests']
        load_index = next(index for index, request in enumerate(requests) if request['kind'] == 'load' and request['frame'] == frame)
        requests.append(requests.pop(load_index))

    rejects('post_wrap_late_load', f"operation {repair['index']}: mixed fault LOAD lacks immediate replay of frame {frame}", move_load)

    def skip_load(mutated):
        requests = mutated['records'][repair['index']]['requests']
        requests[:] = [request for request in requests if request['kind'] != 'load' or request['frame'] != frame]

    rejects('post_wrap_skipped_load', f"mixed fault round {wrapped['round']}: missing correction of the lost row",
            skip_load)
    if name == WIDE_CASE:
        slot = slots_of(scenario)[wrapped['from']][0]
        advance_index = next(index for index, row in enumerate(repair['requests']) if row['kind'] == 'advance' and row['frame'] == frame)
        certification = next(record['index'] for record in records[repair['index']:] if record['peer'] == target
                             and record['frame_after'] > record['frame_before'] and record['confirmed_frame'] >= frame)

        def same_fold(request):
            original = request['inputs'][slot]['bytes']
            changed = bytearray.fromhex(original)
            changed[-1] ^= 1
            changed[-5] ^= 1
            changed_hex = changed.hex()
            if original == changed_hex or fold_input(original) != fold_input(changed_hex):
                raise ValueError('input collision control must preserve the game fold')
            request['inputs'][slot]['bytes'] = changed_hex

        rejects('post_wrap_fold_collision', f'operation {certification}: mixed fault confirmed input row {frame}',
                lambda mutated: same_fold(mutated['records'][repair['index']]['requests'][advance_index]))

        later = next(record['index'] for record in records[certification + 1:] if record['peer'] == target
                     and record['frame_after'] > record['frame_before'])

        def rewrite_confirmed(mutated):
            replay = deepcopy(repair['requests'][advance_index])
            same_fold(replay)
            mutated['records'][later]['requests'].insert(0, replay)

        rejects('post_wrap_rewritten_input', f'operation {later}: mixed fault rewrote confirmed frame {frame}', rewrite_confirmed)
    return declared
