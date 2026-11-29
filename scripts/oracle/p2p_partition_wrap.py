"""Bidirectional cuts after all endpoints wrap their input queues."""
from collections import Counter
from copy import deepcopy

from contract import advance_game_state, initial_game_state
from p2p_contract import fold_input, scenario_delays, slots_of

PROFILES = {
    'partition_heal_wrap_couch': ((3, 2, 2, 1), (2, 0, 1, 0), (1, 2)),
    'partition_heal_wrap_2': ((1, 1), (2, 0), (0, 1)),
    'partition_heal_wrap_3': ((2, 1), (0, 2), (0, 1)),
    'partition_heal_wrap_4': ((2, 1, 1), (1, 2, 0), (0, 2)),
    'partition_heal_wrap_5': ((2, 2, 1), (0, 1, 2), (1, 2)),
    'partition_heal_wrap_6': ((2, 2, 1, 1), (2, 0, 1, 0), (0, 3)),
    'partition_heal_wrap_7': ((2, 2, 2, 1), (0, 2, 1, 0), (0, 2)),
}
FIRST = 132
CUT_ROUNDS = 4
RECOVERY_ROUNDS = 6
TOTAL = FIRST + CUT_ROUNDS + RECOVERY_ROUNDS
CUT_US = 100_000
RELEASE_US = 820_000


def cut_links(name):
    first, second = PROFILES[name][2]
    return ((first, second), (second, first))


def profile(name):
    layout, delays, _ = PROFILES[name]
    return {'format': 1, 'players': sum(layout), 'layout': list(layout), 'delays': list(delays),
            'input_delay': 0, 'max_prediction': 8,
            'lifecycle': {'quality_us': 100000000, 'keepalive_us': 100000000, 'notify_us': 500000,
                          'timeout_us': 5000000, 'checksum_interval': 0, 'divergent_peer': -1}}


def row(frame, slot):
    return ((frame + 1) * (slot + 1) * 17).to_bytes(4, 'little').hex()


def build(name, binary, observe):
    """Withhold real emissions on the cut and drain every other link."""
    scenario = {**profile(name), 'operations': []}
    links = cut_links(name)
    operations = scenario['operations']
    cursor = 0
    held = []
    now = 0

    def append(kind, **fields):
        nonlocal now
        operations.append(dict(kind=kind, now_us=now, **fields))
        now += 1

    def flush(cut=False):
        nonlocal cursor
        for _ in range(10):
            packets = observe(binary, scenario)['packets']
            if cursor == len(packets):
                return
            start = len(operations)
            for packet in packets[cursor:]:
                if cut and (packet['from'], packet['to']) in links:
                    held.append(packet['id'])
                else:
                    append('deliver', packet=packet['id'])
            cursor = len(packets)
            if start == len(operations):
                return
        raise ValueError('partition packet drain exceeded its bound')

    for frame in range(TOTAL):
        cut = FIRST <= frame < FIRST + CUT_ROUNDS
        if cut:
            now = CUT_US + (frame - FIRST) * 180_000
        if frame == FIRST + CUT_ROUNDS:
            now = RELEASE_US
            if not held:
                raise ValueError('partition released no original flights')
            for packet_id in held:
                append('deliver', packet=packet_id)
            flush()
        if frame >= FIRST + CUT_ROUNDS:
            now = RELEASE_US + 80_000 + (frame - FIRST - CUT_ROUNDS) * 100_000
        for slot in range(scenario['players']):
            append('step', peer=slot, bytes=row(frame, slot))
        flush(cut)
    return scenario


def evidence(name, trace, scenario):
    """Check each endpoint against original inputs and exact packet receipts."""
    if {key: value for key, value in scenario.items() if key != 'operations'} != profile(name):
        raise ValueError('wrapped partition profile')
    links = cut_links(name)
    players = scenario['players']
    machines = slots_of(scenario)
    endpoints = len(machines)
    delays = scenario_delays(scenario)
    originals = [['00000000' if frame < delay else row(frame - delay, slot) for slot, delay in enumerate(delays)]
                 for frame in range(TOTAL + max(delays))]
    canonical = [initial_game_state(players, 2)]
    for inputs in originals:
        canonical.append(advance_game_state(canonical[-1], list(map(fold_input, inputs)), 2))
    canonical = [state.hex() for state in canonical]
    received = [[-1] * players for _ in machines]
    confirmed = [-1] * endpoints
    checked = [-1] * endpoints
    applied = [{} for _ in machines]
    saved = [{} for _ in machines]
    emitted = set()
    delivered = {}
    held = {link: [] for link in links}
    released = {}
    healed = {target: {'sender': sender, 'frame': FIRST + scenario['delays'][sender]}
              for sender, target in links}
    signals = {'network_interrupted': {}, 'network_resumed': {}}
    healthy = set()
    requests = Counter()
    prefix = None
    steps = 0
    affected_last = FIRST + CUT_ROUNDS - 1 + max(scenario['delays'][sender] for sender, _ in links)
    recovery_round = None

    for op, record in zip(scenario['operations'], trace['records'], strict=True):
        index, endpoint = record['index'], record['peer']
        now = op['now_us']
        cutting = CUT_US <= now < RELEASE_US
        if cutting and prefix is None:
            if min(checked) < 128:
                raise ValueError('wrapped partition missing canonical confirmation before cut')
            prefix = checked[:]
        if op['kind'] == 'step':
            frame, slot = divmod(steps, players)
            if (frame >= TOTAL or op['peer'] != slot or record['frame_before'] != frame
                    or record['frame_after'] != frame + int(slot == machines[endpoint][-1])
                    or op['bytes'] != row(frame, slot)):
                raise ValueError(f'operation {index}: wrapped partition step schedule')
            received[endpoint][slot] = frame + delays[slot]
            steps += 1
        if op['kind'] == 'deliver':
            packet_id = op['packet']
            packet = trace['packets'][packet_id]
            sender = packet['from']
            link = (sender, endpoint)
            if packet_id in delivered or packet_id not in emitted or packet['to'] != endpoint or (cutting and link in links):
                raise ValueError(f'operation {index}: wrapped partition flight delivery')
            delivered[packet_id] = now
            body = packet['semantic']
            if body['kind'] == 'input':
                slots = machines[sender]
                had = received[endpoint][slots[0]]
                previous = had
                for frame, values in enumerate(body['frames'], body['start_frame']):
                    if not 0 <= frame < len(originals) or values != ''.join(originals[frame][slot] for slot in slots):
                        raise ValueError(f'operation {index}: wrapped partition original flight row')
                    if frame > had + 1 and not (had == -1 and frame == delays[slots[0]]):
                        raise ValueError(f'operation {index}: wrapped partition flight gap')
                    had = max(had, frame)
                for slot in slots:
                    received[endpoint][slot] = had
                if cutting:
                    round_ = steps // players - 1
                    if previous < round_ + delays[slots[0]] <= had:
                        healthy.add((round_, link))
                if (link in links and packet_id in held[link] and endpoint not in released
                        and previous < healed[endpoint]['frame'] <= had):
                    released[endpoint] = index
        for packet_id in record['outgoing']:
            packet = trace['packets'][packet_id]
            link = (packet['from'], packet['to'])
            emitted.add(packet_id)
            if cutting and link in links:
                held[link].append(packet_id)

        frontier = record['confirmed_frame']
        if frontier > min(received[endpoint]):
            raise ValueError(f'operation {index}: wrapped partition confirmation exceeds receipt')
        if frontier < confirmed[endpoint] or record['frame_after'] - 1 - frontier > scenario['max_prediction']:
            raise ValueError(f'operation {index}: wrapped partition confirmation window')
        confirmed[endpoint] = frontier

        for event in record['events']:
            kind = event['kind']
            if kind == 'wait_recommendation':
                continue
            link = (event['peer'], endpoint)
            if kind not in signals or link not in links or link in signals[kind]:
                raise ValueError(f'operation {index}: wrapped partition unexpected lifecycle event')
            if kind == 'network_interrupted' and not cutting:
                raise ValueError(f'operation {index}: wrapped partition interruption outside cut')
            if kind == 'network_resumed' and (cutting or link not in signals['network_interrupted']
                                              or op['kind'] != 'deliver' or op['packet'] not in held[link]):
                raise ValueError(f'operation {index}: wrapped partition resume outside release')
            signals[kind][link] = index

        callbacks = record['requests']
        for offset, callback in enumerate(callbacks):
            kind, frame = callback['kind'], callback['frame']
            requests[kind] += 1
            if kind == 'save':
                saved[endpoint][frame] = (index, callback['state_bytes'])
            elif kind == 'advance':
                row_state = (callback['state_bytes'], [entry['bytes'] for entry in callback['inputs']])
                if frame <= checked[endpoint] and row_state != (canonical[frame + 1], originals[frame]):
                    raise ValueError(f'operation {index}: wrapped partition changed confirmed frame {frame}')
                applied[endpoint][frame] = row_state
            elif endpoint in released and 'load' not in healed[endpoint]:
                repair = healed[endpoint]
                saved_boundary = saved[endpoint].get(frame)
                if frame != repair['frame'] or saved_boundary is None or saved_boundary[1] != callback['state_bytes']:
                    raise ValueError(f'operation {index}: wrapped partition wrong recovery target')
                if callback['state_bytes'] != canonical[frame]:
                    raise ValueError(f'operation {index}: wrapped partition noncanonical LOAD boundary')
                replay = callbacks[offset + 1:offset + 2]
                if (not replay or (replay[0]['kind'], replay[0]['frame'], replay[0]['state_bytes']) != ('advance', frame, canonical[frame + 1])
                        or [entry['bytes'] for entry in replay[0]['inputs']] != originals[frame]):
                    raise ValueError(f'operation {index}: wrapped partition recovery did not replay original row')
                repair.update(save=saved_boundary[0], load=index, reported_before_load=record['pre_confirmed'],
                              canonical_before_load=checked[endpoint])

        # A delivery can report new input confirmation while the game still
        # holds predictions. Verify that history on the next successful step.
        if record['frame_after'] > record['frame_before']:
            for frame in range(checked[endpoint] + 1, frontier + 1):
                if applied[endpoint].get(frame) != (canonical[frame + 1], originals[frame]):
                    raise ValueError(f'operation {index}: wrapped partition canonical frame {frame}')
            checked[endpoint] = frontier
        if op['kind'] == 'step' and steps % players == 0 and recovery_round is None and min(checked) >= affected_last:
            recovery_round = steps // players - FIRST - CUT_ROUNDS

    if steps != TOTAL * players or recovery_round is None or not 1 <= recovery_round <= RECOVERY_ROUNDS:
        raise ValueError('wrapped partition missed confirmation deadline')
    healthy_links = {(sender, target) for sender in range(endpoints) for target in range(endpoints) if sender != target} - set(links)
    expected_healthy = {(frame, link) for frame in range(FIRST, FIRST + CUT_ROUNDS) for link in healthy_links}
    if missing := expected_healthy - healthy:
        frame, link = min(missing)
        raise ValueError(f'wrapped partition missing fresh input in round {frame} on {link}')
    if emitted != set(delivered) or healthy - expected_healthy:
        raise ValueError('wrapped partition unexpected healthy traffic or incomplete release')
    for link, packets in held.items():
        if not packets or any(not RELEASE_US <= delivered[packet] < RELEASE_US + 80_000 for packet in packets):
            raise ValueError('wrapped partition release boundary')
        last_contact = max(delivered[p['id']] for p in trace['packets']
                           if (p['from'], p['to']) == link and delivered[p['id']] < CUT_US)
        if link not in signals['network_interrupted'] or link not in signals['network_resumed']:
            raise ValueError(f'wrapped partition missing interruption or resume for {link}')
        ops = scenario['operations']
        silence = ops[signals['network_interrupted'][link]]['now_us'] - last_contact
        outage = ops[signals['network_resumed'][link]]['now_us'] - last_contact
        if not scenario['lifecycle']['notify_us'] < silence <= outage < scenario['lifecycle']['timeout_us']:
            raise ValueError('wrapped partition notify or timeout boundary')
        target = link[1]
        if target not in released or 'load' not in healed[target]:
            raise ValueError(f'wrapped partition missing repair at endpoint {target}')
        healed[target].update(release=released[target], held=len(packets), held_packet_ids=packets, notify_silence_us=silence, outage_us=outage,
                              interrupt=signals['network_interrupted'][link], resume=signals['network_resumed'][link])
    return {'prefix': prefix, 'confirmed': checked, 'reported_frontiers': confirmed,
            'affected_last': affected_last, 'recovery_round': recovery_round,
            'repairs': healed, 'requests': dict(requests), 'packets': len(delivered),
            'healthy_link_rounds': len(healthy)}


def controls(name, trace, scenario):
    marks = evidence(name, trace, scenario)
    endpoint, repair = min(marks['repairs'].items())
    resume, load = repair['resume'], repair['load']
    event_index = next(i for i, event in enumerate(trace['records'][resume]['events']) if event['kind'] == 'network_resumed')
    index = next(r['index'] for r in trace['records'] if r['peer'] == endpoint
                 and CUT_US <= scenario['operations'][r['index']]['now_us'] < RELEASE_US
                 and r['frame_before'] > repair['frame'])
    def corrupt_boundary(mutant):
        for position, kind in ((repair['save'], 'save'), (load, 'load')):
            callback = next(q for q in mutant['records'][position]['requests'] if q['kind'] == kind and q['frame'] == repair['frame'])
            state = callback['state_bytes']
            callback['state_bytes'] = state[:-2] + f'{int(state[-2:], 16) ^ 1:02x}'

    mutants = {
        'wrapped_partition_resume_removed': (f"wrapped partition missing interruption or resume for {(repair['sender'], endpoint)}",
                                             lambda t: t['records'][resume]['events'].pop(event_index)),
        'wrapped_partition_wrong_load': (f'operation {load}: wrapped partition wrong recovery target',
                                         lambda t: next(q for q in t['records'][load]['requests'] if q['kind'] == 'load')
                                         .update(frame=repair['frame'] - 1)),
        'wrapped_partition_corrupt_load_boundary': (f'operation {load}: wrapped partition noncanonical LOAD boundary', corrupt_boundary),
        'wrapped_partition_early_confirmation': (f'operation {index}: wrapped partition confirmation exceeds receipt',
                                                 lambda t: t['records'][index].update(confirmed_frame=repair['frame'])),
    }
    if name == 'partition_heal_wrap_4':
        link = (1, 0)
        flights = [(op['now_us'], op['packet']) for op in scenario['operations'] if op['kind'] == 'deliver'
                   and (trace['packets'][op['packet']]['from'], trace['packets'][op['packet']]['to']) == link
                   and trace['packets'][op['packet']]['semantic']['kind'] == 'input']
        previous = max((now, packet) for now, packet in flights if now < CUT_US)[1]
        first, second, *_ = (packet for now, packet in flights if CUT_US <= now < RELEASE_US)

        def stale_healthy_flight(mutant):
            prior, delayed, following = [mutant['packets'][packet]['semantic'] for packet in (previous, first, second)]
            if delayed['start_frame'] + len(delayed['frames']) != following['start_frame']:
                raise ValueError('healthy route control requires adjacent flights')
            following.update(start_frame=delayed['start_frame'], frames=delayed['frames'] + following['frames'])
            delayed.update(start_frame=prior['start_frame'], frames=prior['frames'])

        mutants['wrapped_partition_healthy_flight_stale'] = (f'wrapped partition missing fresh input in round {FIRST} on {link}', stale_healthy_flight)
    failures = {}
    for control, (diagnostic, mutate) in mutants.items():
        mutant = deepcopy(trace)
        mutate(mutant)
        try:
            evidence(name, mutant, scenario)
        except ValueError as error:
            if str(error) != diagnostic:
                raise ValueError(f'{control}: unexpected rejection: {error}') from error
            failures[control] = str(error)
        else:
            raise ValueError(f'{control}: control survived')
    return failures
