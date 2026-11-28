"""Wide endpoint rows through rotating one-way faults and queue reuse."""
from copy import deepcopy
from hashlib import blake2b, blake2s

from contract import advance_game_state, initial_game_state
from p2p_contract import fold_input, scenario_delays, slots_of

WIDE_CASE = 'mesh_8_mixed_fault_wrap_width_64'
PROFILES = {
    'mesh_4_mixed_fault_wrap': ((2, 1, 1), (2, 0, 1), 32),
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


def row(frame, slot, width):
    digest = blake2s if width == 32 else blake2b
    return digest(f'{frame}:{slot}'.encode('ascii'), digest_size=width).hexdigest()


def fault_plan(machine_count):
    links = [(sender, target) for sender in range(machine_count) for target in range(machine_count) if sender != target]
    return {round_: links[index % len(links)]
            for index, round_ in enumerate(range(FIRST_FAULT, ROUNDS - PROGRESS_BOUND - RELEASE, PERIOD))}


def is_input_to(packet, link):
    return (packet['from'], packet['to']) == link and packet['semantic']['kind'] == 'input'


def build(name, binary, observe):
    """Derive packet IDs from the pinned engine. The checked volume is replayed from hints in CI."""
    scenario = {**profile(name), 'operations': []}
    operations = scenario['operations']
    machines = slots_of(scenario)
    plan = fault_plan(len(machines))
    cursor = 0
    held = []

    def append(kind, **fields):
        operations.append(dict(kind=kind, now_us=len(operations) + 1, **fields))

    for round_ in range(ROUNDS):
        for slots in machines:
            for slot in slots:
                append('step', peer=slot, bytes=row(round_, slot, scenario['input_width']))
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


def evidence(name, trace, scenario):
    """Bind loss and healing to real flights, original rows and confirmed callback bytes."""
    if {key: value for key, value in scenario.items() if key != 'operations'} != profile(name):
        raise ValueError('mixed fault profile')
    operations = scenario['operations']
    records = trace['records']
    packets = trace['packets']
    players = scenario['players']
    machines = slots_of(scenario)
    delays = scenario_delays(scenario)
    plan = fault_plan(len(machines))
    width = scenario['input_width']
    original = [['00' * width if frame < delay else row(frame - delay, slot, width) for slot, delay in enumerate(delays)]
                for frame in range(ROUNDS + max(delays))]
    canonical = [initial_game_state(players, 2)]
    for inputs in original:
        canonical.append(advance_game_state(canonical[-1], list(map(fold_input, inputs)), 2))

    received = [[-1] * players for _ in machines]
    pending = [[set() for _ in range(players)] for _ in machines]
    boundaries = [{0: canonical[0]} for _ in machines]
    saved = [{} for _ in machines]
    verified = [0] * len(machines)
    confirmed = [-1] * len(machines)
    loads = [{} for _ in machines]
    arrivals = {}
    steps = 0
    sent = [[] for _ in range(ROUNDS + 1)]
    delivered = [[] for _ in sent]
    faults = []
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
                delivered[round_].append(packet['id'])
                arrivals.setdefault(packet['id'], index)
                slots = machines[packet['from']]
                # The agreed delay pads the startup prefix with zeroes. Bind that
                # implicit prefix to delivery of the first stamped remote sample.
                for slot in slots:
                    if body['start_frame'] == delays[slot] and received[endpoint][slot] == -1:
                        received[endpoint][slot] = delays[slot] - 1
                for frame, inputs in enumerate(body['frames'], body['start_frame']):
                    if frame >= len(original) or inputs != ''.join(original[frame][slot] for slot in slots):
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
        sent[round_].extend(packet_id for packet_id in record['outgoing'] if packets[packet_id]['semantic']['kind'] == 'input')
        frontier = record['confirmed_frame']
        if frontier > min(received[endpoint]):
            raise ValueError(f'operation {index}: mixed fault confirmation exceeds contiguous receipt')
        if frontier < confirmed[endpoint] or record['frame_after'] - frontier - 1 > WINDOW:
            raise ValueError(f'operation {index}: mixed fault confirmation or prediction bound')
        confirmed[endpoint] = frontier

        for request in record['requests']:
            frame = request['frame']
            state = bytes.fromhex(request['state_bytes'])
            if request['kind'] == 'save':
                saved[endpoint][frame] = state
            elif request['kind'] == 'load':
                if saved[endpoint].get(frame) != state:
                    raise ValueError(f'operation {index}: mixed fault LOAD differs from saved state')
                loads[endpoint].setdefault(frame, []).append(index)
            else:
                boundaries[endpoint][frame + 1] = state
        if op['kind'] == 'step' and record['frame_after'] == round_ + 1:
            # A late delivery can unlock confirmation before its next advance
            # repairs speculative state. Check every newly confirmed boundary
            # on that advance, while its requests still carry the corrected bytes.
            for boundary in range(verified[endpoint] + 1, frontier + 2):
                if boundaries[endpoint].get(boundary) != canonical[boundary]:
                    raise ValueError(f'operation {index}: mixed fault canonical confirmed boundary {boundary}')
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
    for round_ in range(ROUNDS):
        drop = plan.get(round_)
        hold = plan.get(round_ - 1) or plan.get(round_ - RELEASE)
        expected = []
        for packet in sent[round_]:
            if is_input_to(packets[packet], hold):
                held.append(packet)
            elif not is_input_to(packets[packet], drop):
                expected.append(packet)
        if (drop is not None and sum(is_input_to(packets[packet], drop) for packet in sent[round_]) != 1
                or hold is not None and sum(is_input_to(packets[packet], hold) for packet in sent[round_]) != 1):
            raise ValueError(f'mixed fault round {round_}: expected affected flight')
        if round_ - RELEASE in plan:
            older, newer = held
            expected.extend([newer, older, newer])
            held.clear()
        if delivered[round_ + 1] != expected:
            raise ValueError(f'mixed fault round {round_}: loss, reversal or duplication evidence')

    for fault in faults:
        round_ = fault['round']
        link = (fault['from'], fault['to'])
        release_packet = delivered[round_ + RELEASE + 1][-1]
        body = packets[release_packet]['semantic']
        missing = fault['corrected_frame']
        if not body['start_frame'] <= missing < body['start_frame'] + len(body['frames']):
            raise ValueError(f'mixed fault round {round_}: newer flight omitted lost row')
        fault['release_operation'] = arrivals[release_packet]
        repairs = (index for index in loads[link[1]].get(missing, []) if fault['release_operation'] < index <= fault['deadline_operation'])
        repair = next(repairs, None)
        if repair is None:
            raise ValueError(f'mixed fault round {round_}: missing correction of the lost row')
        fault['repair_operation'] = repair

    if (steps != ROUNDS * players or len(faults) != len(plan) or max_row != width * max(scenario['layout'])
            or min(verified) <= RING or not any(fault['corrected_frame'] >= RING for fault in faults)):
        raise ValueError('mixed fault missing wide confirmed wrap')
    result = {'verified_rows': verified, 'maximum_packet_row_bytes': max_row, 'progress_bound_rounds': PROGRESS_BOUND, 'faults': faults}
    if width == 64:
        result.update(input_width=width, maximum_encoded_packet_bytes=max(packet['wire_bytes'] for packet in packets))
    if max_compressed:
        result['maximum_compressed_input_bytes'] = max_compressed
    return result


def controls(name, trace, scenario):
    """Mutate the same exercised post-wrap delivery, confirmation and repair."""
    marks = evidence(name, trace, scenario)
    wrapped = next(fault for fault in marks['faults'] if fault['corrected_frame'] >= RING)
    target = wrapped['to']
    frame = wrapped['corrected_frame']
    records = trace['records']
    repair = records[wrapped['repair_operation']]
    index = wrapped['release_operation']
    packet_id = scenario['operations'][index]['packet']
    declared = []

    def rejects(label, expected, mutate):
        mutated = deepcopy(trace)
        mutate(mutated)
        try:
            evidence(name, mutated, scenario)
        except ValueError as failure:
            if str(failure) != expected:
                raise ValueError(f'{label}: {failure}') from failure
            declared.append({'control': label, 'diagnostic': expected})
        else:
            raise ValueError(f'{label}: mixed fault control survived')

    def corrupt_input(mutated):
        body = mutated['packets'][packet_id]['semantic']
        row_index = frame - body['start_frame']
        original = body['frames'][row_index]
        body['frames'][row_index] = original[:-2] + f'{int(original[-2:], 16) ^ 1:02x}'

    rejects('post_wrap_corrupt_flight', f'operation {index}: mixed fault flight differs from original input', corrupt_input)
    prior = next(record for record in reversed(records[:index]) if record['peer'] == target)
    rejects('post_wrap_false_confirmation', f"operation {prior['index']}: mixed fault confirmation exceeds contiguous receipt",
            lambda mutated: mutated['records'][prior['index']].update(confirmed_frame=frame))

    def corrupt_load(mutated):
        load = next(request for request in mutated['records'][repair['index']]['requests'] if request['kind'] == 'load')
        state = load['state_bytes']
        load['state_bytes'] = state[:-2] + f'{int(state[-2:], 16) ^ 1:02x}'

    rejects('post_wrap_corrupt_load', f"operation {repair['index']}: mixed fault LOAD differs from saved state", corrupt_load)

    def skip_load(mutated):
        mutated['records'][repair['index']]['requests'] = [request for request in repair['requests'] if request['kind'] != 'load']

    rejects('post_wrap_skipped_load', f"mixed fault round {wrapped['round']}: missing correction of the lost row",
            skip_load)
    return declared
