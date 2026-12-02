#!/usr/bin/env python3
"""Compare matched healthy and physically congested native relay rooms."""
import argparse
import hashlib
import json
from pathlib import Path
import struct

from online_example_probe import expected_states

STAMP = ('sender', 'recipient', 'epoch', 'seq', 'envelope_bytes', 'envelope_sha256')
BUTTONS = (1, 2, 4, 8)
BACKPRESSURE = 9


def require(condition, message):
    if not condition:
        raise ValueError(message)


def one(items, message):
    rows = list(items)
    require(len(rows) == 1, message)
    return rows[0]


def stamp(event):
    return tuple(event[key] for key in STAMP)


def digest_hex(value):
    return hashlib.sha256(bytes.fromhex(value)).hexdigest()


def room_receipt(path, mode):
    receipt = json.loads(path.read_text(encoding='utf-8'))
    require(receipt['passed'] is True and receipt['cells'] == ['relay:4'], 'expected a passing four-seat room')
    room = one(receipt['results'], 'expected one room receipt')
    socket = room['physicalSocket']
    require(socket['mode'] == mode and room['route'] == 'relay' and room['players'] == 4, 'wrong physical relay control')
    require(socket['uuids'] == [peer['uuid'].replace('-', '') for peer in room['peers']]
            and len(set(socket['uuids'])) == 4 and {peer['session_id'] for peer in room['peers']} == {socket['room']}, 'room identities differ')
    require(len(socket['connections']) == 4 and all(link['upstream_closed'] and link['browser_closed'] for link in socket['connections']),
            'physical sockets did not close before cleanup')
    require(len(room['departureCommands']) == 4 and all(command['published']['state'] == 'offline' for command in room['departureCommands'])
            and all(peer['wire']['sockets'] == [3] and peer['wire']['rtc'] == [] for peer in room['after']), 'SDK room or route did not close')
    require(len(room['browser_peers']) == 4 and all(peer['name'] == 'chromium' for peer in room['browser_peers']), 'expected stock Chromium')
    return receipt, room, socket


def events(room, page, stage):
    sample = room['physicalRelay'][page]
    require(not sample['overflow'], 'physical service trace overflowed')
    return [event for event in sample['events'] if event['stage'] == stage]


def authored_rows(room):
    frames = room['compared_frames']
    slots = sorted(room['peers'], key=lambda peer: peer['slot'])
    require([peer['slot'] for peer in slots] == list(range(4)) and 40 <= frames <= 128, 'invalid confirmed history coverage')
    histories = [[0 if frame >= 12 and frame % 2 == 0 else BUTTONS[peer['index']] for frame in range(frames + 1)] for peer in slots]
    states = expected_states(histories, frames + 1)
    rows = dict(enumerate(zip(*histories)))
    for peer in slots:
        early = {event['values'][0]: event['values'] for event in events(room, peer['index'], 'advance')}
        for frame in range(frames):
            require(tuple(peer['rows'][str(frame)]) == rows[frame] and peer['snapshots'][str(frame + 1)] == states[frame + 1],
                    f'confirmed state differs from the original schedule at frame {frame}')
            if frame < 24:
                _, row, _, state = early[frame]
                require(tuple(json.loads(row)) == rows[frame] and state == states[frame + 1], f'physical recovery prefix differs at frame {frame}')
    return rows


def ownership(room, socket, trigger):
    counts = []
    for page, uuid in enumerate(socket['uuids']):
        require(not events(room, page, 'unexpected_batch'), 'unexpected caller enqueue cardinality')
        enqueue, poll, caller = [events(room, page, stage) for stage in ('enqueue', 'poll', 'caller')]
        require(enqueue and poll and caller, 'sender ownership trace is empty')
        if uuid == trigger['sender']:
            original = [e for e in enqueue if e['values'][3] == trigger['envelope']]
            require(original and all(e['values'][0] == 0 and e['values'][4] > 0 and e['values'][2] == trigger['envelope'][114:] for e in original),
                    'original packet did not pass from caller to adapter')
        queue_refusals = 0
        for index, event in enumerate(enqueue):
            code, recipient, payload, _, packets, size = event['values']
            require(0 <= packets <= 128 and 0 <= size <= 1048576, 'adapter enqueue exceeded the original limit')
            if code != 0:
                queue_refusals += 1
                retained = next((e for e in caller if e['at'] >= event['at'] and e['values'][0] == 'after'), None)
                retry = enqueue[index + 1] if index + 1 < len(enqueue) else None
                require(code == BACKPRESSURE and retained and retained['values'][2] == payload and retry and retry['values'][1:3] == [recipient, payload],
                        'caller refusal lost or changed its original packet')
        send_refusals = 0
        for index, event in enumerate(poll):
            code, _, sent, buffered, packets, size, _, after_packets, after_size, after = event['values']
            require(0 <= buffered <= 262144 and 0 <= sent <= 8 and 0 <= after_packets <= packets <= 128
                    and 0 <= after_size <= size <= 1048576, 'socket or poll exceeded the original limit')
            if code == BACKPRESSURE and sent < min(packets, 8):
                send_refusals += 1
                retry = poll[index + 1] if index + 1 < len(poll) else None
                require(after and retry and retry['values'][6] == after, 'adapter refusal lost or changed its original envelope')
            else:
                require(code in (0, BACKPRESSURE), 'adapter reported a nonrecoverable result')
        counts.append({'uuid': uuid, 'caller_peak': max(e['values'][1] for e in caller), 'adapter_peak': max(e['values'][4] for e in poll),
                       'adapter_bytes_peak': max(e['values'][5] for e in poll), 'socket_bytes_peak': max(e['values'][3] for e in poll),
                       'caller_refusals': queue_refusals, 'adapter_send_refusals': send_refusals})
    return counts


def input_rows(payload, originals, slot):
    wire = bytes.fromhex(payload)
    if len(wire) < 80 or wire[16:20] != b'\xf5\x52\x06\0' or struct.unpack_from('<I', wire, 24)[0] != 2:
        return []
    require(struct.unpack_from('<Q', wire, 28)[0] == 4, 'wire input has a different roster')
    start, _, length = struct.unpack_from('<iiQ', wire, 64)
    raw = wire[80:]
    require(len(raw) == length, 'wire input length differs')
    if start not in originals:
        return []
    decoded = bytearray()
    cursor = 0
    while cursor < len(raw):
        value = 0
        for shift in range(0, 28, 7):
            item = raw[cursor]
            cursor += 1
            value |= (item & 127) << shift
            if item < 128:
                break
        else:
            raise ValueError('unterminated input RLE header')
        repeat = value & 1
        size = value >> (2 if repeat else 1)
        require(0 < size <= 512 - len(decoded), 'input RLE exceeds history capacity')
        if repeat:
            decoded.extend([255 if value & 2 else 0] * size)
        else:
            require(cursor + size <= len(raw), 'truncated input RLE')
            decoded.extend(raw[cursor:cursor + size])
            cursor += size
    previous = originals[start - 1][slot] if start else 0
    return [(start + index, chunk ^ previous) for index, (chunk,) in enumerate(struct.iter_unpack('<I', decoded))]


def corrected_row(room, socket, trigger, message, originals):
    selected = socket['selectedIndex']
    sender_slot = room['peers'][socket['uuids'].index(trigger['sender'])]['slot']
    same_link = [e for e in events(room, selected, 'native') if e['values'][0].replace('-', '') == trigger['sender'] and e['values'][2] == 0]
    payload = trigger['envelope'][114:]
    receipt = one((e for e in same_link if e['values'][1] == payload), 'held original lacked exact native acceptance')
    accepted = receipt['at']
    later_hold = room['armed'][selected]['hold']['at_ms']
    require(message['at_ms'] <= accepted < later_hold and room['physicalRelay'][selected]['events'][-1]['at'] < later_hold,
            'physical acceptance overlaps the later synthetic hold')
    advance, loads = [events(room, selected, stage) for stage in ('advance', 'load')]
    earlier_rows = {row for e in same_link if e['at'] < accepted for row in input_rows(e['values'][1], originals, sender_slot)}
    for frame, original in input_rows(payload, originals, sender_slot):
        if frame not in originals or original != originals[frame][sender_slot] or (frame, original) in earlier_rows:
            continue
        prior = next((e for e in reversed(advance) if e['at'] < accepted and e['values'][0] == frame), None)
        after = next((e for e in advance if e['at'] >= accepted and e['values'][0] == frame), None)
        if not prior or not after:
            continue
        predicted = json.loads(prior['values'][1])[sender_slot]
        if json.loads(prior['values'][2])[sender_slot] != 2 or predicted == original or json.loads(after['values'][1])[sender_slot] != original \
                or json.loads(after['values'][2])[sender_slot] != 1:
            continue
        load = next((e for e in reversed(loads) if accepted <= e['at'] <= after['at']), None)
        if load and load['values'][1] and load['values'][0] <= frame:
            return {'frame': frame, 'predicted': predicted, 'original': original, 'predicted_ms': prior['at'], 'native_ms': accepted,
                    'load_ms': load['at'], 'load_boundary': load['values'][0], 'corrected_ms': after['at'], 'synthetic_hold_ms': later_hold}
    raise ValueError('no corrective LOAD and confirmed ADVANCE from the held original')


def prove(room, socket, selected, originals):
    trigger = socket['trigger']
    target = socket['uuids'][selected]
    require(trigger['recipient'] == target, 'selected recipient differs')
    require(socket['stop'] - socket['start'] >= 80, 'no sustained proxy hold')
    require(digest_hex(trigger['envelope']) == trigger['envelope_sha256'], 'selected carrier changed its envelope')
    connection = one((link for link in socket['connections'] if link['index'] == selected), 'no unique selected physical socket')
    samples = [(sample['at_ms'], peer) for sample in socket['samples'] for peer in sample['sockets'] if peer['page'] == selected]
    queued = [peer for at, peer in samples if socket['start'] <= at <= socket['stop'] and peer['proxyKernel']
              and peer['proxyKernel']['receive'] > 0 and peer['forwarding'] > 0 and peer['paused']]
    require(len(queued) >= 2, 'missing sustained selected physical queue')
    require(any(at > socket['stop'] and peer['proxyKernel'] and peer['proxyKernel']['receive'] == 0 and not peer['forwarding']
                for at, peer in samples), 'selected physical queue did not drain')

    joined = {stamp(row): row for row in room['relayJoined']['rows']}
    receipt = joined[stamp(trigger)]
    require(receipt['kind'] == 2 and receipt['send'] is not None and len(receipt['ingress']) == len(receipt['write']) == len(receipt['native_accepted']) == 1,
            'selected original lacked a complete send, write and native receipt')
    received = room['relayReceive']
    original = one((row for row in received['rows'] if stamp(row) == stamp(trigger)), 'selected browser carrier identity is ambiguous')
    proxy = one(original['proxy'], 'selected proxy carrier identity is ambiguous')
    browser = one(original['message'], 'selected browser message identity is ambiguous')
    require(proxy['inlet_ms'] <= socket['start'] <= socket['stop'] <= proxy['outlet_ms']
            and received['sockets'][proxy['socket']]['page_index'] == selected and browser['decoded']
            and browser['carrier_sha256'] == proxy['carrier_sha256'] == trigger['carrier_sha256'], 'held original did not traverse the selected socket')
    healthy = []
    for row in received['rows']:
        complete = joined[stamp(row)]
        if row['kind'] != 2 or target in (row['sender'], row['recipient']) or not complete['native_accepted'] or complete['send'] is None or not complete['write']:
            continue
        if any(packet['outlet_ms'] is not None and socket['start'] <= packet['inlet_ms'] <= packet['outlet_ms'] <= socket['stop']
               and socket['uuids'][received['sockets'][packet['socket']]['page_index']] == row['recipient'] for packet in row['proxy']):
            healthy.append(row)
    require(healthy, 'no independent healthy input traversed two other seated peers')

    server = room['relayServer']['streams']
    ingress, dequeue, write = (one((e for e in server[stage]['input']['events'] if stamp(e) == stamp(trigger)), f'no unique server {stage}')
                               for stage in ('ingress', 'dequeue', 'write'))
    require(ingress['at_ns'] <= dequeue['enqueued_at_ns'] <= dequeue['at_ns'] <= write['at_ns'] and write['actual_recipient'] == target,
            'server queue timing or write recipient differs')
    return {'selected_uuid': target, 'proxy_tcp_ports': [connection['local'], connection['upstream']],
            'recipient_tcp_peak_bytes': max(peer['proxyKernel']['receive'] for peer in queued),
            'server_tcp_peak_bytes': max(peer['serverKernel']['send'] for peer in queued if peer['serverKernel']),
            'server_ingress_to_enqueue_us': (dequeue['enqueued_at_ns'] - ingress['at_ns']) / 1000,
            'server_queue_residence_us': (dequeue['at_ns'] - dequeue['enqueued_at_ns']) / 1000,
            'server_dequeue_to_write_us': (write['at_ns'] - dequeue['at_ns']) / 1000,
            'proxy_inlet_to_outlet_ms': proxy['outlet_ms'] - proxy['inlet_ms'], 'healthy_input_count': len(healthy),
            'envelope_sha256': trigger['envelope_sha256'], 'carrier_sha256': trigger['carrier_sha256'],
            'ownership': ownership(room, socket, trigger), 'correction': corrected_row(room, socket, trigger, browser, originals)}


def rejects(room, socket, selected, rows, reason):
    try:
        prove(room, socket, selected, rows)
    except ValueError as failure:
        require(str(failure) == reason, f'control failed at a different boundary: {failure}')
    else:
        raise ValueError(f'control did not reject {reason}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('healthy', type=Path)
    parser.add_argument('held', type=Path)
    args = parser.parse_args()
    healthy, healthy_room, healthy_socket = room_receipt(args.healthy, 'healthy')
    held, held_room, held_socket = room_receipt(args.held, 'held')
    require(healthy['inputs'] == held['inputs'] and healthy['engine'] == held['engine'] and healthy['source_revision'] == held['source_revision'],
            'paired rooms do not share the same pinned inputs')
    require([peer['version'] for peer in healthy_room['browser_peers']] == [peer['version'] for peer in held_room['browser_peers']],
            'paired Chromium versions differ')
    for key, variable in [('staged', {'export_presets.cfg'}), ('export', {'export/index.pck', 'export/index.html'})]:
        require({name: value for name, value in healthy[key].items() if name not in variable}
                == {name: value for name, value in held[key].items() if name not in variable}, f'paired {key} inputs differ')
    selected = held_socket['selectedIndex']
    require(healthy_socket['selectedIndex'] == selected, 'paired fixture selected different seats')
    healthy_rows = authored_rows(healthy_room)
    held_rows = authored_rows(held_room)
    observed = prove(held_room, held_socket, selected, held_rows)
    no_hold, wrong_seat = 'no sustained proxy hold', 'selected recipient differs'
    rejects(healthy_room, healthy_socket, selected, healthy_rows, no_hold)
    rejects(held_room, held_socket, (selected + 1) % 4, held_rows, wrong_seat)
    print(json.dumps({'engine': held['engine'], 'browser': held_room['browser_peers'][0]['version'], 'native_source': held['source_revision'],
                      'confirmed_frames': [healthy_room['compared_frames'], held_room['compared_frames']], 'controls': [no_hold, wrong_seat],
                      'healthy_ownership': ownership(healthy_room, healthy_socket, healthy_socket['trigger']), **observed}, indent=2))


if __name__ == '__main__':
    main()
