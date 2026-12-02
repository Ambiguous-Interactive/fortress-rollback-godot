#!/usr/bin/env python3
"""Compare matched healthy and physically congested native relay rooms."""
import argparse
import hashlib
from itertools import pairwise
import json
from pathlib import Path
import struct

from online_example_probe import expected_states

STAMP = ('sender', 'recipient', 'epoch', 'seq', 'envelope_bytes', 'envelope_sha256')
BUTTONS = (1, 2, 4, 8)
BACKPRESSURE = 9
MIN_HOLD_MS = 80
MIN_QUEUE_SAMPLE_SPAN_MS = 40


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
    return [{**event, 'order': order} for order, event in enumerate(sample['events']) if event['stage'] == stage]


def authored_rows(room):
    frames = room['compared_frames']
    slots = sorted(room['peers'], key=lambda peer: peer['slot'])
    require([peer['slot'] for peer in slots] == list(range(4)) and 40 <= frames <= 128, 'invalid confirmed history coverage')
    histories = [[0 if frame >= 12 and frame % 2 == 0 else BUTTONS[peer['index']] for frame in range(frames + 1)] for peer in slots]
    states = expected_states(histories, frames + 1)
    rows = dict(enumerate(zip(*histories, strict=True)))
    for peer in slots:
        for frame in range(frames):
            require(tuple(peer['rows'][str(frame)]) == rows[frame] and peer['snapshots'][str(frame + 1)] == states[frame + 1],
                    f'confirmed state differs from the original schedule at frame {frame}')
    return rows, states


def early_prefix(room, rows, states, count):
    require(count <= room['compared_frames'], 'physical correction exceeds confirmed history')
    for peer in room['peers']:
        early = {event['values'][0]: event['values'] for event in events(room, peer['index'], 'advance')}
        for frame in range(count):
            _, row, _, state = early[frame]
            require(tuple(json.loads(row)) == rows[frame] and state == states[frame + 1], f'physical recovery prefix differs at frame {frame}')


def caller_peak(caller, enqueue):
    publication = None
    accepted = 0
    peak = 0
    for event in sorted([*caller, *enqueue], key=lambda item: item['order']):
        if event['stage'] == 'enqueue':
            require(publication is not None, 'caller enqueue lacks a post-drain publication sample')
            if accepted == 0:
                require(event['values'][2] == publication[1], 'first enqueue differs from the caller queue head')
            accepted += event['values'][0] == 0
            continue
        phase, count, head = event['values']
        require(count >= 0 and bool(count) == bool(head), 'caller queue sample differs from its head')
        if phase == 'publish':
            require(publication is None, 'caller publication has no after-service sample')
            publication = (count, head)
            accepted = 0
            peak = max(peak, count)
        else:
            require(phase == 'after' and publication is not None and publication[0] - accepted == count,
                    'caller queue accounting differs before and after publication')
            publication = None
    require(publication is None, 'caller publication has no after-service sample')
    return peak


def ownership(room, socket, trigger):
    counts = []
    for page, uuid in enumerate(socket['uuids']):
        require(not events(room, page, 'unexpected_batch'), 'unexpected caller enqueue cardinality')
        enqueue, poll, caller = [events(room, page, stage) for stage in ('enqueue', 'poll', 'caller')]
        require(enqueue and poll and caller, 'sender ownership trace is empty')
        if uuid == trigger['sender']:
            original = one((e['values'] for e in enqueue if e['values'][3] == trigger['envelope']), 'original handoff is ambiguous')
            target = room['peers'][socket['uuids'].index(trigger['recipient'])]['uuid']
            identity = hashlib.sha256(target.encode('utf-8')).hexdigest()[:16]
            require(original[0] == 0 and original[1] == identity and original[2] == trigger['envelope'][114:] and original[4] > 0,
                    'original packet did not pass from caller to its addressed adapter queue')
        queue_refusals = 0
        for event in enqueue:
            code, _, _, _, packets, size = event['values']
            require(0 <= packets <= 128 and 0 <= size <= 1048576, 'adapter enqueue exceeded the original limit')
            queue_refusals += code != 0
        send_attempts = 0
        send_refusals = 0
        for event in poll:
            code, _, sent, buffered, packets, size, _, after_packets, after_size, _ = event['values']
            require(0 <= buffered <= 262144 and 0 <= sent <= 8 and 0 <= after_packets <= packets <= 128
                    and 0 <= after_size <= size <= 1048576, 'socket or poll exceeded the original limit')
            require(code in (0, BACKPRESSURE) and packets - sent == after_packets, 'adapter changes ownership without reporting a send')
            send_attempts += sent
            send_refusals += sent < min(packets, 8)
        require(not (queue_refusals or send_refusals), 'sender refusal requires an exact destination and retry receipt')
        counts.append({'uuid': uuid, 'caller_peak': caller_peak(caller, enqueue), 'adapter_peak': max(e['values'][4] for e in poll),
                       'adapter_bytes_peak': max(e['values'][5] for e in poll), 'socket_bytes_peak': max(e['values'][3] for e in poll),
                       'caller_attempts': len(enqueue), 'adapter_send_attempts': send_attempts,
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


def corrected_row(room, socket, trigger, message, originals, states):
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
    conn_id = payload[40:48]
    require(conn_id != '00000000', 'held native input lacks its running connection ID')
    # The native socket decodes at acceptance, appends to one FIFO and hands it to the protocol in order.
    # Require the old decode reference and the first arrival of each candidate input on that connection.
    earlier = [e['values'][1] for e in same_link if e['order'] < receipt['order'] and e['values'][1][40:48] == conn_id]
    earlier_rows = {row for wire in earlier for row in input_rows(wire, originals, sender_slot)}
    require(all((frame, originals[frame][sender_slot]) in earlier_rows for frame in range(trigger['first'])),
            'prior native inputs do not establish the held carrier decode reference')
    held_rows = input_rows(payload, originals, sender_slot)
    require(held_rows and all(frame in originals and original == originals[frame][sender_slot] for frame, original in held_rows),
            'held bytes do not decode to the original input batch')
    for frame, original in held_rows:
        if frame not in originals or original != originals[frame][sender_slot] or (frame, original) in earlier_rows:
            continue
        prior = next((e for e in reversed(advance) if e['order'] < receipt['order'] and e['values'][0] == frame), None)
        after = next((e for e in advance if e['order'] > receipt['order'] and e['values'][0] == frame), None)
        if not prior or not after:
            continue
        predicted = json.loads(prior['values'][1])[sender_slot]
        if json.loads(prior['values'][2])[sender_slot] != 2 or predicted == original or tuple(json.loads(after['values'][1])) != originals[frame] \
                or json.loads(after['values'][2])[sender_slot] != 1 or after['values'][3] != states[frame + 1]:
            continue
        load = next((e for e in reversed(loads) if receipt['order'] < e['order'] < after['order']), None)
        if load and load['values'][1] and load['values'][0] <= frame:
            newer = [input_rows(e['values'][1], originals, sender_slot) for e in same_link
                     if receipt['order'] < e['order'] < load['order'] and e['values'][1][40:48] == conn_id]
            if any((frame, original) in coverage and coverage[0][0] < trigger['first'] for coverage in newer):
                continue
            early_prefix(room, originals, states, max(24, frame + 1))
            return {'frame': frame, 'predicted': predicted, 'original': original, 'predicted_ms': prior['at'], 'native_ms': accepted,
                    'browser_message_to_native_ms': accepted - message['at_ms'],
                    'original_native_order': receipt['order'], 'load_order': load['order'], 'corrected_order': after['order'],
                    'later_fifo_copies_before_load': sum((frame, original) in rows for rows in newer),
                    'load_ms': load['at'], 'load_boundary': load['values'][0], 'corrected_ms': after['at'], 'synthetic_hold_ms': later_hold}
    raise ValueError('no corrective LOAD and confirmed ADVANCE from the held original')


def carrier(room, socket, trigger):
    require(digest_hex(trigger['envelope']) == trigger['envelope_sha256'], 'selected carrier changed its envelope')
    joined = {stamp(row): row for row in room['relayJoined']['rows']}
    receipt = joined[stamp(trigger)]
    require(receipt['kind'] == 2 and receipt['send'] is not None and len(receipt['ingress']) == len(receipt['write']) == len(receipt['native_accepted']) == 1,
            'selected original lacked a complete send, write and native receipt')
    received = room['relayReceive']
    original = one((row for row in received['rows'] if stamp(row) == stamp(trigger)), 'selected browser carrier identity is ambiguous')
    proxy = one(original['proxy'], 'selected proxy carrier identity is ambiguous')
    browser = one(original['message'], 'selected browser message identity is ambiguous')
    require(received['sockets'][proxy['socket']]['page_index'] == socket['selectedIndex'] and browser['decoded']
            and browser['carrier_sha256'] == proxy['carrier_sha256'] == trigger['carrier_sha256'], 'original traversed a different socket')
    _, native = native_event(room, socket, receipt)
    require(browser['at_ms'] <= native['at_ms'], 'native service precedes the exact browser message')
    return joined, proxy, browser, native


def native_event(room, socket, row):
    page = socket['uuids'].index(row['recipient'])
    trace = room['relayWire'][page]
    require(trace['local'] == row['recipient'], 'native observer has the wrong seated identity')
    accepted = one((e for e in trace['streams']['native']['input']['events'] if e['ordinal'] in row['native_accepted'] and stamp(e) == stamp(row)),
                   'original has no unique native acceptance')
    return page, accepted


def page_clock_bounds(room, page):
    received = room['relayReceive']
    lower = max(packet['inlet_ms'] - row['message'][0]['at_ms'] for row in received['rows']
                if len(row['proxy']) == len(row['message']) == 1 and row['message'][0]['decoded']
                for packet in row['proxy'] if received['sockets'][packet['socket']]['page_index'] == page
                and packet['carrier_sha256'] == row['message'][0]['carrier_sha256']) - 2
    # An exact browser message follows its proxy inlet. The controller receives the later page marker after its page timestamp.
    # Allow two milliseconds on either side for the Chromium page timer on the shared Linux monotonic clock.
    arm = room['postRelease'][page]['hold_armed']
    upper = arm['controller_ms'] - arm['page_ms'] + 2
    require(lower <= upper, 'browser and proxy clock bounds disagree')
    return lower, upper


def proxy_message_interval(room, page, proxy, message):
    lower, upper = page_clock_bounds(room, page)
    delta = message['at_ms'] - proxy['outlet_ms']
    return [lower + delta, upper + delta]


def healthy_link(room, socket, joined):
    target = socket['uuids'][socket['selectedIndex']]
    start, stop = socket['start'], socket['stop']
    third = (stop - start) / 3
    coverage = {}
    clocks = [page_clock_bounds(room, page) for page in range(4)]
    received = room['relayReceive']
    for row in received['rows']:
        complete = joined[stamp(row)]
        if (row['kind'] != 2 or target in (row['sender'], row['recipient']) or len(complete['native_accepted']) != 1
                or complete['send'] is None or len(complete['ingress']) != 1 or len(complete['write']) != 1
                or len(row['proxy']) != 1 or len(row['message']) != 1):
            continue
        proxy, message = row['proxy'][0], row['message'][0]
        if (proxy['outlet_ms'] is None or not start <= proxy['inlet_ms'] <= proxy['outlet_ms'] <= stop or not message['decoded']
                or proxy['carrier_sha256'] != message['carrier_sha256']):
            continue
        page, native = native_event(room, socket, complete)
        if received['sockets'][proxy['socket']]['page_index'] != page or message['at_ms'] > native['at_ms']:
            continue
        lower, upper = clocks[page]
        earliest = max(proxy['inlet_ms'], lower + native['at_ms'])
        latest = upper + native['at_ms']
        if native['at_ms'] >= room['postRelease'][page]['hold_armed']['page_ms'] or not earliest <= latest <= stop:
            continue
        key = (row['sender'], row['recipient'])
        coverage.setdefault(key, []).append((earliest, latest, row['envelope_sha256']))
    for (sender, recipient), observations in coverage.items():
        observations.sort()
        early = min(observations, key=lambda item: item[1])
        late = observations[-1]
        if early[1] <= start + (stop - start) / 2 and late[0] >= stop - third and late[0] - early[1] >= 30:
            timing_fields = ('native_at_least_ms', 'native_at_most_ms', 'envelope_sha256')
            gaps = [early[1] - start, stop - late[0], *(right[1] - left[0] for left, right in pairwise(observations))]
            return {'sender': sender, 'recipient': recipient, 'first': dict(zip(timing_fields, early, strict=True)), 'last': dict(zip(timing_fields, late, strict=True)),
                    'native_acceptances': len(observations), 'native_acceptance_gap_upper_bound_ms': max(gaps)}
    raise ValueError('no unaffected directed link serviced inputs across the physical hold')


def selected_samples(socket, selected):
    return [(sample['at_ms'], peer) for sample in socket['samples'] for peer in sample['sockets'] if peer['page'] == selected]


def queued_samples(samples):
    return [(at, peer) for at, peer in samples if peer['proxyKernel'] and peer['proxyKernel']['receive'] > 0 and peer['forwarding'] > 0 and peer['paused']]


def prove(room, socket, selected, history):
    trigger = socket['trigger']
    target = socket['uuids'][selected]
    require(trigger['recipient'] == target, 'selected recipient differs')
    require(socket['stop'] - socket['start'] >= MIN_HOLD_MS, 'no sustained proxy hold')
    connection = one((link for link in socket['connections'] if link['index'] == selected), 'no unique selected physical socket')
    samples = selected_samples(socket, selected)
    queued = queued_samples((at, peer) for at, peer in samples if socket['start'] <= at <= socket['stop'])
    require(len(queued) >= 2 and queued[-1][0] - queued[0][0] >= MIN_QUEUE_SAMPLE_SPAN_MS, 'missing sustained selected physical queue')
    require(any(at > socket['stop'] and peer['proxyKernel'] and peer['proxyKernel']['receive'] == 0 and not peer['forwarding']
                for at, peer in samples), 'selected physical queue did not drain')

    joined, proxy, browser, _ = carrier(room, socket, trigger)
    require(proxy['inlet_ms'] <= socket['start'] <= socket['stop'] <= proxy['outlet_ms'], 'original proxy write was outside the physical hold')
    healthy = healthy_link(room, socket, joined)

    server = room['relayServer']['streams']
    ingress, dequeue, write = (one((e for e in server[stage]['input']['events'] if stamp(e) == stamp(trigger)), f'no unique server {stage}')
                               for stage in ('ingress', 'dequeue', 'write'))
    require(ingress['at_ns'] <= dequeue['enqueued_at_ns'] <= dequeue['at_ns'] <= write['at_ns']
            and dequeue['actual_recipient'] == write['actual_recipient'] == target, 'server queue timing or socket recipient differs')
    return {'selected_uuid': target, 'proxy_tcp_ports': [connection['local'], connection['upstream']],
            'recipient_tcp_peak_bytes': max(peer['proxyKernel']['receive'] for _, peer in queued),
            'server_tcp_peak_bytes': max(peer['serverKernel']['send'] for _, peer in queued if peer['serverKernel']),
            'server_ingress_to_enqueue_us': (dequeue['enqueued_at_ns'] - ingress['at_ns']) / 1000,
            'server_queue_residence_us': (dequeue['at_ns'] - dequeue['enqueued_at_ns']) / 1000,
            'server_dequeue_to_write_us': (write['at_ns'] - dequeue['at_ns']) / 1000,
            'proxy_inlet_to_outlet_ms': proxy['outlet_ms'] - proxy['inlet_ms'], 'unaffected_link': healthy,
            'proxy_outlet_to_browser_ms_bounds': proxy_message_interval(room, selected, proxy, browser),
            'positive_tcp_sample_span_ms': queued[-1][0] - queued[0][0],
            'envelope_sha256': trigger['envelope_sha256'], 'carrier_sha256': trigger['carrier_sha256'],
            'ownership': ownership(room, socket, trigger), 'correction': corrected_row(room, socket, trigger, browser, *history)}


def healthy_transport(socket, inlet, outlet, held_peak):
    require(0 <= outlet - inlet < MIN_HOLD_MS, 'healthy carrier has comparable proxy residence')
    samples = [(at, peer) for at, peer in selected_samples(socket, socket['selectedIndex']) if peer['proxyKernel']]
    before = [at for at, _ in samples if inlet - MIN_HOLD_MS <= at <= inlet]
    after = [at for at, _ in samples if outlet <= at <= outlet + MIN_HOLD_MS]
    require(before and after, 'healthy carrier lacks nearby selected TCP queue samples')
    peak = max(peer['proxyKernel']['receive'] for _, peer in samples)
    require(peak < held_peak, 'healthy selected TCP queue reached the held peak')
    queued = queued_samples(samples)
    require(not queued or queued[-1][0] - queued[0][0] < MIN_QUEUE_SAMPLE_SPAN_MS, 'healthy selected TCP queue shows sustained buildup')
    return {'selected_tcp_peak_bytes': peak, 'preceding_tcp_sample_ms': before[-1], 'following_tcp_sample_ms': after[0]}


def matching_healthy_carrier(room, socket, sender_page, frame, rows, held_peak):
    selected = socket['selectedIndex']
    sender, recipient = socket['uuids'][sender_page], socket['uuids'][selected]
    sender_slot = room['peers'][sender_page]['slot']
    original = rows[frame][sender_slot]
    envelopes = {digest_hex(e['values'][3]): e['values'][3] for e in events(room, sender_page, 'enqueue')
                 if e['values'][0] == 0 and (frame, original) in input_rows(e['values'][2], rows, sender_slot)}
    candidates = [(received['message'][0]['at_ms'], received) for received in room['relayReceive']['rows']
                  if received['sender'] == sender and received['recipient'] == recipient and received['envelope_sha256'] in envelopes
                  and len(received['proxy']) == len(received['message']) == 1]
    require(candidates, 'healthy link lacks the original corrected input in matching seats')
    _, receipt = min(candidates, key=lambda candidate: candidate[0])
    trigger = {**receipt, 'envelope': envelopes[receipt['envelope_sha256']], 'carrier_sha256': receipt['proxy'][0]['carrier_sha256']}
    _, proxy, browser, native = carrier(room, socket, trigger)
    return trigger, {'sender_page': sender_page, 'recipient_page': selected, 'frame': frame, 'envelope_sha256': trigger['envelope_sha256'],
                     'carrier_sha256': proxy['carrier_sha256'], 'proxy_inlet_to_outlet_ms': proxy['outlet_ms'] - proxy['inlet_ms'],
                     'proxy_outlet_to_browser_ms_bounds': proxy_message_interval(room, selected, proxy, browser),
                     'browser_message_to_native_ms': native['at_ms'] - browser['at_ms'],
                     **healthy_transport(socket, proxy['inlet_ms'], proxy['outlet_ms'], held_peak)}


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
    wrong_socket = 'original traversed a different socket'
    rejects(healthy_room, healthy_socket, selected, healthy_rows, no_hold)
    rejects(held_room, held_socket, (selected + 1) % 4, held_rows, wrong_seat)
    proxy_sockets = [{**entry, 'page_index': (selected + 1) % 4 if entry['page_index'] == selected else entry['page_index']}
                     for entry in held_room['relayReceive']['sockets']]
    misbound = {**held_room, 'relayReceive': {**held_room['relayReceive'], 'sockets': proxy_sockets}}
    rejects(misbound, held_socket, selected, held_rows, wrong_socket)
    early_prefix(healthy_room, *healthy_rows, 24)
    sender_page = held_socket['uuids'].index(held_socket['trigger']['sender'])
    healthy_trigger, healthy_carrier = matching_healthy_carrier(
        healthy_room, healthy_socket, sender_page, observed['correction']['frame'], healthy_rows[0], observed['recipient_tcp_peak_bytes'])
    print(json.dumps({'engine': held['engine'], 'browser': held_room['browser_peers'][0]['version'], 'native_source': held['source_revision'],
                      'confirmed_frames': [healthy_room['compared_frames'], held_room['compared_frames']],
                      'controls': [no_hold, wrong_seat, wrong_socket], 'healthy_carrier': healthy_carrier,
                      'healthy_ownership': ownership(healthy_room, healthy_socket, healthy_trigger), **observed}, indent=2))


if __name__ == '__main__':
    main()
