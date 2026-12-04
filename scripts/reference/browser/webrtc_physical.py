"""Verify the frozen seat, original traffic, physical queue and ownership evidence."""

from copy import deepcopy
import re
import struct

from browser.webrtc_asymmetric import _validate_completion
from wire import INPUT_HEADER, decode_relay_carrier, original_sample, validate_original_input

BASE = 8
LIMIT = 13
SENDER_QUEUE_PACKETS = 2
SENDER_END = LIMIT + SENDER_QUEUE_PACKETS + 1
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


def _head(sample):
    head, overhead, size = (sample[key] for key in ('head', 'wire_overhead', 'send_size'))
    packets, queued = sample['relay_out']
    header = PROTOCOL_HEADER_BYTES + RELAY_HEADER_BYTES
    if (type(overhead) is not int or overhead not in (0, 1) or type(size) is not int
            or type(head) is not str or bool(head) != bool(packets)):
        raise ValueError('physical legacy relay head byte count disagrees with ownership')
    if packets:
        if (not 2 * header <= len(head) <= 2 * (1024 + RELAY_HEADER_BYTES) or len(head) % 2 or not re.fullmatch('[0-9a-f]+', head)
                or size != len(head) // 2 + overhead or queued < size + (packets - 1) * (header + overhead)
                or (packets == 1 and queued != size)):
            raise ValueError('physical legacy relay head byte count disagrees with ownership')
    elif size:
        raise ValueError('physical legacy relay head byte count disagrees with ownership')
    return head, overhead


def _ownership(row, *, relay_seat, sender_trial=False):
    cursor = 0
    refusal = None
    retries = []
    sender_sends = []
    period, released = "downstream", False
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
        for key in ('caller_before', 'offered', 'caller', 'inbox_before', 'coordinator', 'relay_out', 'relay_in'):
            packets, size = sample[key]
            header = PROTOCOL_HEADER_BYTES + (RELAY_HEADER_BYTES if key in ('inbox_before', 'relay_out', 'relay_in') else 0)
            if (type(packets) is not int or type(size) is not int or not 0 <= packets <= 128
                    or not packets * header <= size <= 1048576 or bool(packets) != bool(size)):
                raise ValueError('physical legacy relay exceeded owned queue limits')
        caller_before, caller_after, enqueue = sample['caller_before'], sample['caller'], sample['enqueue_code']
        offered = sample['offered']
        if (enqueue not in (-1, 0, 9) or (enqueue == -1) != (caller_before[0] == 0) or bool(offered[0]) != bool(caller_before[0])
                or any(value > before for value, before in zip(offered, caller_before))
                or caller_after != ([before - value for before, value in zip(caller_before, offered)] if enqueue == 0 else caller_before)):
            raise ValueError('physical legacy relay caller ownership disagrees with enqueue disposition')
        caller_transfer |= enqueue == 0
        received = sample['relay_received']
        inbox_packets = sample['inbox_before'][0] - sample['relay_in'][0]
        inbox_bytes = sample['inbox_before'][1] - sample['relay_in'][1]
        if (type(received) is not int or not 0 <= received <= min(8, inbox_packets) or inbox_bytes < inbox_packets * (PROTOCOL_HEADER_BYTES + RELAY_HEADER_BYTES)
                or (inbox_packets == 0 and inbox_bytes != 0)):
            raise ValueError('physical legacy relay inbox ownership disagrees with receive disposition')
        relay_delivery |= received > 0
        if sample['code'] == 9 and sample['relay_code'] == 0 and sample['coordinator'][0] == 0:
            raise ValueError('physical legacy relay coordinator refusal lacks owned bytes')
        if (type(sample['socket_budget']) is not int or sample['socket_budget'] != 65534
                or not 0 <= sample['buffered'] <= (96 * 65536 if sender_trial else 65534)
                or type(sent) is not int or not 0 <= sent <= 8 or sample['code'] not in (0, 9)
                or sample['relay_code'] not in (0, 9) or sample['period'] not in ('downstream', 'sender') or type(sample['released']) is not bool):
            raise ValueError('physical legacy relay sender queue or ownership evidence invalid')
        if ((period == 'sender' and sample['period'] != 'sender')
                or (period == sample['period'] and released and not sample['released'])
                or (period != sample['period'] and not released)):
            raise ValueError('physical legacy relay stage or release regressed')
        period, released = sample['period'], sample['released']
        receive_blocked, send_blocked_at = sample['receive_blocked'], sample['send_blocked_at']
        if (type(receive_blocked) is not bool or (receive_blocked and not sample['relay_in'][0])
                or (sample['relay_code'] == 9) != (receive_blocked or send_blocked_at is not None)):
            raise ValueError('physical legacy relay backpressure cause is unexplained')
        observed = _head(sample)
        if refusal is not None:
            if sent:
                if sample['period'] != 'sender' or not sample['released']:
                    raise ValueError('physical legacy relay retried before release')
                retries.append((len(sender_sends), *refusal))
                refusal = None
            elif observed != refusal or not sample['relay_out'][0]:
                raise ValueError('physical legacy relay refused head changed without sending')
        if period == 'sender':
            sender_sends.extend([(released, observed[1])] * sent)
        if send_blocked_at is not None:
            if (not sender_trial or period != 'sender' or not observed[0]
                    or type(send_blocked_at) is not int or not 0 <= send_blocked_at <= 96 * 65536
                    or send_blocked_at + sample['send_size'] <= sample['socket_budget']):
                raise ValueError('physical legacy relay refusal lacks measured sender pressure')
            held_refusal |= not released
            refusal = observed
    if not 0 < cursor == row['polls'] or len(row['observed']) > 512:
        raise ValueError('physical legacy relay ownership capture incomplete')
    if not caller_transfer or (relay_seat and not relay_delivery):
        raise ValueError('physical legacy relay lacks observed caller transfer or relay admission')
    if sender_trial and (not held_refusal or refusal is not None):
        raise ValueError('physical legacy relay never released the refused send')
    return retries, sender_sends


def _caller_retry(row, attempts, sends):
    sent = 0
    retained = []
    previous_queue = None
    refused = False
    refusals = 0
    partitioned = False
    for segment in row['observed']:
        sample = segment['sample']
        if sample['period'] != 'sender':
            continue
        batch = sample.get('sender_offer')
        queued_before = sample.get('sender_pending_before')
        if type(batch) is not list or queued_before is None:
            raise ValueError('physical relay caller batch bytes were not observed')
        packet_count, byte_count = sample['caller_before']
        offer = batch[:SENDER_QUEUE_PACKETS]
        code = sample['enqueue_code']
        accepted = len(offer) if code == 0 else 0
        sent_now = sample['relay_sent']
        queued_after = sample['relay_out'][0]
        if (type(queued_before) is not int or not 0 <= queued_before <= SENDER_QUEUE_PACKETS or len(batch) != packet_count
                or any(type(packet) is not str or not 88 <= len(packet) <= 2048
                       or len(packet) % 2 or not re.fullmatch('[0-9a-f]+', packet) for packet in batch)
                or sum(len(packet) // 2 for packet in batch) != byte_count
                or sample['offered'] != [len(offer), sum(len(packet) // 2 for packet in offer)]
                or (previous_queue is not None and queued_before != previous_queue)
                or not 0 <= queued_after <= SENDER_QUEUE_PACKETS or sent_now > SENDER_QUEUE_PACKETS
                or queued_before + accepted - sent_now != queued_after):
            raise ValueError('physical relay caller batch accounting differs')
        previous_queue = queued_after
        if retained and batch != retained:
            raise ValueError('physical relay caller batch changed before acceptance')
        if code == 9:
            if queued_before + len(offer) <= SENDER_QUEUE_PACKETS:
                raise ValueError('physical relay caller refusal did not hit the packet limit')
            refused = True
            if not sample['released'] and sample['send_blocked_at'] is not None:
                refusals += segment['last'] - segment['first'] + 1
        elif accepted:
            first = sent + queued_before
            transfers = attempts[first:first + accepted]
            if ((refused and not sample['released']) or len(transfers) != accepted
                    or any(attempt['wire'][2 * (RELAY_HEADER_BYTES + sends[first + offset][1]):] != packet
                           for offset, (attempt, packet) in enumerate(zip(transfers, offer)))):
                raise ValueError('physical relay caller retry changed bytes or send order')
            partitioned |= accepted < packet_count
            refused = False
        retained = batch[accepted:]
        sent += sent_now
    if not refusals or retained:
        raise ValueError('physical relay caller was not refused by the socket-blocked queue and then drained')
    if not partitioned:
        raise ValueError('physical relay caller never retained a suffix after a partial transfer')


def _sender_trial(receipt, refused, sends, records, uuids, session, sender_row):
    trial = receipt['senderTrial']
    fill, measured = trial['fill'], trial['observed']
    seat_ports = next(row['ports'] for row in receipt['samples'][0]['sockets'] if row['page'] == 1)
    if (trial['page'] != 1 or fill != {'before': 0, 'queued': 96 * 65536, 'messages': 96, 'width': 65536} or not 262144 < trial['queued'] <= fill['queued']
            or measured['ports'] != seat_ports or measured['sender_paused'] is not True or measured['paused'] or measured['forwarding']
            or measured['browser']['send'] + measured['proxy_browser']['receive'] + measured['sender_readable'] <= 0):
        raise ValueError('physical legacy relay sender-side socket did not accumulate measured traffic')
    attempts = records[1]['senderSends']
    original = False
    for ordinal, head, prefix_bytes in refused:
        if ordinal >= len(attempts) or attempts[ordinal] != {'wire': '00' * prefix_bytes + head, 'released': True}:
            raise ValueError('physical legacy relay retry bytes were missing or sent before release')
        payload = _envelope(bytes.fromhex(head), uuids, 1, 0, session)
        if payload.startswith(INPUT_HEADER):
            original |= bool(set(_packet(payload, uuids, 1, session, during=False)).intersection(range(LIMIT, SENDER_END)))
    if not original:
        raise ValueError('physical legacy relay refused payload did not contain the original sample')
    _sender_deliveries(attempts, sends, records[0]['senderReceived'], uuids, session)
    _caller_retry(sender_row, attempts, sends)


def _sender_deliveries(attempts, sends, received, uuids, session):
    if len(attempts) != len(sends):
        raise ValueError('physical legacy relay retry bytes were missing or sent before release')
    if len(received) < len(sends):
        raise ValueError('physical legacy relay accepted sends lack ordered recipient deliveries')
    previous_epoch = None
    previous_sequence = 0
    for attempt, (released, overhead), wire in zip(attempts, sends, received):
        if attempt['released'] is not released or not attempt['wire'].startswith('00' * overhead):
            raise ValueError('physical legacy relay retry bytes were missing or sent before release')
        sender, envelope, epoch, sequence = decode_relay_carrier(bytes.fromhex(wire))
        if (sender != uuids[1].replace('-', '') or envelope != attempt['wire'][2 * overhead:]
                or (previous_epoch is not None and epoch != previous_epoch) or sequence <= previous_sequence):
            raise ValueError('physical legacy relay accepted sends lack ordered recipient deliveries')
        _envelope(bytes.fromhex(envelope), uuids, 1, 0, session)
        previous_epoch, previous_sequence = epoch, sequence


def _validate_room(room, count, held, *, relay_only=False):
    relay_only = relay_only or count == 2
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
    sender_sends = []
    for index, (peer, row) in enumerate(zip(peers, rows)):
        rtc = peer['rtc']
        transport = rtc['teardown']
        count_connections = 0 if relay_only else count - 1
        if relay_only and (transport['connections_created'] or rtc['channels']):
            raise ValueError('physical legacy relay-only room created WebRTC resources')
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
        refused, sends = _ownership(row, relay_seat=relay_only or index < 2, sender_trial=trial and index == 1)
        if relay_only and any(sample['routes'] or sample['coordinator'] != [0, 0]
                              for sample in (segment['sample'] for segment in row['observed'])):
            raise ValueError('physical legacy relay-only room used fallback ownership')
        if not relay_only and index < 2 and row['observed'][0]['sample']['routes'] != [uuids[1 - index]]:
            raise ValueError('physical legacy relay pair was not on reciprocal relay routes at the first service turn')
        if refused:
            retries, sender_sends = refused, sends
        sender_after = row['sender_after']
        if trial:
            if (sender_after['current'] != SENDER_END or sender_after['confirmed'] != SENDER_END - 1 or sender_after['identity'] != row['end_identity']
                    or sender_after['state'] != history[SENDER_END] or sender_after['prefix'] != history[1:SENDER_END + 1]):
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
        _sender_trial(receipt, retries, sender_sends, records, uuids, session, rows[1])
    elif receipt['senderTrial'] is not None:
        raise ValueError('physical legacy relay unexpected sender socket hold')
    if count > 2:
        if relay_only:
            _relay_pair(records, uuids, session)
        else:
            _direct_pair(peers, uuids, session)


def _relay_pair(records, uuids, session):
    # Trusted browser deliveries must be addressed to the two unthrottled seats.
    # The exact outgoing envelope must also appear on the claimed sender's socket.
    for source, target in ((2, 3), (3, 2)):
        outbound = set(records[source]['sent'])
        transported = set()
        for wire in records[target]['liveReceived']:
            sender, envelope, _, _ = decode_relay_carrier(bytes.fromhex(wire))
            raw = bytes.fromhex(envelope)
            if (sender != uuids[source].replace('-', '') or raw[37:53].hex() != uuids[target].replace('-', '')
                    or not raw[RELAY_HEADER_BYTES:].startswith(INPUT_HEADER)):
                continue
            if envelope in outbound or '00' + envelope in outbound:
                transported.update(_packet(_envelope(raw, uuids, source, target, session), uuids, source, session))
        if len(transported.intersection(range(BASE + 1, LIMIT))) < 2:
            raise ValueError('physical legacy relay healthy relay pair lost original in-hold traffic')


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


def validate_physical(result, held, *, relay_only=False):
    rooms = result.get('records', [])
    if result.get('passed') is not True or [room.get('players') for room in rooms] != [2, 4, 8]:
        raise ValueError('physical legacy relay room matrix incomplete')
    for count, room in zip((2, 4, 8), rooms):
        _validate_room(room, count, held, relay_only=relay_only)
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
        for key in ('caller_before', 'offered', 'caller', 'inbox_before', 'relay_in'):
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
    sender = room['peers'][1]['rtc']['physicalRelay']['senderSends']
    for control, expected in (('changed-caller-bytes', 'caller batch changed before acceptance'),
                              ('changed-partition-suffix', 'caller retry changed bytes or send order')):
        changed = deepcopy(room['peers'][1]['result']['records'][0]['physical'])
        sender_samples = [segment['sample'] for segment in changed['observed'] if segment['sample']['period'] == 'sender']
        if control == 'changed-caller-bytes':
            refused = next(sample for sample in sender_samples if sample['enqueue_code'] == 9)
            original = refused['sender_offer'][0]
            refused['sender_offer'][0] = ('1' if original[0] == '0' else '0') + original[1:]
        else:
            partial = next(sample for sample in sender_samples if sample['enqueue_code'] == 0 and sample['caller'][0])
            original = partial['sender_offer'][partial['offered'][0]]
            replacement = ('1' if original[0] == '0' else '0') + original[1:]
            for sample in sender_samples:
                sample['sender_offer'] = [replacement if packet == original else packet for packet in sample['sender_offer']]
        _, sends = _ownership(changed, relay_seat=True, sender_trial=True)
        try:
            _caller_retry(changed, sender, sends)
        except ValueError as error:
            if expected not in str(error):
                raise
            controls[control] = str(error)
        else:
            raise ValueError(f'physical relay accepted the {control} receipt')
    return controls
