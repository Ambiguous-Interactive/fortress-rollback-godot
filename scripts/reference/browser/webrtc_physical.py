"""Verify the frozen seat, original traffic, physical queue and ownership evidence."""

from copy import deepcopy
import re
import struct

from browser.webrtc_asymmetric import _validate_completion
from wire import INPUT_HEADER, decode_relay_carrier, original_sample, validate_original_input

BASE = 8
LIMIT = 13
FRAMES = 40
UUID = r'[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}'
LABEL = 'physical legacy relay'
PROTOCOL_HEADER_BYTES = 44
RELAY_HEADER_BYTES = 57


def _originals(count):
    history = [struct.pack('<' + 'I' * (count + 1), 0, *([0] * count)).hex()]
    values = [0] * count
    for frame in range(FRAMES):
        values = [(33 * value + original_sample(frame, slot)) & 0xffffffff for slot, value in enumerate(values)]
        history.append(struct.pack('<' + 'I' * (count + 1), frame + 1, *values).hex())
    return history


def _packet(payload, uuids, index, session, *, during=True):
    slot = sorted(uuids).index(uuids[index])
    start = validate_original_input(payload, len(uuids), uuids[index], slot, index,
                                    FRAMES, (0, LIMIT if during else FRAMES), LABEL, session=session)
    return range(start, start + struct.unpack_from('<H', payload, 52)[0])


def _envelope(raw, uuids, sender, recipient, session):
    if (len(raw) < 57 or raw[:21] != b'FSR1\x01' + session or raw[21:37].hex() != uuids[sender].replace('-', '')
            or raw[37:53].hex() != uuids[recipient].replace('-', '') or int.from_bytes(raw[53:57], 'little') != len(raw) - 57):
        raise ValueError('physical legacy relay carrier differs from the frozen direction')
    return raw[57:]


def _queues(receipt, count, held):
    samples = receipt['samples']
    if len(samples) != 16 or samples[-1]['at_ms'] - samples[0]['at_ms'] < 285 or samples[0]['at_ms'] < receipt['selectedAt']:
        raise ValueError('physical legacy relay sustained socket samples missing')
    previous = receipt['selectedAt']
    ports_by_page = {}
    saw_waiting_kernel_bytes = False
    for sample in samples:
        sockets = sorted(sample['sockets'], key=lambda row: row['page'])
        if sample['at_ms'] < previous or [row['page'] for row in sockets] != list(range(count)):
            raise ValueError('physical legacy relay socket sample inventory changed')
        previous = sample['at_ms']
        if any(row['forwarding'] or row['paused'] for row in sockets[1:]):
            raise ValueError('physical legacy relay throttled the wrong recipient')
        for page, row in enumerate(sockets):
            ports = row['ports']
            if (len(ports) != 4 or any(type(value) is not int or not 0 < value < 65536 for value in ports)
                    or ports_by_page.setdefault(page, ports) != ports or row['closure'] != {'browser': False, 'upstream': False}):
                raise ValueError('physical legacy relay socket connection changed')
            for side in ('browser', 'proxy_browser', 'proxy_server', 'server'):
                queue = row[side]
                if (type(queue) is not dict or set(queue) != {'send', 'receive'}
                        or any(type(value) is not int or value < 0 for value in queue.values())):
                    raise ValueError('physical legacy relay kernel socket queues missing')
            if row['sender_paused']:
                raise ValueError('physical legacy relay downstream run held a sender socket')
            if page == 0 and held:
                if row['paused'] is not True or row['forwarding'] != len(bytes.fromhex(receipt['trigger']['chunk'])):
                    raise ValueError('physical legacy relay selected recipient socket was never throttled')
                saw_waiting_kernel_bytes |= row['proxy_server']['receive'] > 0 or row['readable'] > 0
            elif row['forwarding'] or row['paused']:
                raise ValueError('physical legacy relay control throttled the selected recipient')
    if held and not saw_waiting_kernel_bytes:
        raise ValueError('physical legacy relay selected socket accumulated no downstream traffic')
    if len({ports[0] for ports in ports_by_page.values()}) != count or len({ports[2] for ports in ports_by_page.values()}) != count:
        raise ValueError('physical legacy relay has ambiguous socket ownership')
    if sorted(receipt['connections'], key=lambda row: row['page']) != [
            {'page': index, 'browser': True, 'upstream': True} for index in range(count)]:
        raise ValueError('physical legacy relay proxy connection closure missing')


def _ownership(row, *, relay_seat, sender_trial=False):
    cursor = 0
    refusal = None
    retries = []
    sent_in_trial = 0
    held_refusal = False
    caller_transfer = False
    relay_delivery = False
    for segment in row['observed']:
        if segment['first'] != cursor + 1 or segment['last'] < segment['first']:
            raise ValueError('physical legacy relay ownership observation skipped a service turn')
        cursor = segment['last']
        sample = segment['sample']
        sent = sample['relay_sent']
        if sent and segment['first'] != cursor:
            raise ValueError('physical legacy relay grouped multiple sending turns')
        for key in ('caller_before', 'caller', 'inbox_before', 'coordinator', 'relay_out', 'relay_in'):
            packets, size = sample[key]
            header = PROTOCOL_HEADER_BYTES + (RELAY_HEADER_BYTES if key in ('inbox_before', 'relay_out', 'relay_in') else 0)
            if (type(packets) is not int or type(size) is not int or not 0 <= packets <= 128
                    or not packets * header <= size <= 1048576 or bool(packets) != bool(size)):
                raise ValueError('physical legacy relay exceeded owned queue limits')
        caller_before, caller_after, enqueue = sample['caller_before'], sample['caller'], sample['enqueue_code']
        if (enqueue not in (-1, 0, 9) or (enqueue == -1) != (caller_before[0] == 0)
                or caller_after != ([0, 0] if enqueue == 0 else caller_before)):
            raise ValueError('physical legacy relay caller ownership disagrees with enqueue disposition')
        caller_transfer |= enqueue == 0
        received = sample['relay_received']
        inbox_packets = sample['inbox_before'][0] - sample['relay_in'][0]
        inbox_bytes = sample['inbox_before'][1] - sample['relay_in'][1]
        if (not 0 <= received <= min(8, inbox_packets) or inbox_bytes < inbox_packets * (PROTOCOL_HEADER_BYTES + RELAY_HEADER_BYTES)
                or (inbox_packets == 0 and inbox_bytes != 0)):
            raise ValueError('physical legacy relay inbox ownership disagrees with receive disposition')
        relay_delivery |= received > 0
        if sample['code'] == 9 and sample['relay_code'] == 0 and sample['coordinator'][0] == 0:
            raise ValueError('physical legacy relay coordinator refusal lacks owned bytes')
        if (sample['socket_budget'] != 65534 or not 0 <= sample['buffered'] <= (96 * 65536 if sender_trial else 65534)
                or type(sent) is not int or not 0 <= sent <= 8 or sample['wire_overhead'] not in (0, 1)
                or bool(sample['relay_out'][0]) != bool(sample['head']) or sample['code'] not in (0, 9)
                or sample['relay_code'] not in (0, 9) or sample['period'] not in ('downstream', 'sender') or type(sample['released']) is not bool):
            raise ValueError('physical legacy relay sender queue or ownership evidence invalid')
        receive_blocked, send_blocked_at = sample['receive_blocked'], sample['send_blocked_at']
        if (type(receive_blocked) is not bool or (receive_blocked and not sample['relay_in'][0])
                or type(send_blocked_at) is not int or not -1 <= send_blocked_at <= 96 * 65536
                or (sample['relay_code'] == 9) != (receive_blocked or send_blocked_at >= 0)):
            raise ValueError('physical legacy relay backpressure cause is unexplained')
        observed = (sample['head'], sample['wire_overhead'])
        if refusal is not None:
            if sent:
                if sample['period'] != 'sender' or not sample['released']:
                    raise ValueError('physical legacy relay retried before release')
                retries.append((sent_in_trial, *refusal))
                refusal = None
            elif observed != refusal or not sample['relay_out'][0]:
                raise ValueError('physical legacy relay refused head changed without sending')
        if sample['period'] == 'sender':
            sent_in_trial += sent
        if send_blocked_at >= 0:
            if (not sender_trial or sample['period'] != 'sender' or not sample['head']
                    or sample['send_size'] != len(bytes.fromhex(sample['head'])) + sample['wire_overhead']
                    or send_blocked_at + sample['send_size'] <= sample['socket_budget']):
                raise ValueError('physical legacy relay refusal lacks measured sender pressure')
            held_refusal |= not sample['released']
            refusal = observed
    if not 0 < cursor == row['polls'] or len(row['observed']) > 512:
        raise ValueError('physical legacy relay ownership capture incomplete')
    if not caller_transfer or (relay_seat and not relay_delivery):
        raise ValueError('physical legacy relay lacks observed caller transfer or relay admission')
    if sender_trial and (not held_refusal or refusal is not None):
        raise ValueError('physical legacy relay never released the refused send')
    return retries, sent_in_trial


def _sender_trial(receipt, refused, sent, records, uuids, session):
    trial = receipt['senderTrial']
    fill, measured = trial['fill'], trial['observed']
    seat_ports = next(row['ports'] for row in receipt['samples'][0]['sockets'] if row['page'] == 1)
    if (trial['page'] != 1 or fill != {'before': 0, 'queued': 96 * 65536, 'messages': 96, 'width': 65536} or not 262144 < trial['queued'] <= fill['queued']
            or measured['ports'] != seat_ports or measured['sender_paused'] is not True or measured['paused'] or measured['forwarding']
            or measured['browser']['send'] + measured['proxy_browser']['receive'] + measured['sender_readable'] <= 0):
        raise ValueError('physical legacy relay sender-side socket did not accumulate measured traffic')
    attempts = records[1]['senderSends']
    if len(attempts) != sent or any(row['released'] is not True for row in attempts[refused[0][0]:]):
        raise ValueError('physical legacy relay retry bytes were missing or sent before release')
    received = (decode_relay_carrier(bytes.fromhex(wire))[1] for wire in records[0]['senderReceived'])
    original = False
    for ordinal, head, prefix_bytes in refused:
        if ordinal >= len(attempts) or attempts[ordinal] != {'wire': '00' * prefix_bytes + head, 'released': True}:
            raise ValueError('physical legacy relay retry bytes were missing or sent before release')
        payload = _envelope(bytes.fromhex(head), uuids, 1, 0, session)
        if payload.startswith(INPUT_HEADER):
            original |= bool(set(_packet(payload, uuids, 1, session, during=False)).intersection(range(BASE, LIMIT + 1)))
        if not any(envelope == head for envelope in received):
            raise ValueError('physical legacy relay retried bytes did not arrive at their frozen recipient')
    if not original:
        raise ValueError('physical legacy relay refused payload did not contain the original sample')


def _validate_room(room, count, held):
    receipt = room['physicalReceipt']
    uuids = receipt['uuids']
    peers = room['peers']
    if (room['players'] != count or len(peers) != count or len(uuids) != count or len(set(uuids)) != count
            or any(not re.fullmatch(UUID, uuid) for uuid in uuids) or receipt['held'] is not held
            or receipt['recipient'] != 0 or receipt['sender'] != 1):
        raise ValueError('physical legacy relay room or selected recipient differs')
    rows = [peer['result']['records'][0]['physical'] for peer in peers]
    history = _originals(count)
    identity = rows[0]['first']['identity']
    session = bytes.fromhex(identity['room_id'].replace('-', ''))
    if len(session) != 16 or session.hex() != identity['session'] or identity['roster'] != sorted(uuids):
        raise ValueError('physical legacy relay lacks the frozen room and slots')
    trial = held and count == 2
    retries = []
    sender_sent = 0
    for index, (peer, row) in enumerate(zip(peers, rows)):
        rtc = peer['rtc']
        transport = rtc['teardown']
        count_connections = count - 1 if count > 2 else 0
        if (peer['result']['passed'] is not True or len(peer['result']['records']) != 1 or rtc['captureError'] is not False
                or transport['channels'] != 3 * count_connections or transport['connections'] != transport['connections_created']
                or not count_connections <= transport['connections'] <= 2 * count_connections
                or transport['websockets'] != 1 or transport['websockets_created'] != 1):
            raise ValueError('physical legacy relay channel or browser connection closure missing')
        for boundary, name in ((BASE, 'first'), (LIMIT, 'held'), (LIMIT, 'recovered')):
            state = row[name]
            frozen = state['identity']
            if (state['current'] != boundary or state['slot'] != sorted(uuids).index(uuids[index])
                    or frozen != row['first']['identity'] or frozen != row['end_identity']
                    or any(frozen[key] != identity[key] for key in ('session', 'roster', 'room_id', 'generation'))):
                raise ValueError('physical legacy relay changed the frozen seat, lifetime or frame')
            if state['prefix'] != history[1:state['confirmed'] + 2]:
                raise ValueError('physical legacy relay changed the original confirmed prefix')
        before, waiting, recovery = (row[key] for key in ('first', 'held', 'recovered'))
        if (not BASE - 2 <= before['confirmed'] <= BASE - 1 or before['state'] != history[BASE]
                or not before['confirmed'] <= waiting['confirmed'] <= recovery['confirmed'] < LIMIT or recovery['confirmed'] <= before['confirmed']
                or recovery['state'] != history[LIMIT] or row['history'] != history[1:FRAMES - 1]
                or peer['result']['records'][0]['minimum_confirmed'] < FRAMES - 2):
            raise ValueError('physical legacy relay original canonical boundaries differ')
        if index == 0:
            callback = next((event for event in row['callbacks'] if event[:2] == ['advance', BASE]), None)
            sender_slot = sorted(uuids).index(uuids[1])
            if callback is None or callback[2][sender_slot] != [original_sample(BASE - 1, sender_slot), 2]:
                raise ValueError('physical legacy relay was armed without actual prediction')
            if held and (not before['confirmed'] <= waiting['confirmed'] <= BASE - 1
                         or recovery['confirmed'] < BASE or recovery['loads'] <= waiting['loads']):
                raise ValueError('physical legacy relay did not preserve the stalled prefix through correction')
        refused, sent = _ownership(row, relay_seat=index < 2, sender_trial=trial and index == 1)
        if refused:
            retries, sender_sent = refused, sent
        sender_after = row['sender_after']
        if trial:
            if (sender_after['current'] != LIMIT + 1 or sender_after['confirmed'] != LIMIT or sender_after['identity'] != row['end_identity']
                    or sender_after['state'] != history[LIMIT + 1] or sender_after['prefix'] != history[1:LIMIT + 2]):
                raise ValueError('physical legacy relay sender trial original prefix differs')
        elif sender_after:
            raise ValueError('physical legacy relay unexpected sender trial')
    _queues(receipt, count, held)
    trigger = receipt['trigger']
    carrier = bytes.fromhex(trigger['carrier'])
    sender, envelope, _, _ = decode_relay_carrier(carrier)
    if sender != uuids[1].replace('-', '') or envelope != trigger['envelope']:
        raise ValueError('physical legacy relay trigger names the wrong sender')
    _validate_completion(bytes.fromhex(trigger['chunk']), trigger, carrier, 0)
    frames = _packet(_envelope(bytes.fromhex(envelope), uuids, 1, 0, session), uuids, 1, session)
    records = [peer['rtc']['physicalRelay'] for peer in peers]
    if (BASE not in frames or sum(wire in (envelope, '00' + envelope) for wire in records[1]['sent']) < 1
            or records[0]['received'].count(trigger['carrier']) != 1):
        raise ValueError('physical legacy relay lacks the original browser send and recipient delivery')
    if held == (trigger['carrier'] in records[0]['beforeRelease']):
        raise ValueError('physical legacy relay trigger crossed the throttle at the wrong time')
    if trial:
        if not retries:
            raise ValueError('physical legacy relay is missing the refused sender bytes')
        _sender_trial(receipt, retries, sender_sent, records, uuids, session)
    elif receipt['senderTrial'] is not None:
        raise ValueError('physical legacy relay unexpected sender socket hold')
    if count > 2:
        _direct_pair(peers, uuids, session)


def _direct_pair(peers, uuids, session):
    channels = [[channel['input'] for channel in peers[page]['rtc']['channels'] if channel['id'] == 3] for page in (2, 3)]
    reciprocal = [(left, right) for left in channels[0] for right in channels[1]
                  if left['local'] and left['remote'] and left['local'] == right['remote'] and left['remote'] == right['local']]
    if len(reciprocal) != 1:
        raise ValueError('physical legacy relay lacks one reciprocal healthy direct channel')
    left, right = reciprocal[0]
    for source, send, recv in ((2, left, right), (3, right, left)):
        original = [bytes.fromhex(payload) for payload in set(send['sent']).intersection(recv['received'])]
        transported = {frame for payload in original if payload.startswith(INPUT_HEADER) for frame in _packet(payload, uuids, source, session)}
        if len(transported.intersection(range(BASE + 1, LIMIT))) < 2:
            raise ValueError('physical legacy relay healthy direct pair lost original in-hold traffic')


def validate_physical(result, held):
    rooms = result.get('records', [])
    if result.get('passed') is not True or [room.get('players') for room in rooms] != [2, 4, 8]:
        raise ValueError('physical legacy relay room matrix incomplete')
    for count, room in zip((2, 4, 8), rooms):
        _validate_room(room, count, held)
    if held:
        result['throttle_controls'] = _receipt_controls(rooms[0])
    return result


def _receipt_controls(room):
    receipt = room['physicalReceipt']
    # Keep the live captured bytes and original endpoint IDs in both negative controls.
    controls = {}
    for name, move in (('missing', False), ('wrong-recipient', True)):
        mutated = deepcopy(receipt)
        for sample in mutated['samples']:
            selected, other = sorted(sample['sockets'], key=lambda row: row['page'])
            if move:
                other['paused'], other['forwarding'] = selected['paused'], selected['forwarding']
            selected['paused'], selected['forwarding'] = False, 0
        try:
            _queues(mutated, 2, held=True)
        except ValueError as error:
            expected = 'throttled the wrong recipient' if move else 'selected recipient socket was never throttled'
            if expected not in str(error):
                raise
            controls[name] = str(error)
        else:
            raise ValueError('physical legacy relay accepted a false throttle receipt')
    observed = deepcopy(room['peers'][0]['result']['records'][0]['physical'])
    for segment in observed['observed']:
        for key in ('caller_before', 'caller', 'inbox_before', 'relay_in'):
            segment['sample'][key] = [0, 0]
    try:
        _ownership(observed, relay_seat=True)
    except ValueError as error:
        if 'ownership disagrees with' not in str(error):
            raise
        controls['zero-ownership'] = str(error)
    else:
        raise ValueError('physical legacy relay accepted a zeroed ownership receipt')
    truncated = deepcopy(room)
    row = truncated['peers'][0]['result']['records'][0]['physical']
    original = _originals(2)
    for boundary, confirmed in (('first', BASE - 2), ('held', BASE - 1), ('recovered', BASE - 1)):
        row[boundary]['confirmed'] = confirmed
        row[boundary]['prefix'] = original[1:confirmed + 2]
    try:
        _validate_room(truncated, 2, True)
    except ValueError as error:
        if 'did not preserve the stalled prefix through correction' not in str(error):
            raise
        controls['unconfirmed-recovery'] = str(error)
    else:
        raise ValueError('physical legacy relay accepted recovery without confirming the trigger frame')
    reframed = deepcopy(room)
    row = reframed['peers'][1]['result']['records'][0]['physical']
    ordinal, _, _ = _ownership(row, relay_seat=True, sender_trial=True)[0][0]
    wire = reframed['peers'][1]['rtc']['physicalRelay']['senderSends'][ordinal]
    wire['wire'] = wire['wire'][2:] if wire['wire'].startswith('00') else '00' + wire['wire']
    try:
        _validate_room(reframed, 2, True)
    except ValueError as error:
        if 'retry bytes were missing or sent before release' not in str(error):
            raise
        controls['changed-retry-framing'] = str(error)
    else:
        raise ValueError('physical legacy relay accepted altered retry framing')
    return controls
