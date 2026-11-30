"""Require the prediction boundaries and gameplay coverage of the compared schedules."""
from collections.abc import Callable
from copy import deepcopy
from dataclasses import dataclass

from p2p_contract import compare, scenario_width


LOW_PROFILES = {
    f'mesh_{players}_window_{window}_delay_{delay}': (players, window, delay)
    for players, window, delay in ((2, 0, 0), (2, 0, 2), (2, 1, 0), *((count, 1, 2) for count in range(2, 9)))
}

LONG_PROFILES = ((9, 4), (64, 4), (127, 4), (128, 4), (128, 32), (128, 64))
PROFILES = tuple((window, 4) for window in range(2, 9)) + LONG_PROFILES
WINDOW_ONE_RECOVERY = 'mesh_2_window_1_delay_0_recovery'


def window_one_scenario():
    operations = []
    for peer, sample in ((0, '11'), (0, '22'), (0, '22'), (0, '22'), (1, '22')):
        operations.append({'kind': 'step', 'peer': peer, 'bytes': sample + '000000'})
    operations.extend({'kind': 'deliver', 'packet': packet} for packet in range(6))
    for peer, sample in ((0, '22'), (1, '44'), (1, '44')):
        operations.append({'kind': 'step', 'peer': peer, 'bytes': sample + '000000'})
    return {'format': 1, 'players': 2, 'input_delay': 0, 'max_prediction': 1,
            'operations': [{**op, 'now_us': index} for index, op in enumerate(operations, start=1)]}


def window_one_evidence(trace, scenario, *, source=False):
    before, repair, resumed = trace['records'][10], trace['records'][12], trace['records'][13]
    if (before['peer'], before['frame_after'], before['confirmed_frame']) != (1, 1, 0):
        raise ValueError('window-one recovery missed its pre-staging frontier')
    stall_code = None if source else 'PREDICTION_STALL'
    if (repair['peer'], repair['frame_before'], repair['frame_after'], repair['confirmed_frame'], repair['error']) != (1, 1, 1, 1, stall_code):
        raise ValueError('window-one recovery must stop at the repaired boundary')
    if [(request['kind'], request['frame']) for request in repair['requests']] != [('load', 0), ('advance', 0), ('save', 1)]:
        raise ValueError('window-one recovery changed the ordered repair')
    if repair['requests'][1]['state_bytes'] != repair['state'] or repair['state'] != repair['requests'][2]['state_bytes']:
        raise ValueError('window-one recovery must save the corrected state')
    sample = scenario['operations'][repair['index']]['bytes']
    if len(repair['outgoing']) != 1 or _input_row(trace['packets'][repair['outgoing'][0]], 1, 1) != sample:
        raise ValueError('window-one recovery missed the newly staged local row')
    if (resumed['peer'], resumed['frame_before'], resumed['frame_after'], resumed['confirmed_frame'], resumed['error']) != (1, 1, 2, 1, None):
        raise ValueError('window-one retry missed its first forward advance')
    if [(request['kind'], request['frame']) for request in resumed['requests']] != [('save', 1), ('advance', 1)]:
        raise ValueError('window-one retry changed the ordered callbacks')
    if (resumed['outgoing'] or scenario['operations'][resumed['index']]['bytes'] != sample
            or resumed['requests'][-1]['inputs'][1] != {'player': 1, 'status': 'confirmed', 'bytes': sample}):
        raise ValueError('window-one retry changed or republished the staged sample')
    return {'repair': repair['index'], 'decision_frontier': before['confirmed_frame'], 'reported_frontier': repair['confirmed_frame'],
            'repair_state': repair['state'], 'resumed': resumed['index'], 'resumed_state': resumed['state'], 'staged_bytes': sample}


def window_one_control(actual, scenario):
    mutant = deepcopy(actual)
    repair, resumed = mutant['records'][12:14]
    repair.update(frame_after=resumed['frame_after'], error=None, state=resumed['state'])
    repair['requests'].append(resumed['requests'][-1])
    try:
        window_one_evidence(mutant, scenario)
    except ValueError as error:
        if str(error) != 'window-one recovery must stop at the repaired boundary':
            raise
    else:
        raise ValueError('window-one early forward admission survived')


@dataclass(frozen=True)
class StallCase:
    window: int
    build: Callable[[], dict]
    width: int = 4

    def __call__(self):
        return self.build()

    def qualify(self, actual, expected, scenario):
        return (
            {'source': evidence(expected, scenario, self.window, self.width, source=True),
             'godot': evidence(actual, scenario, self.window, self.width)},
            controls(actual, scenario, self.window, self.width),
        )


def require_complete_profiles(profiles):
    if sorted(profiles) != list(PROFILES):
        raise ValueError(f'prediction witness inventory must cover each selected window and width once: {PROFILES}')


def _input_row(packet, sender, frame):
    payload = packet['semantic']
    if ((packet['from'], packet['to'], payload['kind']) != (sender, 1 - sender, 'input')
            or payload['players'] != [sender]):
        return None
    offset = frame - payload['start_frame']
    return payload['frames'][offset] if 0 <= offset < len(payload['frames']) else None


def _received_frame_zero(trace, operations, after_retry, before_repair, window):
    records = trace['records']
    packets = trace['packets']
    submission = next((index for index, op in enumerate(operations)
                       if op['kind'] == 'step' and op['peer'] == 1), None)
    if submission is None or not after_retry < submission < before_repair:
        raise ValueError('prediction witness missed peer-one frame-zero step after retry')
    submitted_bytes = operations[submission]['bytes']
    origin = records[submission]
    if (origin['frame_before'], origin['frame_after'], origin['error']) != (0, 1, None):
        raise ValueError('prediction witness missed peer-one frame-zero advance')
    emissions = [packet_id for packet_id in origin['outgoing']
                 if _input_row(packets[packet_id], 1, 0) == submitted_bytes]
    if len(emissions) != 1:
        raise ValueError('prediction witness missed original frame-zero publication')
    emission = emissions[0]
    deliveries = [index for index, op in enumerate(operations[:before_repair])
                  if op['kind'] == 'deliver' and op['packet'] == emission]
    if len(deliveries) != 1 or deliveries[0] <= submission:
        raise ValueError('prediction witness missed original frame-zero delivery')
    delivery = deliveries[0]
    delivered = records[delivery]
    if (delivered['peer'], delivered['frame_before'], delivered['frame_after'],
            delivered['confirmed_frame'], delivered['error']) != (0, window, window, 0, None):
        raise ValueError('prediction witness missed receiver confirmation at frame-zero delivery')
    acks = [packet_id for packet_id in delivered['outgoing'] if
            (packets[packet_id]['from'], packets[packet_id]['to'], packets[packet_id]['semantic'])
            == (0, 1, {'kind': 'input_ack', 'ack_frame': 0})]
    if len(acks) != 1:
        raise ValueError('prediction witness missed frame-zero receipt acknowledgement')
    return submitted_bytes, emission, delivery, acks[0]


def evidence(trace, scenario, window, width, *, source=False):
    """Check boundary coverage after the general canonical and packet validators."""
    if (scenario['max_prediction'], scenario_width(scenario), scenario['players'], scenario['input_delay']) != (window, width, 2, 0):
        raise ValueError('prediction witness profile')
    operations = scenario['operations']
    records = trace['records']
    steps = [record for op, record in zip(operations, records) if op['kind'] == 'step' and op['peer'] == 0]
    if len(steps) < window + 2:
        raise ValueError('prediction witness missing blocked calls')
    last, staged, retry = steps[window - 1:window + 2]
    if (last['frame_before'], last['frame_after'], last['confirmed_frame'], last['error']) != (window - 1, window, -1, None):
        raise ValueError('prediction witness missed last admissible advance')
    advances = [request for request in last['requests'] if request['kind'] == 'advance']
    if len(advances) != 1 or advances[0]['frame'] != window - 1 or advances[0]['inputs'][1]['status'] != 'predicted':
        raise ValueError('prediction witness missed last speculative row')

    # The source can successfully return a SAVE while declining to advance.
    stall_code = None if source else 'PREDICTION_STALL'
    for record in (staged, retry):
        if (record['frame_before'], record['frame_after'], record['confirmed_frame'], record['error']) != (window, window, -1, stall_code):
            raise ValueError('prediction witness missed unconfirmed cap')
        if any(request['kind'] != 'save' for request in record['requests']):
            raise ValueError('prediction witness did work beyond the unconfirmed cap')
    staged_op, retry_op = (operations[record['index']] for record in (staged, retry))
    if staged_op['bytes'] != retry_op['bytes']:
        raise ValueError('prediction witness changed the stalled sample')
    if len(staged['outgoing']) != 1:
        raise ValueError('prediction witness missed staged publication')
    packet_id = staged['outgoing'][0]
    packet = trace['packets'][packet_id]
    payload = packet['semantic']
    if (_input_row(packet, 0, window) != staged_op['bytes']
            or payload['start_frame'] + len(payload['frames']) - 1 != window):
        raise ValueError('prediction witness missed staged publication')
    if any(_input_row(packet, 0, window) is not None for packet in trace['packets'][:packet_id]):
        raise ValueError('prediction witness carried the blocked sample before the stall')
    if retry['outgoing']:
        raise ValueError('prediction witness repeated stalled publication')

    resumed = [record for record in steps[window + 2:] if record['confirmed_frame'] >= 0]
    if len(resumed) < 2:
        raise ValueError('prediction witness missed confirmation recovery')
    repair, continued = resumed[:2]
    if (repair['frame_before'], repair['frame_after'], repair['confirmed_frame'], repair['error']) != (window, window, 0, stall_code):
        raise ValueError('prediction witness missed frame-zero-confirmed cap')
    if repair['outgoing']:
        raise ValueError('prediction witness repeated repaired stalled publication')
    first_remote, remote_packet, remote_delivery, remote_ack = _received_frame_zero(
        trace, operations, retry['index'], repair['index'], window)
    rollback = [(request['kind'], request['frame']) for request in repair['requests'] if request['kind'] != 'save']
    expected_rollback = [('load', 0), *(('advance', frame) for frame in range(window))]
    if rollback != expected_rollback:
        raise ValueError('prediction witness missed ordered cap repair')
    corrected = next(request for request in repair['requests'] if request['kind'] == 'advance')
    if corrected['inputs'][1] != {'player': 1, 'status': 'confirmed', 'bytes': first_remote}:
        raise ValueError('prediction witness missed original remote sample')
    if (continued['frame_before'], continued['frame_after'], continued['confirmed_frame'], continued['error']) != (window, window + 1, 1, None):
        raise ValueError('prediction witness missed first resumed advance')
    resumed_requests = [request for request in continued['requests'] if request['kind'] != 'save']
    expected_resume = [('load', 1), *(('advance', frame) for frame in range(1, window + 1))]
    if ([(request['kind'], request['frame']) for request in resumed_requests] != expected_resume
            or continued['requests'][-1]['kind'] != 'advance'):
        raise ValueError('prediction witness missed ordered resumed advance')
    original = {'player': 0, 'status': 'confirmed', 'bytes': staged_op['bytes']}
    if resumed_requests[-1]['inputs'][0] != original:
        raise ValueError('prediction witness did not apply the original staged sample once')
    if continued['outgoing']:
        raise ValueError('prediction witness repeated resumed publication')
    confirmed = [next(record['confirmed_frame'] for record in reversed(records) if record['peer'] == peer) for peer in (0, 1)]
    if min(confirmed) < window - 1:
        raise ValueError('prediction witness left the withheld prefix unconfirmed')
    return {
        'window': window, 'input_width': width, 'last_allowed': last['index'], 'blocked': staged['index'], 'retry': retry['index'],
        'staged_packet': packet_id, 'repair': repair['index'], 'repair_rows': window, 'continued': continued['index'],
        'remote_packet': remote_packet, 'remote_delivery': remote_delivery, 'remote_ack': remote_ack,
        'confirmed': confirmed,
    }


def controls(trace, scenario, window, width):
    marks = evidence(trace, scenario, window, width)
    cases = (
        ('unconfirmed_cap_advanced', 'blocked', 'prediction witness missed unconfirmed cap', {'frame_after': window + 1}),
        ('stalled_retry_published', 'retry', 'prediction witness repeated stalled publication', {'outgoing': [marks['staged_packet']]}),
        ('confirmed_cap_advanced', 'repair', 'prediction witness missed frame-zero-confirmed cap', {'frame_after': window + 1}),
        ('cap_repair_load_removed', 'repair', 'prediction witness missed ordered cap repair',
         {'requests': [request for request in trace['records'][marks['repair']]['requests'] if request['kind'] != 'load']}),
    )
    rejected = []

    def reject(name, expected, changed_trace, changed_scenario=scenario):
        try:
            evidence(changed_trace, changed_scenario, window, width)
        except ValueError as error:
            if str(error) != expected:
                raise ValueError(f'{name}: wrong prediction diagnostic: {error}') from error
        else:
            raise ValueError(f'prediction control survived: {name}')
        rejected.append(name)

    for name, mark, expected, mutation in cases:
        changed = deepcopy(trace)
        changed['records'][marks[mark]].update(mutation)
        reject(name, expected, changed)

    early = deepcopy(trace)
    previous_packet = trace['records'][marks['last_allowed']]['outgoing'][0]
    early['packets'][previous_packet]['semantic'] = deepcopy(trace['packets'][marks['staged_packet']]['semantic'])
    reject('blocked_sample_sent_early', 'prediction witness carried the blocked sample before the stall', early)

    missing_delivery = deepcopy(scenario)
    missing_delivery['operations'][marks['remote_delivery']]['packet'] = marks['staged_packet']
    reject('original_frame_zero_delivery_substituted', 'prediction witness missed original frame-zero delivery', trace, missing_delivery)

    over_advance = deepcopy(trace)
    requests = over_advance['records'][marks['continued']]['requests']
    requests.append({**requests[-1], 'frame': window + 1})
    reject('resumed_over_advance', 'prediction witness missed ordered resumed advance', over_advance)
    return rejected


def low_evidence(profile, trace, scenario, *, source=False):
    """Require gameplay, complete mesh delivery, and final agreement after exact comparison."""
    players, window, delay = profile
    if (scenario['players'], scenario['max_prediction'], scenario['input_delay']) != profile:
        raise ValueError('low prediction witness profile')
    records = trace['records']
    terminals = {record['peer']: record for record in records}
    finals = {(record['frame_after'], record['confirmed_frame'], record['state']) for record in terminals.values()}
    if set(terminals) != set(range(players)) or len(finals) != 1:
        raise ValueError('low prediction witness endpoint agreement')
    frame, confirmed, _ = finals.pop()
    if frame < 4 or confirmed < 3:
        raise ValueError('low prediction witness confirmation progress')
    delivered = [op['packet'] for op in scenario['operations'] if op['kind'] == 'deliver']
    if sorted(delivered) != list(range(len(trace['packets']))):
        raise ValueError('low prediction witness delivery inventory')
    observed = {(packet['from'], packet['to'], packet['semantic']['kind']) for packet in trace['packets']}
    links = {(sender, receiver, kind) for sender in range(players) for receiver in range(players)
             if sender != receiver for kind in ('input', 'input_ack')}
    if observed != links:
        raise ValueError('low prediction witness mesh links')
    neutral = '00' * scenario_width(scenario)
    for peer in terminals:
        requests = [request for record in records if record['peer'] == peer for request in record['requests']]
        if window == 0 and any(request['kind'] != 'advance' for request in requests):
            raise ValueError('low prediction witness lockstep callbacks')
        if not any(request['kind'] == 'advance' and request['frame'] >= delay
                   and all(row['status'] == 'confirmed' and row['bytes'] != neutral for row in request['inputs']) for request in requests):
            raise ValueError('low prediction witness confirmed nonzero samples')
    transitions = {}
    stall_code = None if source else 'PREDICTION_STALL'
    for peer in terminals:
        stalled = received = None
        for record, op in zip(records, scenario['operations']):
            if record['peer'] != peer:
                continue
            index = record['index']
            if op['kind'] == 'step':
                if stalled is None and record['frame_before'] == record['frame_after'] and record['error'] == stall_code:
                    stalled = index
                elif record['frame_after'] > record['frame_before']:
                    if received is not None and record['frame_before'] == records[stalled]['frame_before'] and record['error'] is None:
                        transitions[peer] = [stalled, received, index]
                        break
                    stalled = received = None
            if stalled is not None and op['kind'] == 'deliver' and trace['packets'][op['packet']]['semantic']['kind'] == 'input':
                received = index
    required = {0} if profile == (2, 1, 2) else set(terminals)
    if not required <= transitions.keys():
        raise ValueError('low prediction witness missing ordered stall, receipt and recovery')
    return {'frame': frame, 'confirmed': confirmed, 'stall_receipt_recovery': transitions}


def low_confirmation_control(actual, expected, scenario, *, source_revision):
    """Alter a well-formed noninitial frontier and require the exact comparison failure."""
    mutant = deepcopy(actual)
    final = mutant['records'][-1]
    final['confirmed_frame'] -= 1
    try:
        compare(mutant, expected, scenario, source_revision=source_revision)
    except ValueError as error:
        if str(error) != f"operation {final['index']}: confirmed_frame mismatch":
            raise ValueError('low prediction frontier control failed at the wrong boundary') from error
    else:
        raise ValueError('low prediction frontier control survived')
