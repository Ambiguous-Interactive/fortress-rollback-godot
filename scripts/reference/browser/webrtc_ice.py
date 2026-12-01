"""Check live selected ICE routes and keep an expiry-first observation unqualified."""
import hashlib
from ipaddress import IPv4Address
import re
import signal
import struct

from wire import VERSION, original_sample, validate_original_input

MODES = ('healthy', 'channel', 'cut')
DISCONNECT_TIMEOUT_US = 2_000_000


def require(condition, message):
    if not condition:
        raise ValueError(f'ICE witness: {message}')


def canonical_history(frames):
    history, values = [], [0, 0]
    for frame in range(frames):
        for slot in range(2):
            values[slot] = (values[slot] * 33 + original_sample(frame, slot)) & 0xffffffff
        history.append(struct.pack('<3I', frame + 1, *values).hex())
    return history


def predicted_state(prefix, own_slot):
    _, *values = struct.unpack('<3I', bytes.fromhex(prefix[-1]))
    for slot, value in enumerate(values):
        frame = 7 if slot == own_slot else 6
        values[slot] = (value * 33 + original_sample(frame, slot)) & 0xffffffff
    return struct.pack('<3I', 8, *values).hex()


def packets(rows, own, other, source_index):
    require(isinstance(rows, list) and len(rows) <= 128, 'invalid caller queue inventory')
    own_identity = hashlib.sha256(own.encode('ascii')).digest()[:8]
    other_identity = hashlib.sha256(other.encode('ascii')).digest()[:8]
    size = 0
    for row in rows:
        encoded = row.get('bytes')
        require(isinstance(encoded, str) and re.fullmatch(r'(?:[0-9a-f]{2}){44,1024}', encoded),
                'caller packet width exceeds the wire policy')
        wire = bytes.fromhex(encoded)
        require(row.get('to') == other_identity.hex() and wire[:6] == struct.pack('<4sH', b'FRGP', VERSION)
                and wire[7:40] == b'\0' + b'\2' * 16 + own_identity + struct.pack('<Q', source_index + 1)
                and int.from_bytes(wire[40:44], 'little') == len(wire) - 44, 'caller packet or destination differs')
        if wire[6] == 3:
            validate_original_input(wire, 2, own, sorted((own, other)).index(own), source_index, 40, (0, 8), 'ICE witness')
        size += len(wire)
    return size


def validate_outage(row, marks, source_index, uuids):
    terminal = marks['IceTerminal']
    original = canonical_history(7)
    require(terminal['sockets'] == [1] and row['terminal'] == terminal['row']
            and terminal['row']['reason'] == 23 and terminal['row']['current'] == 8
            and terminal['row']['cause'] == {'kind': 'disconnected', 'reason': 'timeout'}
            and terminal['row']['confirmed'] == 7 and terminal['row']['pending'] == 7
            and terminal['row']['state'] == marks['IcePending']['row']['state']
            and terminal['row']['prefix'] == original and row['before'] == original, 'terminal expiry or canonical prefix differs')
    value = terminal['row']
    last = value['last_recv_us']
    deadline = last + DISCONNECT_TIMEOUT_US
    require(0 <= last <= value['previous_poll_us'] <= deadline < value['transport_us'],
            'endpoint clock did not cross its strict disconnect deadline')
    queue = row['queue_peaks']
    require(all(type(queue[key]) is int and 0 <= queue[key] <= limit for key, limit in
                (('pending_packets', 128), ('pending_bytes', 1048576), ('received_packets', 1), ('received_bytes', 1024))),
            'direct queue exceeds its configured limit')
    refusal = marks.get('IceRefusal')
    require(row['first_refusal'] == (refusal['row'] if refusal else {})
            and (not refusal or marks['release']['us'] <= refusal['us'] <= terminal['us']
                 and refusal['sockets'] == [1]
                 and type(refusal['row']['transport_us']) is int and 0 <= refusal['row']['transport_us'] <= value['previous_poll_us']
                 and refusal['row']['operation'] in ('poll', 'enqueue') and refusal['row']['code'] in (2, 9)), 'invalid adapter refusal')
    own, other = uuids[source_index], uuids[1 - source_index]
    validate_enqueue_ownership(row, marks, lambda batch: packets(batch, own, other, source_index))


def validate_enqueue_ownership(row, marks, packet_size):
    count = row['enqueue_observations']
    require(type(count) is int and 0 <= count <= 128, 'enqueue observation count exceeds its limit')
    keys = [f'IceEnqueue{i}' for i in range(count)]
    require({key for key in marks if key.startswith('IceEnqueue')} == set(keys), 'incomplete enqueue observation sequence')
    retained = row['retained']
    require(packet_size(retained) == row['retained_bytes'] <= 1048576, 'incorrect caller byte accounting')
    first_refusal = marks.get('IceRefusal')
    first = marks[keys[0]] if keys else None
    if first_refusal and first_refusal['row']['operation'] == 'enqueue':
        require(first is not None and first['us'] <= first_refusal['us']
                and all(first['row'][key] == first_refusal['row'][key] for key in ('code', 'transport_us')),
                'enqueue refusal lacks its offered caller batch')
    elif first is not None:
        require(first_refusal is not None and first_refusal['us'] <= first['us'], 'enqueue preceded the first adapter refusal')
    pending, observed_bytes = [], 0
    previous = marks['release']['us']
    previous_transport = 0
    terminal = marks['IceTerminal']
    for key in keys:
        mark = marks[key]
        batch, code, transport = (mark['row'][field] for field in ('packets', 'code', 'transport_us'))
        require(previous <= mark['us'] <= terminal['us'] and mark['sockets'] == [1]
                and previous_transport <= transport <= terminal['row']['transport_us'], 'enqueue observation order differs')
        require(bool(batch) and batch[:len(pending)] == pending, 'refused caller batch lost or mutated')
        observed_bytes += packet_size(batch)
        require(observed_bytes <= 1048576, 'enqueue observation bytes exceed the receipt limit')
        if code == 0:
            require(bool(pending), 'retry acceptance has no refusal')
            pending = []
        else:
            require(code in (2, 9), 'invalid refused enqueue observation')
            pending = batch
        previous, previous_transport = mark['us'], transport
    require(retained == pending, 'unaccepted caller batch was lost')


def validate_timeline(mode, route, marks, events, index):
    action, release, terminal = (marks[k] for k in ('action', 'release', 'IceTerminal'))
    require(action['us'] <= release['us'] < terminal['us'] <= action['us'] + 20000000, 'outage exceeded the gameplay watchdog')
    selected = [event for event in events if event['connection_index'] == route['index'] and action['us'] <= event['us'] <= terminal['us']]
    require(all(event['trusted'] is True for event in selected), 'synthetic events cannot qualify ICE')
    failed = [event for event in selected if (event['kind'] == 'ice' and event['ice'] == 'failed')
              or (event['kind'] == 'transport' and event['transportIce'] == 'failed')]
    if mode == 'channel':
        closed = [event for event in selected if event.get('state') == 'closed']
        require(not failed and bool(closed) and closed[0]['id'] == 3 and closed[0]['ice'] in ('connected', 'completed')
                and ('channelClose' in marks) is (index == 0) and 'IceRefusal' in marks,
                'channel-only negative control differs from its expected boundary')
        return None
    require('channelClose' not in marks, 'direct channel closure cannot qualify a route cut')
    for event in failed:
        require(event['us'] >= release['us'] and event['sockets'] == [1], 'ICE failure did not follow the owned route cut')
    refusal = marks.get('IceRefusal')
    channel_states = [action, release, terminal] + selected + ([refusal] if refusal else [])
    ready_lost = min((row['us'] for row in channel_states if unreliable_unready(row)), default=None)
    connection_failed = next((event['us'] for event in selected
                              if event['kind'] == 'connection' and event['connection'] == 'failed' and event['sockets'] == [1]), None)
    outcome = 'session_expired_before_ice_failed'
    if failed:
        outcome = 'ice_failed_without_transport_boundary'
        if (ready_lost is not None and refusal and refusal['sockets'] == [1]
                and failed[0]['us'] <= ready_lost <= refusal['us'] < terminal['us']
                and unreliable_unready(refusal) and unreliable_unready(terminal)
                and (terminal['ice'] in ('failed', 'closed') or terminal.get('transportIce') in ('failed', 'closed'))):
            outcome = 'ice_failed'
    elif (connection_failed is not None and ready_lost is not None and refusal
          and connection_failed <= ready_lost <= refusal['us'] < terminal['us']
          and unreliable_unready(refusal) and terminal['ice'] == 'closed'):
        outcome = 'connection_failed_before_ice_failed'
    return {'peer': index, 'outcome': outcome,
            'ice_events_us_after_action': [{'state': event['ice'], 'us': event['us'] - action['us']} for event in selected if event['kind'] == 'ice'],
            'ice_transport_events_us_after_action': [{'state': event['transportIce'], 'us': event['us'] - action['us']}
                                                     for event in selected if event['kind'] == 'transport'],
            'connection_failed_us_after_action': connection_failed - action['us'] if connection_failed is not None else None,
            'terminal_us_after_action': terminal['us'] - action['us'], 'terminal_ice': terminal['ice'],
            'terminal_channels': terminal['channels'],
            'readiness_lost_us_after_action': ready_lost - action['us'] if ready_lost is not None else None,
            'refusal_us_after_action': marks['IceRefusal']['us'] - action['us'] if 'IceRefusal' in marks else None}


def unreliable_unready(observation):
    return any(channel['id'] == 3 and channel['state'] != 'open' for channel in observation.get('channels', []))


def qualification(boundaries):
    outcomes = {boundary['outcome'] for boundary in boundaries}
    require(bool(outcomes), 'missing cut boundaries')
    if outcomes == {'ice_failed'}:
        return 'ice_failed_during_rollback'
    return next(iter(outcomes)) if len(outcomes) == 1 else 'mixed_ice_outcomes'


def validate_ice_witness(result, turn_protocol):
    rooms = result['records']
    require(result['passed'] is True and result['errors'] == [] and [room['iceMode'] for room in rooms] == list(MODES),
            'expected independent healthy, channel-only and cut rooms')
    route_url, all_uuids, boundaries = None, set(), []
    for mode, room in zip(MODES, rooms):
        peers, routes = room['peers'], room['iceRoute']['routes']
        expected_exit = {'code': None, 'signal': signal.Signals(signal.SIGKILL).name} if mode == 'cut' else None
        require(room['players'] == len(peers) == len(routes) == 2 and room['iceRoute']['turnExit'] == expected_exit,
                'room or TURN exit differs')
        uuids = [peer['rtc']['ice']['marks']['IcePending']['row']['uuid'] for peer in peers]
        require(len(set(uuids)) == 2 and not all_uuids.intersection(uuids)
                and all(re.fullmatch(r'[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}', uuid) for uuid in uuids), 'room identities are not independent')
        all_uuids.update(uuids)
        for index, (peer, route) in enumerate(zip(peers, routes)):
            rtc, outcome = peer['rtc'], peer['result']
            ice = rtc['ice']
            marks, local, remote = ice['marks'], route['local'], route['remote']
            other = routes[1 - index]['local']
            route_url = route_url or local['url']
            match = re.fullmatch(r'turn:([0-9.]+):(\d{1,5})\?transport=(udp|tcp)', route_url)
            require(match is not None and 0 < int(match[2]) <= 65535 and str(IPv4Address(match[1])) == local['address']
                    and match[3] == local['relayProtocol'] == turn_protocol and local['url'] == route_url
                    and local['port'] != remote['port'] and route['state'] == 'succeeded'
                    and route['nominated'] is True and route['sent'] > 0 and route['received'] > 0
                    and route['ice'] in ('connected', 'completed') and route['connection'] == 'connected'
                    and all(c['candidateType'] == 'relay' and c['protocol'] == 'udp' and 0 < c['port'] <= 65535 for c in (local, remote))
                    and all(remote[k] == other[k] for k in ('address', 'port', 'usernameFragment')), 'selected pair did not use the owned route')
            require(ice['overflow'] is False and ice['channels'] == [{'id': i, 'connection_index': route['index']} for i in (1, 2, 3)]
                    and route['sockets'] == [1] and route['channels'] == [{'id': i, 'state': 'open'} for i in (1, 2, 3)],
                    'route has incomplete channel or signaling evidence')
            predicted, pending, action, release = (marks[k] for k in ('IcePredicted', 'IcePending', 'action', 'release'))
            require(predicted['us'] < pending['us'] <= route['us'] <= action['us'] <= release['us']
                    and all(row['sockets'] == [1] and row['channels'] == route['channels'] for row in (predicted, pending, action))
                    and action['us'] - pending['us'] < 1000000 and action['row'] == {'pair': route['id']},
                    'route interruption was not ordered after the pending correction')
            original = canonical_history(7)
            expected_prediction = predicted_state(original, sorted(uuids).index(uuids[index]))
            for mark, confirmed, correction in ((predicted, 6, -1), (pending, 7, 7)):
                row = mark['row']
                require(row['uuid'] == uuids[index] and row['current'] == 8 and row['confirmed'] == confirmed and row['pending'] == correction
                        and row['state'] == expected_prediction and row['prefix'] == original, 'predictive state or pending correction differs')
            require(outcome['passed'] is True and outcome['binary_receives'] == 0 and len(outcome['records']) == 1
                    and rtc['teardown']['channels'] == 3 and rtc['teardown']['connections'] == rtc['teardown']['connections_created'] >= 1
                    and rtc['teardown']['websockets'] == rtc['teardown']['websockets_created'] == 1, 'browser outcome or teardown incomplete')
            require([channel['id'] for channel in rtc['channels']] == [1, 2, 3]
                    and all(type(channel.get('maximumBuffered')) is int and 0 <= channel['maximumBuffered'] <= 262144
                            for channel in rtc['channels']), 'physical channel inventory or send backlog differs')
            row = outcome['records'][0]
            if mode == 'healthy':
                require(row['minimum_confirmed'] >= 38 and row['frames_submitted'] == 40 and row['rollback_loads'] >= 1
                        and row['canonical_comparisons'] == 38 and row['ice_confirmed'] == canonical_history(38),
                        'healthy route did not correct and confirm original inputs')
                continue
            validate_outage(row, marks, index, uuids)
            boundary = validate_timeline(mode, route, marks, ice['events'], index)
            if mode == 'cut':
                boundaries.append(boundary)
    result = qualification(boundaries)
    return {'passed': result == 'ice_failed_during_rollback', 'qualification': result, 'boundaries': boundaries}
