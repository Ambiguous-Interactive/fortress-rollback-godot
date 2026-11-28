"""Asymmetric three-player recovery through the fixed 128-row queue ring."""
from copy import deepcopy
from p2p_contract import scenario_width, validate_scenario
from contract import initial_game_state, advance_game_state

NAME = 'mesh_3_asymmetric_recovery_wrap'
ROUNDS = 132


def build(binary, observe):
    scenario = {'format': 1, 'players': 3, 'input_delay': 0, 'max_prediction': 8, 'operations': [],
                'lifecycle': {'quality_us': 100000000, 'keepalive_us': 100000000, 'notify_us': 5000000,
                              'timeout_us': 10000000, 'checksum_interval': 0, 'divergent_peer': -1}}
    now = 0; latest = None; delivered = set()
    def append(kind, **kwargs):
        nonlocal now
        now += 1; scenario['operations'].append(dict(kind=kind, now_us=now, **kwargs))
    def flush(release):
        nonlocal latest
        for _ in range(10):
            pending = [p for p in latest['packets'] if p['id'] not in delivered
                       and (release or not (p['from'] == 2 and p['to'] == 0))]
            if not pending:
                return
            pending.sort(key=lambda p: (p['from'] == 2 and p['to'] == 0, -p['id'] if p['from'] == 2 and p['to'] == 0 else p['id']))
            for packet in pending:
                delivered.add(packet['id']); append('deliver', packet=packet['id'])
            latest = observe(binary, scenario)
        raise ValueError('asymmetric recovery flush bound')
    for frame in range(ROUNDS):
        for peer in range(3):
            append('step', peer=peer, bytes=((frame + 1) * (peer + 1) * 17).to_bytes(4, 'little').hex())
        latest = observe(binary, scenario)
        flush(frame % 3 == 2)
    flush(True)
    for peer in range(3):
        append('step', peer=peer, bytes=((ROUNDS + 1) * (peer + 1) * 17).to_bytes(4, 'little').hex())
    latest = observe(binary, scenario); flush(True)
    validate_scenario(scenario)
    return scenario


def evidence(value, scenario):
    """Require actual late multi-row delivery, correction and wrapped canonical history."""
    if (scenario['players'], scenario['max_prediction'], scenario['input_delay'], scenario_width(scenario)) != (3, 8, 0, 4):
        raise ValueError('asymmetric recovery profile')
    counts = {'loads': [0, 0, 0], 'steps': [0, 0, 0], 'late_batches': 0, 'wrapped_loads': 0}
    received = [[-1] * 3 for _ in range(3)]
    pending = [[set() for _ in range(3)] for _ in range(3)]
    confirmed = [-1] * 3
    submitted = [{} for _ in range(3)]
    canonical = [initial_game_state(3, 2)]
    for frame in range(ROUNDS + 1):
        canonical.append(advance_game_state(canonical[-1], [(frame + 1) * (peer + 1) * 17 for peer in range(3)], 2))
    boundaries = [{0: canonical[0]} for _ in range(3)]
    verified = [set() for _ in range(3)]
    for op, record in zip(scenario['operations'], value['records']):
        peer = record['peer']
        sender = peer
        delivered_rows = 0
        if op['kind'] == 'step':
            if record['error'] is not None or record['frame_after'] != record['frame_before'] + 1:
                raise ValueError('asymmetric recovery forward progress')
            counts['steps'][peer] += 1
            pending[peer][peer].add(record['frame_before'])
            submitted[peer][record['frame_before']] = op['bytes']
        if op['kind'] == 'deliver':
            packet = value['packets'][op['packet']]
            if packet['to'] != peer:
                raise ValueError(f"operation {record['index']}: packet addressed to another endpoint")
            body = packet['semantic']
            if body['kind'] == 'input':
                sender = packet['from']
                delivered_rows = len(body['frames'])
                for frame, row in enumerate(body['frames'], start=body['start_frame']):
                    if submitted[sender].get(frame) != row:
                        raise ValueError(f"operation {record['index']}: delivered input differs from original submission")
                    if frame > received[peer][sender]:
                        pending[peer][sender].add(frame)
        previous = received[peer][sender]
        while received[peer][sender] + 1 in pending[peer][sender]:
            received[peer][sender] += 1
            pending[peer][sender].remove(received[peer][sender])
        if peer == 0 and sender == 2 and delivered_rows >= 3 and min(received[0][1], received[0][2]) >= previous + 3:
            counts['late_batches'] += 1
        frontier = min(received[peer])
        if record['confirmed_frame'] > frontier:
            raise ValueError(f"operation {record['index']}: confirmation exceeds received input")
        if record['confirmed_frame'] < confirmed[peer]:
            raise ValueError(f"operation {record['index']}: confirmation regressed")
        confirmed[peer] = record['confirmed_frame']
        if record['frame_after'] - confirmed[peer] - 1 > scenario['max_prediction']:
            raise ValueError(f"operation {record['index']}: prediction window exceeded")
        if op['kind'] == 'deliver' and peer == 0 and record['frame_after'] > 129 and frontier + 1 < record['frame_after']:
            counts.setdefault('withheld_confirmation', {'operation': record['index'], 'frontier': frontier})
        for request in record['requests']:
            boundary = request['frame'] + int(request['kind'] == 'advance')
            boundaries[peer][boundary] = bytes.fromhex(request['state_bytes'])
            if request['kind'] == 'load':
                counts['loads'][peer] += 1
                counts['wrapped_loads'] += int(peer == 0 and request['frame'] >= 128)
        if op['kind'] == 'step':
            for boundary in range(record['confirmed_frame'] + 2):
                if boundaries[peer].get(boundary) != canonical[boundary]:
                    raise ValueError('asymmetric recovery canonical confirmed boundary')
                verified[peer].add(boundary)
    counts['canonical_boundaries'] = [len(frames) for frames in verified]
    if min(counts['canonical_boundaries']) < 129:
        raise ValueError('asymmetric recovery missing canonical wrap')
    if (counts['steps'] != [ROUNDS + 1] * 3 or counts['loads'][0] < 40 or counts['late_batches'] < 40
            or counts['wrapped_loads'] < 1 or 'withheld_confirmation' not in counts):
        raise ValueError('asymmetric recovery missing exercised history')
    return counts


def controls(value, scenario):
    """Keep named exercise and independent-history gates fail closed."""
    marks = evidence(value, scenario)
    mutants = {}
    withheld = marks['withheld_confirmation']
    index = withheld['operation']
    false_confirmation = deepcopy(value)
    false_confirmation['records'][index]['confirmed_frame'] = withheld['frontier'] + 1
    mutants['wrapped_false_confirmation'] = (false_confirmation, f'operation {index}: confirmation exceeds received input')
    regressed = deepcopy(value)
    previous = next(record['confirmed_frame'] for record in reversed(value['records'][:index]) if record['peer'] == 0)
    regressed['records'][index]['confirmed_frame'] = previous - 1
    mutants['wrapped_regressed_confirmation'] = (regressed, f'operation {index}: confirmation regressed')
    over_predicted = deepcopy(value)
    record = over_predicted['records'][index]
    record['frame_after'] = record['confirmed_frame'] + scenario['max_prediction'] + 2
    mutants['wrapped_over_prediction'] = (over_predicted, f'operation {index}: prediction window exceeded')
    corrupted_input = deepcopy(value)
    deliveries = ((record, corrupted_input['packets'][op['packet']])
                  for op, record in zip(scenario['operations'][index:], corrupted_input['records'][index:]) if op['kind'] == 'deliver')
    record, packet = next((record, packet) for record, packet in deliveries
                          if (packet['from'], packet['to'], packet['semantic']['kind']) == (2, 0, 'input'))
    row = packet['semantic']['frames'][-1]
    packet['semantic']['frames'][-1] = row[:-2] + ('ff' if row[-2:] != 'ff' else '00')
    mutants['wrapped_delivered_row_corrupted'] = (corrupted_input,
                                                  f"operation {record['index']}: delivered input differs from original submission")
    skipped = deepcopy(value)
    for record in skipped['records']:
        record['requests'] = [q for q in record['requests'] if not (q['kind'] == 'load' and q['frame'] >= 128)]
    mutants['wrapped_correction_removed'] = (skipped, 'asymmetric recovery missing exercised history')
    corrupted = deepcopy(value)
    record = next(r for r in corrupted['records'] if r['peer'] == 0 and r['confirmed_frame'] >= 128 and r['requests'])
    request = next(q for q in reversed(record['requests']) if q['frame'] + int(q['kind'] == 'advance') <= record['confirmed_frame'] + 1)
    raw = bytearray.fromhex(request['state_bytes']); raw[4] ^= 1; request['state_bytes'] = raw.hex()
    mutants['corrected_boundary_corrupted'] = (corrupted, 'asymmetric recovery canonical confirmed boundary')
    for name, (mutant, diagnostic) in mutants.items():
        try:
            evidence(mutant, scenario)
        except ValueError as error:
            if str(error) != diagnostic:
                raise ValueError('asymmetric recovery control wrong boundary: ' + name + ': ' + str(error)) from error
        else:
            raise ValueError('asymmetric recovery control survived: ' + name)
    return list(mutants)
