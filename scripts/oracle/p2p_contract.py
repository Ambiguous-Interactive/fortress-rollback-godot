"""Strict multiplayer observations and independent submitted-input canonical prefixes."""
from copy import deepcopy

import p2p_lifecycle as lifecycle
from contract import fields, integer, hex_bytes, checksum, initial_game_state, advance_game_state
from source_wire import REVIEWED_REVISION as REVISION, header as _raw_header, wire_version

# Source delay refusals and the matching production Godot codes.
DELAY_ERRORS = {'InputDelayDecreaseUnsupported': 'UNSUPPORTED', 'FrameDelayTooLarge': 'INVALID_CONFIGURATION',
                'ConfigValueOutOfRange': 'INVALID_CONFIGURATION'}
# Source advance refusals and the matching production Godot codes; the missing-input
# refusal is the pinned upstream's partially-staged advance (one row slot missing).
INPUT_ERRORS = {'MissingLocalInput': 'MISSING_LOCAL_INPUT'}
# Configured input widths both engines compare; an omitted field stays four bytes.
WIDTHS = (1, 4, 32, 64)
DEFAULT_WIDTH = 4


def scenario_width(scenario):
    return scenario.get('input_width', DEFAULT_WIDTH)


def fold_input(hex_text):
    """Fold one input of any configured width into the game's u32 accumulator contribution.

    At the default width four this is exactly the little-endian u32 read, so every
    earlier fixture's arithmetic is unchanged; wider rows fold the remaining bytes
    positionally, and both engines implement the same fold.
    """
    value = 0
    for index, byte in enumerate(bytes.fromhex(hex_text)):
        value ^= byte << (8 * (index % 4))
    return value


def slots_of(scenario):
    """Local slot lists per machine address; an omitted layout stays one slot per endpoint."""
    if 'layout' not in scenario:
        return [[slot] for slot in range(scenario['players'])]
    slots = []
    start = 0
    for size in scenario['layout']:
        slots.append(list(range(start, start + size)))
        start += size
    return slots


def scenario_delays(scenario):
    """Per-slot starting delays; an omitted field stays the shared input_delay for every endpoint.

    Each machine constructs its session with its own delay, applied to its local slots,
    exactly as pinned upstream applies `with_input_delay` per endpoint.
    """
    if 'delays' not in scenario:
        return [scenario['input_delay']] * scenario['players']
    owner = [machine for machine, slots in enumerate(slots_of(scenario)) for _ in slots]
    return [scenario['delays'][owner[slot]] for slot in range(scenario['players'])]


def _trunc_div(numerator, denominator):
    """C++-style truncation, matching GDScript and Rust integer division for negatives."""
    quotient = numerator // denominator
    if quotient < 0 and quotient * denominator != numerator:
        quotient += 1
    return quotient


def godot_max_delay(max_prediction, capacity=128):
    """FortressPeerSession.max_input_delay for the oracle's configured queues; unclamped, exactly as production computes it."""
    return _trunc_div(capacity - 2 * max_prediction - 2, 2)


def comparable_delay(delay, max_prediction, capacity=128):
    """Upstream accepts up to capacity - 1 - max_prediction; Godot's peer bound is lower. Only values outside that band compare."""
    return delay <= godot_max_delay(max_prediction, capacity) or capacity - 1 - max_prediction < delay <= 1000


def expected_delay_error(current, delay, max_prediction, capacity=128):
    if delay > godot_max_delay(max_prediction, capacity):
        return 'INVALID_CONFIGURATION'
    return 'UNSUPPORTED' if delay < current else None


def validate_scenario(value):
    if type(value) is not dict:
        raise ValueError('p2p scenario: invalid object')
    fields(value, 'format players input_delay max_prediction operations' + (' lifecycle' if 'lifecycle' in value else '')
           + (' queue_capacity' if 'queue_capacity' in value else '') + (' input_width' if 'input_width' in value else '')
           + (' layout' if 'layout' in value else '') + (' delays' if 'delays' in value else ''), 'p2p scenario')
    integer(value['format'], 1, 1, 'format')
    integer(value['players'], 2, 8, 'players')
    integer(value['input_delay'], 0, 2, 'delay')
    integer(value['max_prediction'], 0, 128, 'prediction')
    low_window = value['max_prediction'] < 2
    if low_window and (any(field in value for field in ('layout', 'delays', 'lifecycle'))
                       or value['input_delay'] not in (0, 2)
                       or (value['players'] > 2 and (value['max_prediction'], value['input_delay']) != (1, 2))):
        raise ValueError('low prediction profile')
    if 'input_width' in value:
        # Explicit non-default input width; only the compared representative set is accepted.
        integer(value['input_width'], 1, max(WIDTHS), 'input width')
        if value['input_width'] not in WIDTHS:
            raise ValueError('input width outside the compared set')
    if 'layout' in value:
        # Explicit endpoint layout: machine m owns slots [sum(sizes[:m]), sum(sizes[:m+1])).
        # An omitted field stays one local slot per endpoint; machine-count and per-machine
        # row-shape rules live here so both engines and the shrinker share one grammar.
        # Element types are checked before the total, so a hostile element raises ValueError.
        sizes = value['layout']
        if type(sizes) is not list or not 2 <= len(sizes) <= value['players']:
            raise ValueError('layout machine inventory')
        if any(type(size) is not int or size < 1 for size in sizes) or sum(sizes) != value['players']:
            raise ValueError('layout slot inventory')
    # Per-machine construction delays: each endpoint starts its own slots on its own schedule,
    # exactly like pinned upstream's per-endpoint with_input_delay. The list owns one value
    # per machine; every element stays inside the compared band and every production bound.
    if 'delays' in value:
        profiles = value['delays']
        machines = len(slots_of(value))
        if type(profiles) is not list or len(profiles) != machines:
            raise ValueError('delay profile inventory')
        if any(type(delay) is not int or not 0 <= delay <= 2 for delay in profiles):
            raise ValueError('delay profile band')
    capacity = value.get('queue_capacity', 128)
    if 'queue_capacity' in value:
        # Explicit non-default queue profile; both adapters build their rings from it.
        integer(value['queue_capacity'], 2, 262, 'queue capacity')
        if value['queue_capacity'] < value['input_delay'] + value['max_prediction'] + 2:
            raise ValueError('queue capacity below the delayed-input lead')
    # The peer session refuses any agreed initial delay above its own unclamped bound.
    if value['input_delay'] > godot_max_delay(value['max_prediction'], value.get('queue_capacity', 128)):
        raise ValueError('input delay above the peer bound')
    if 'delays' in value:
        if max(value['delays']) > godot_max_delay(value['max_prediction'], capacity):
            raise ValueError('delay profile above the peer bound')
    if 'lifecycle' in value:
        lifecycle.settings(value['lifecycle'], len(slots_of(value)))
    # The bound stays a denial-of-service guard, not a corpus limit: the eight-peer
    # default-ring wrap flood needs 16324 measured operations (129 confirmed
    # boundaries at the full mesh's two packets per peer pair per round), so the
    # deliberate #379 raise admits it with margin while every smaller corpus keeps
    # its shape.
    if type(value['operations']) is not list or not 1 <= len(value['operations']) <= 20000:
        raise ValueError('operation inventory')
    previous = 0; stepped = set(); addressed = None
    for op in value['operations']:
        if type(op) is not dict or type(op.get('kind')) is not str:
            raise ValueError('operation kind')
        kind = op['kind']
        fields(op, {'step': 'kind peer now_us bytes', 'poll': 'kind peer now_us', 'deliver': 'kind packet now_us',
                    'delay': 'kind peer delay'}.get(kind, ''), 'operation')
        if kind == 'delay':
            # A delay change reuses the previous operation's clock; Godot's API takes no time.
            # Multi-local endpoints refuse runtime delay raises in production (UNSUPPORTED).
            integer(op['peer'], 0, value['players'] - 1, 'peer'); integer(op['delay'], 0, 1000, 'delay change')
            if low_window:
                raise ValueError('delay change under low prediction profile')
            if 'layout' in value:
                raise ValueError('delay change under explicit layout')
            if op['peer'] not in stepped:
                raise ValueError('delay change precedes first step')
            # Source time is shared and Godot's is per peer; they agree after a step/poll/delay on this peer.
            if addressed != op['peer']:
                raise ValueError('delay change must follow a step, poll or delay on its peer')
            if not comparable_delay(op['delay'], value['max_prediction'], value.get('queue_capacity', 128)):
                raise ValueError('delay change outside comparable profile')
            continue
        integer(op['now_us'], 0, 10000000, 'time')
        if op['now_us'] < previous:
            raise ValueError('protocol clock regressed')
        previous = op['now_us']
        if kind == 'deliver':
            integer(op['packet'], 0, 100000, 'packet')
        elif kind in {'step', 'poll'}:
            integer(op['peer'], 0, value['players'] - 1, 'peer')
            if kind == 'step':
                hex_bytes(op['bytes'], scenario_width(value), 'input'); stepped.add(op['peer'])
        else:
            raise ValueError('unknown kind')
        addressed = op.get('peer')
    return value


def packet(value, players, source, slots_by_machine=None, width=DEFAULT_WIDTH, *, wire=2):
    fields(value, 'id from to semantic' + (' raw' if source else '') + (' wire_bytes' if width == 64 else ''), 'packet')
    if width == 64:
        integer(value['wire_bytes'], 1, 65536, 'encoded packet bytes')
    integer(value['id'], 0, 100000, 'packet id')
    # Endpoints are machine addresses; an explicit layout has fewer machines than slots,
    # so the integer-valid-but-machine-invalid band must still raise ValueError.
    machines = len(slots_by_machine) if slots_by_machine is not None else players
    for key in ('from', 'to'):
        integer(value[key], 0, machines - 1, key)
    if value['from'] == value['to']:
        raise ValueError('self packet')
    # The sender's owned slot list sizes its flight rows; resolution stays behind the
    # from-bound check so every hostile packet still raises ValueError.
    slots = None if slots_by_machine is None else slots_by_machine[value['from']]
    body = value['semantic']
    if type(body) is not dict or type(body.get('kind')) is not str:
        raise ValueError('semantic packet')
    if body['kind'] in {'quality_report', 'quality_reply', 'checksum_report', 'keep_alive', 'goodbye'}:
        if source:
            _raw_header(value['raw'], wire)
        lifecycle.control(value, source, wire=wire)
        return
    fields(body, 'kind ack_frame' if body['kind'] == 'input_ack' else 'kind start_frame ack_frame statuses players frames', 'semantic body')
    integer(body['ack_frame'], -1, 10000, 'ack')
    if body['kind'] == 'input':
        integer(body['start_frame'], 0, 10000, 'start')
        if type(body['frames']) is not list or not 1 <= len(body['frames']) <= 128:
            raise ValueError('frames')
        # One flight row carries one width-sized input per slot the sender owns locally.
        for data in body['frames']:
            hex_bytes(data, width * (len(slots) if slots is not None else 1), 'frame input')
        if type(body['players']) is not list:
            raise ValueError('sender players')
        for slot in body['players']:
            integer(slot, 0, players - 1, 'sender slot')
        if body['players'] != (slots if slots is not None else [value['from']]):
            raise ValueError('sender players')
        if type(body['statuses']) is not list or len(body['statuses']) != players:
            raise ValueError('status inventory')
        for status in body['statuses']:
            fields(status, 'disconnected epoch last_frame', 'status')
            if type(status['disconnected']) is not bool or status['disconnected']:
                raise ValueError('disconnected outside scoped scenario')
            integer(status['epoch'], 0, 0, 'epoch')
            integer(status['last_frame'], -1, 10000, 'last frame')
    elif body['kind'] != 'input_ack':
        raise ValueError('unsupported packet')
    if source:
        raw = value['raw']; _raw_header(raw, wire)
        kind = 'Input' if body['kind'] == 'input' else 'InputAck'
        fields(raw['body'], kind, 'raw body')
        raw_body = raw['body'][kind]
        fields(raw_body, 'ack_frame start_frame peer_connect_status bytes' if kind == 'Input' else 'ack_frame', 'raw input')
        integer(raw_body['ack_frame'], -1, 10000, 'raw ack')
        if raw_body['ack_frame'] != body['ack_frame']:
            raise ValueError('raw semantic ack')
        if kind == 'Input':
            integer(raw_body['start_frame'], 0, 10000, 'raw start')
            if raw_body['start_frame'] != body['start_frame'] or raw_body['peer_connect_status'] != body['statuses']:
                raise ValueError('raw semantic fields')
            # Independently validate nested raw statuses before Python equality.
            alias = dict(value, semantic=dict(body, statuses=raw_body['peer_connect_status']))
            packet({k: v for k, v in alias.items() if k != 'raw'}, players, False, slots_by_machine, width)
            if type(raw_body['bytes']) is not list or not 1 <= len(raw_body['bytes']) <= 4096:
                raise ValueError('compressed bytes')
            for byte in raw_body['bytes']:
                integer(byte, 0, 255, 'compressed byte')


def require_state(actual, expected, index, diagnosis, context):
    if actual != expected:
        offset = next(i for i, (left, right) in enumerate(zip(actual, expected, strict=True)) if left != right)
        raise ValueError(f'operation {index}: {diagnosis} [detail: {context}, byte {offset}, expected {expected[offset]:02x}, actual {actual[offset]:02x}]')


def validate(value, scenario, source=False, *, source_revision=REVISION):
    validate_scenario(scenario)
    fields(value, 'format complete upstream_revision scenario records packets', 'p2p trace')
    integer(value['format'], 1, 1, 'trace format')
    expected_revision = source_revision if source else REVISION
    wire = wire_version(expected_revision)
    if value['complete'] is not True or value['upstream_revision'] != expected_revision:
        raise ValueError('incomplete/revision')
    validate_scenario(value['scenario'])
    if value['scenario'] != scenario:
        raise ValueError('embedded scenario mismatch')
    if type(value['records']) is not list or len(value['records']) != len(scenario['operations']):
        raise ValueError('record inventory')
    if type(value['packets']) is not list or len(value['packets']) > 100000:
        raise ValueError('packet inventory')
    layout_slots = slots_of(scenario); machines = len(layout_slots)
    owner = [machine for machine, slots in enumerate(layout_slots) for _ in slots]
    width = scenario_width(scenario)
    slot_starts = scenario_delays(scenario)
    # Layouts keep the upstream default interval unless a lifecycle profile overrides it.
    checksum_interval = scenario.get('lifecycle', {}).get('checksum_interval', 60 if 'layout' in scenario else 0)
    for index, outgoing in enumerate(value['packets']):
        packet(outgoing, scenario['players'], source, layout_slots, width, wire=wire)
        kind = outgoing['semantic']['kind']
        if ((kind == 'checksum_report' and checksum_interval == 0)
                or ('lifecycle' not in scenario and kind not in ('input', 'input_ack', 'checksum_report'))):
            raise ValueError('lifecycle packet outside explicit profile')
        if outgoing['id'] != index:
            raise ValueError('packet position')
    states = [initial_game_state(scenario['players'], 2) for _ in range(machines)]
    divergent = scenario.get('lifecycle', {}).get('divergent_peer', -1)
    if divergent >= 0:
        states[divergent] = states[divergent][:4] + (1).to_bytes(4, 'little') + states[divergent][8:]
    snapshots = [{} for _ in states]; samples = [{} for _ in range(scenario['players'])]; next_packet = 0
    delays = list(slot_starts); scheduled = [-1] * scenario['players']
    for index, record in enumerate(value['records']):
        fields(record, 'index peer frame_before frame_after confirmed_frame error requests events outgoing state'
               + ('' if source else ' extension_events') + (' metrics pre_state pre_confirmed' if 'lifecycle' in scenario else ''), 'record')
        integer(record['index'], index, index, 'record index')
        op = scenario['operations'][index]
        peer = op.get('peer')
        if op['kind'] == 'deliver':
            if op['packet'] >= next_packet:
                raise ValueError('delivery precedes observed packet')
            peer = value['packets'][op['packet']]['to']
        elif peer is not None:
            # Step and poll ops address one local slot; the driven session is the owning machine's.
            peer = owner[peer]
        integer(record['peer'], peer, peer, 'record peer')
        for key in ('frame_before', 'frame_after'):
            integer(record[key], 0, 10000, key)
        integer(record['confirmed_frame'], -1, 10000, 'confirmed frame')
        if record['frame_before'] != int.from_bytes(states[peer][:4], 'little'):
            raise ValueError('game/session before frame')
        if op['kind'] == 'step':
            # The op addresses one local slot; its scheduled sample lives on the slot's own
            # delay chain while the record's frames follow the owning machine's game.
            frame = record['frame_before'] + delays[op['peer']]
            samples[op['peer']].setdefault(frame, op['bytes']); scheduled[op['peer']] = max(scheduled[op['peer']], frame)
            if samples[op['peer']][frame] != op['bytes']:
                raise ValueError('changing stalled local sample')
        if op['kind'] == 'delay':
            allowed = set(DELAY_ERRORS) if source else set(DELAY_ERRORS.values())
            if record['error'] is not None and (type(record['error']) is not str or record['error'] not in allowed):
                raise ValueError(f'operation {index}: unrecognized delay error')
            error = DELAY_ERRORS[record['error']] if source and record['error'] is not None else record['error']
            if error != expected_delay_error(delays[peer], op['delay'], scenario['max_prediction'], scenario.get('queue_capacity', 128)):
                raise ValueError(f'operation {index}: delay change outcome')
            if record['requests'] or record['frame_before'] != record['frame_after']:
                raise ValueError(f'operation {index}: delay change advanced')
            if error is None:
                # Added frames repeat the latest scheduled sample; no earlier frame changes meaning.
                for frame in range(scheduled[peer] + 1, scheduled[peer] + 1 + op['delay'] - delays[peer]):
                    samples[peer][frame] = samples[peer][scheduled[peer]]
                scheduled[peer] += max(0, op['delay'] - delays[peer]); delays[peer] = op['delay']
        elif record['error'] is not None and (type(record['error']) is not str or record['error'] not in (
                {'PredictionThreshold', 'PREDICTION_STALL', 'DESYNC'}
                | (set(INPUT_ERRORS) if source else set(INPUT_ERRORS.values())))):
            raise ValueError('unrecognized error')
        if op['kind'] == 'step' and record['error'] in (set(INPUT_ERRORS) if source else set(INPUT_ERRORS.values())):
            # The partially-staged advance refused without requests, frames or publication.
            if record['requests'] or record['frame_before'] != record['frame_after']:
                raise ValueError(f'operation {index}: missing-input step advanced')
        if 'lifecycle' in scenario:
            observed = hex_bytes(record['pre_state'], 4 * (scenario['players'] + 3), 'pre state')
            integer(record['pre_confirmed'], -1, 10000, 'pre confirmed')
            require_state(observed, states[peer], index, 'lifecycle pre state', f"peer {peer} frame {record['frame_before']}")
            lifecycle.events(record['events'], machines)
            lifecycle.metrics(record['metrics'], peer, machines)
        elif type(record['events']) is not list or record['events']:
            raise ValueError('unmodeled event')
        if not source:
            if type(record['extension_events']) is not list:
                raise ValueError('extension event inventory')
            for event in record['extension_events']:
                if type(event) is not dict:
                    raise ValueError('extension event: invalid object')
                if event.get('kind') == 'disconnected' and event.get('reason') == 255:
                    fields(event, 'kind peer reason', 'terminal extension')
                    integer(event['peer'], 0, scenario['players'] - 1, 'terminal extension peer')
                    integer(event['reason'], 255, 255, 'terminal extension reason')
                    if (index != len(value['records']) - 1 or event['peer'] == peer
                            or not any(e['kind'] == 'desync_detected' for e in record['events'])):
                        raise ValueError('terminal extension outside final desync policy')
                    continue
                fields(event, 'kind start_frame frame_count peer', 'extension event')
                if event['kind'] != 'inputs_received' or op['kind'] != 'deliver':
                    raise ValueError('unmodeled extension event')
                integer(event['peer'], value['packets'][op['packet']]['from'], value['packets'][op['packet']]['from'], 'event peer')
                integer(event['start_frame'], 0, 10000, 'event start')
                integer(event['frame_count'], 1, 128, 'event frames')
        if type(record['requests']) is not list or len(record['requests']) > 260:
            raise ValueError('requests inventory')
        for request in record['requests']:
            fields(request, 'kind frame state_bytes checksum inputs', 'request')
            integer(request['frame'], 0, 10000, 'request frame')
            observed = hex_bytes(request['state_bytes'], 4 * (scenario['players'] + 3), 'request state')
            hex_bytes(request['checksum'], 16, 'checksum')
            if type(request['inputs']) is not list:
                raise ValueError('inputs')
            frame = request['frame']
            if request['kind'] == 'save':
                if request['inputs'] or frame != int.from_bytes(states[peer][:4], 'little'):
                    raise ValueError('save boundary')
                snapshots[peer][frame] = states[peer]
            elif request['kind'] == 'load':
                if request['inputs'] or frame not in snapshots[peer]:
                    raise ValueError('load boundary')
                states[peer] = snapshots[peer][frame]
            elif request['kind'] == 'advance':
                if frame != int.from_bytes(states[peer][:4], 'little') or len(request['inputs']) != scenario['players']:
                    raise ValueError('advance boundary')
                incoming = []
                for slot, entry in enumerate(request['inputs']):
                    fields(entry, 'player bytes status', 'slot')
                    integer(entry['player'], slot, slot, 'slot position'); hex_bytes(entry['bytes'], width, 'slot bytes')
                    if type(entry['status']) is not str or entry['status'] not in {'confirmed', 'predicted'}:
                        raise ValueError('input status')
                    if entry['status'] == 'confirmed':
                        # The confirmed prefix band follows each slot's own STARTING schedule:
                        # a runtime raise only moves where the slot's next sample lands, so
                        # rows already confirmed below the start stay checked against it.
                        expected = '00' * width if frame < slot_starts[slot] else samples[slot].get(frame)
                        if expected is None or expected != entry['bytes']:
                            raise ValueError(f'operation {index}: submitted confirmed prefix frame {frame} slot {slot}')
                    incoming.append(fold_input(entry['bytes']))
                states[peer] = advance_game_state(states[peer], incoming, 2)
            else:
                raise ValueError('request kind')
            require_state(observed, states[peer], index, 'canonical callback state', f"peer {peer} {request['kind']} frame {frame}")
            if request['checksum'] != checksum(observed):
                raise ValueError(f'operation {index}: request checksum')
        observed = hex_bytes(record['state'], 4 * (scenario['players'] + 3), 'state')
        require_state(observed, states[peer], index, 'canonical post-operation state', f"peer {peer} frame {record['frame_after']}")
        if record['frame_after'] != int.from_bytes(states[peer][:4], 'little'):
            raise ValueError('game/session after frame')
        if type(record['outgoing']) is not list:
            raise ValueError('outgoing inventory')
        for packet_id in record['outgoing']:
            integer(packet_id, next_packet, next_packet, 'outgoing id'); next_packet += 1
            if packet_id >= len(value['packets']):
                raise ValueError('outgoing packet inventory')
            if value['packets'][packet_id]['semantic']['kind'] == 'goodbye':
                if source or index != len(value['records']) - 1 or not any(e['kind'] in {'disconnected', 'desync_detected'} for e in record['events']):
                    raise ValueError('goodbye outside final terminal policy')
            if value['packets'][packet_id]['from'] != peer:
                raise ValueError('outgoing sender')
    if next_packet != len(value['packets']):
        raise ValueError('unconsumed packet')
    if not source and 'lifecycle' in scenario:
        lifecycle.terminal_notifications(value, scenario)
    return value


def _project_for_comparison(value, source=False):
    """Copy the projected fields and share unmodified observation data for comparison."""
    result = dict(value, packets=[dict(packet) for packet in value['packets']], records=[dict(record) for record in value['records']])
    for outgoing in result['packets']:
        outgoing.pop('raw', None)
        outgoing.pop('wire_bytes', None)
    first_successes = set()
    for record in result['records']:
        record.pop('extension_events', None)
        op_kind = result['scenario']['operations'][record['index']]['kind']
        if source and op_kind == 'delay' and record['error'] is not None:
            record['error'] = DELAY_ERRORS[record['error']]
        if source and op_kind == 'step' and record['error'] in INPUT_ERRORS:
            record['error'] = INPUT_ERRORS[record['error']]
        if (source and record['error'] is None
                and op_kind == 'step'
                and record['frame_before'] == record['frame_after']):
            record['error'] = 'PREDICTION_STALL'
        # Pinned upstream emits a duplicate identical initial SAVE callback.
        requests = record['requests']
        first_success = (source and record['peer'] not in first_successes
                         and result['scenario']['operations'][record['index']]['kind'] == 'step'
                         and record['error'] is None and record['frame_before'] == 0 and record['frame_after'] == 1)
        if first_success:
            first_successes.add(record['peer'])
            if (len(requests) >= 2 and requests[0]['kind'] == requests[1]['kind'] == 'save'
                    and requests[0]['frame'] == requests[1]['frame'] == 0 and requests[0] == requests[1]):
                record['requests'] = requests[1:]
    return result


def normalize(value, source=False):
    """Return an owned, editable projection."""
    return deepcopy(_project_for_comparison(value, source))


def compare(actual, expected, scenario, *, source_revision=REVISION):
    validate(expected, scenario, True, source_revision=source_revision); validate(actual, scenario)
    actual = _project_for_comparison(actual); expected = _project_for_comparison(expected, True)
    if 'lifecycle' in scenario:
        lifecycle.terminal_projection(actual, expected, scenario)
    for index, (left, right) in enumerate(zip(actual['records'], expected['records'])):
        for key in right:
            if left[key] != right[key]:
                raise ValueError(f'operation {index}: {key} mismatch')
    if actual['packets'] != expected['packets']:
        for index, (left, right) in enumerate(zip(actual['packets'], expected['packets'])):
            if left != right:
                raise ValueError(f'packet {index}: semantic mismatch {left} != {right}')
        raise ValueError('packet count mismatch')
