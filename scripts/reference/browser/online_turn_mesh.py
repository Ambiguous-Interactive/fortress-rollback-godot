"""Qualify a physical TURN cut in the playable Web export."""

from copy import deepcopy
import hashlib
import json

from browser.webrtc_runner import run_browser
from online_example_probe import (MAX_OBSERVED_FRAMES, expected_states, snapshot_retained, validate_held_input,
                                  validate_observed_snapshots)
from wire import decode_relay_carrier

MODES = ('healthy', 'cut', 'watch-disabled')
TURN_EXIT = {'code': None, 'signal': 'SIGKILL'}
HEALTHY_CHANNELS = [[1, 'open'], [2, 'open'], [3, 'open']]
QUEUE_CAP = 128
PROTOCOL_FAILED_REASON = 23


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def validate_live_browser(row, uuids, peer_key):
    require(row['sockets'] == [1] and set(row[peer_key]) == uuids, 'original signaling socket or browser pair missing')
    for pair in row[peer_key].values():
        require(pair['connection'] == 'connected' and pair['ice'] in ('connected', 'completed')
                and pair['transport_ice'] in ('connected', 'completed') and pair['channels'] == HEALTHY_CHANNELS,
                'original browser route or data channels closed')


def validate_identity(current, original):
    keys = ('room', 'room_id', 'session_id', 'uuid', 'game_lifetime', 'slot', 'epoch_us')
    require(all(current[key] == original[key] for key in keys) and all(original[key] for key in keys if key != 'slot'),
            'rollback identity changed')
    require(all(current['mesh_observation'][key] == original['mesh_observation'][key] for key in ('route', 'generation', 'revision')),
            'mesh plan changed')


def repair_checkpoint(missing):
    for frame in range(max(missing + 1, 0), MAX_OBSERVED_FRAMES):
        if snapshot_retained(frame):
            return frame
    return None


def validate_packet(wire, donor, frame=None, *, peer_histories=None, receiver=None):
    first, count = validate_held_input(
        wire, donor, donor, minimum_inputs=8, players=4, max_frames=MAX_OBSERVED_FRAMES,
        peer_histories=peer_histories, receiver=receiver,
    )
    require(frame is None or first <= frame < first + count, 'packet omits the missing original frame')
    return first + count - 1


def validate_repair(after, donor, release, pending, *, peer_histories=None, receiver=None):
    frame = pending['frame']
    sample = after[0]
    carrier = sample.get('relay_repair', {})
    require(not sample.get('direct_repair') and carrier.get('us', -1) > release['us'], 'missing post-cut relay-only repair')
    raw = bytes.fromhex(carrier['carrier'])
    require(raw[:1] == bytes([1]), 'repair carrier was not private and addressed')
    sender, envelope, _, _ = decode_relay_carrier(raw)
    source = donor['uuid'].replace('-', '')
    header = '4653523101' + sample['session_id'] + source + sample['uuid'].replace('-', '')
    require(sender == source and envelope[:106] == header, 'repair carrier was not private and addressed')
    wire = envelope[114:]
    validate_packet(wire, donor, frame, peer_histories=peer_histories, receiver=receiver)
    require(wire[64:80] == pending['wire'][64:80], 'repair packet changed the donor connection identity')
    repair = sample['turn_repair']
    require(repair.get('accepted') is True and repair['slot'] == donor['slot'] and repair['frame'] == frame and repair['wire'] == wire
            and repair['input'] == f"{donor['inputs'][frame]:02x}", 'accepted repair bytes differ from the addressed carrier')


def validate_room(result, mode):
    require(result['passed'] is True and result['mode'] == mode and result['errors'] == [], 'incomplete browser run')
    require(result['listener_exit'] == TURN_EXIT and result['turn']['exit'] == (None if mode == 'healthy' else TURN_EXIT),
            'missing physical TURN process exit')
    before, release, after = (result[name] for name in ('before', 'release', 'after'))
    require(all(len(rows) == 4 for rows in (before, release, after, result['teardown'], result['routes'], result['frontiers'])),
            'missing browser seat')
    roster = {peer['uuid'] for peer in before}
    owners = {peer['slot']: peer for peer in after}
    before_map = {peer['slot']: peer for peer in before}
    require(len(roster) == 4 and set(owners) == set(range(4)) and set(before_map) == set(range(4))
            and all(before_map[slot]['uuid'] == owners[slot]['uuid'] for slot in range(4))
            and len({row['session_id'] for row in before}) == 1
            and len({row['room_id'] for row in before}) == 1, 'four-seat room or session roster differs')
    original = [owners[slot].get('inputs') for slot in range(4)]
    require(all(isinstance(rows, list) and 1 <= len(rows) <= MAX_OBSERVED_FRAMES
                and all(type(value) is int and 0 <= value <= 15 for value in rows) for rows in original),
            'online TURN input history is invalid')
    common = min(map(len, original))
    expected = expected_states(original, common)
    for mapping in (before_map, owners):
        for slot, peer in mapping.items():
            inputs = peer.get('inputs')
            tail = owners[slot]['inputs']
            confirmed = peer.get('confirmed')
            require(isinstance(inputs, list) and len(inputs) <= MAX_OBSERVED_FRAMES
                    and inputs == tail[:len(inputs)] and type(confirmed) is int and -1 <= confirmed < len(inputs)
                    and confirmed < common, 'online TURN stage history does not cover its frontier')
    require(all(len(before_map[slot]['inputs']) <= len(owners[slot]['inputs']) for slot in range(4)),
            'online TURN stage history does not cover its frontier')
    before_histories = {slot: before_map[slot]['inputs'] for slot in range(4)}
    after_histories = {slot: owners[slot]['inputs'] for slot in range(4)}
    pending = result['pending']
    missing = pending['frame']
    donor = after[1]
    require(before[0]['confirmed'] <= pending['confirmed'] < missing <= pending['predicted']
            and pending['received'] < missing and missing >= 8 and donor['inputs'][missing - 1:missing + 1] == [0, 4]
            and pending['boundary'] != expected[missing + 1] and pending['held'] > 0
            and pending['held_us'] <= pending['us'] < release[0]['us'] < pending['held_us'] + 1200000,
            'correction was not pending when the TURN action began')
    validate_packet(pending['wire'], donor, missing, peer_histories=after_histories, receiver=after[0]['slot'])

    comparisons = 0
    for index, (start, action, end, teardown) in enumerate(zip(before, release, after, result['teardown'], strict=True)):
        uuids = roster - {start['uuid']}
        terminal = end.get('terminal_browser')
        validate_identity(terminal['identity'] if mode == 'watch-disabled' and terminal else end, start)
        for sample in (start, end):
            require(sample['turn_watch_us'] == (0 if mode == 'watch-disabled' else 1200000)
                    and sample['turn_disconnect_us'] == 4000000
                    and sample['mesh_setup'] == {'game_slots': 4, 'configured_poll_packets': 256, 'socket_poll_packets': 256},
                    'production mesh setup or rollback deadlines changed')
            peaks = sample['mesh_observation']['sampled_queue_peaks']
            require(set(peaks) == {'relay_received', 'relay_pending', 'direct_pending', 'coordinator_pending'}
                    and all(type(value) is int and 0 <= value <= QUEUE_CAP for value in peaks.values()), 'mesh queue packet cap exceeded')
            require(all(type(value) is int and 0 <= value <= 1048576 for value in sample['turn_queue_bytes'].values())
                    and len(sample['turn_queue_bytes']) == 4, 'mesh queue byte cap exceeded')
        start_snapshots = validate_observed_snapshots(
            start, expected, omitted='repaired canonical boundary or later frames missing',
            diverged='canonical game state differs from original inputs',
        )
        end_snapshots = validate_observed_snapshots(
            end, expected, omitted='repaired canonical boundary or later frames missing',
            diverged='canonical game state differs from original inputs',
        )
        comparisons += len(start_snapshots) + len(end_snapshots)
        validate_live_browser(start, uuids, 'browser_peers')
        validate_live_browser(action, uuids, 'peers')
        require(start['state'] == 'playing' and start['confirmed'] >= 8 and not start['mesh_observation']['relay_peers_seen']
                and set(start['direct']) == {str(peer['slot']) for peer in before if peer['uuid'] in uuids}, 'incomplete initial direct play')
        for sender_slot in range(4):
            if sender_slot == start['slot']:
                continue
            direct = start['direct'].get(str(sender_slot))
            require(isinstance(direct, dict) and isinstance(direct.get('wire'), str),
                    'incomplete initial direct play')
            validate_packet(direct['wire'], before_map[sender_slot], peer_histories=before_histories, receiver=start['slot'])
        require(teardown == {'channels': 9, 'channels_closed': 9, 'connections': teardown['connections'],
                             'connections_closed': teardown['connections'], 'ice_closed': teardown['connections'],
                             'websockets': 1, 'websockets_closed': 1} and teardown['connections'] >= 3, 'incomplete physical teardown')
        if mode != 'watch-disabled':
            validate_live_browser(end, uuids, 'browser_peers')
            unaffected = uuids - ({before[1 - index]['uuid']} if mode == 'cut' and index < 2 else set())
            routes = end['mesh_observation']
            require(set(routes['relay_peers']) == set(routes['relay_peers_seen']) == uuids - unaffected, 'an unaffected link changed route')
            require(end['state'] == 'playing' and not end['failure'] and end['terminal_reason'] == 0
                    and end['confirmed'] >= max(result['frontiers'] + [pending['predicted']]) + 12, 'play did not advance beyond the cut')
            checkpoint = repair_checkpoint(missing)
            require(checkpoint is not None and checkpoint <= end['snapshot_ceiling']
                    and checkpoint in end_snapshots and checkpoint in expected
                    and end_snapshots[checkpoint] == expected[checkpoint],
                    'repaired canonical boundary or later frames missing')
            direct_senders = {peer['uuid'] for peer in before if str(peer['slot']) in end['direct']}
            require(direct_senders == unaffected, 'post-action direct traffic contains the wrong links')
            for peer in after:
                if peer['uuid'] in unaffected:
                    received = end['direct'][str(peer['slot'])]
                    require(received['us'] > action['us']
                            and validate_packet(received['wire'], owners[peer['slot']],
                                                peer_histories=after_histories, receiver=end['slot']) > max(result['frontiers']),
                            'unaffected link carried only pre-cut direct input')
        else:
            require(not end['mesh_observation']['relay_peers_seen'] and not end['turn_repair'], 'disabled watch admitted relay')
    if mode == 'cut':
        require(after[0]['restores'] > pending['restores'], 'play resumed without a rollback restore')
        validate_repair(after, donor, release[0], pending, peer_histories=after_histories, receiver=after[0]['slot'])
    elif mode == 'healthy':
        sample = after[0]
        direct = sample.get('direct_repair', {})
        require(not sample.get('relay_repair') and not sample['turn_repair'] and direct.get('us', -1) > release[0]['us']
                and sample['restores'] > pending['restores'], 'healthy room did not repair through the intact TURN route')
        validate_packet(direct['wire'], donor, missing, peer_histories=after_histories, receiver=after[0]['slot'])
    else:
        sample = after[0]
        require(sample['state'] == 'failed' and sample['confirmed'] < missing
                and not sample.get('direct_repair') and not sample.get('relay_repair'), 'disabled receive watch repaired the missing input')
        expired = []
        for index in (0, 1):
            peer = after[index]
            clocks = peer['turn_expiry_clocks']
            if not clocks:
                continue
            require(set(clocks) == roster - {peer['uuid']} and all(
                clock['identity'] == hashlib.sha256(uuid.encode('ascii')).hexdigest()[:16] for uuid, clock in clocks.items()),
                'expiry clocks do not name the original endpoint identities')
            clock = clocks[before[1 - index]['uuid']]
            budget = peer['turn_disconnect_us']
            if clock['state'] != 'terminated' or clock['last_recv_us'] < 0 or clock['now_us'] - clock['last_recv_us'] <= budget:
                continue
            previous = clock['previous']
            epoch = peer['epoch_us']
            require(previous.get('identity') == clock['identity'] and previous['state'] != 'terminated'
                    and previous['last_recv_us'] == clock['last_recv_us']
                    and previous['now_us'] == clock['previous_host_us'] - epoch and clock['now_us'] == peer['host_now_us'] - epoch
                    and 0 <= previous['now_us'] - previous['last_recv_us'] <= budget
                    and 0 < clock['now_us'] - previous['now_us'] <= peer['scheduling']['max_gap_us'],
                    'expiry did not cross the deadline on the observed service turn')
            expired.append(index)
        require(expired, 'disabled receive watch did not expire on the selected pair')
        for index in expired:
            terminal = after[index]['terminal_browser']
            validate_live_browser(terminal, roster - {after[index]['uuid']}, 'peers')
            require(after[index]['terminal_reason'] == PROTOCOL_FAILED_REASON and terminal['us'] > release[index]['us'], 'expected protocol expiry after the TURN cut')
    return comparisons


def verify_cut_controls(result):
    def change_relay_carrier(sample):
        carrier = sample['after'][0]['relay_repair']
        carrier['carrier'] = carrier['carrier'][2:]

    def remove_direct_pair(sample):
        sample['after'][2]['direct'].pop(str(sample['after'][0]['slot']))

    def remove_repaired_state(sample):
        checkpoint = repair_checkpoint(sample['pending']['frame'])
        if checkpoint is not None:
            sample['after'][3]['snapshots'].pop(str(checkpoint), None)

    controls = (
        ('no_physical_cut', 'missing physical TURN process exit', lambda sample: sample['turn'].update(exit=None)),
        ('missing_accepted_wire', 'accepted repair bytes differ', lambda sample: sample['after'][0]['turn_repair'].update(wire='00')),
        ('wrong_relay_carrier', 'repair carrier was not private', change_relay_carrier),
        ('missing_healthy_pair', 'post-action direct traffic', remove_direct_pair),
        ('missing_repaired_state', 'repaired canonical boundary', remove_repaired_state),
    )
    rejected = []
    for name, reason, mutate in controls:
        sample = deepcopy(result)
        mutate(sample)
        try:
            validate_room(sample, 'cut')
        except ValueError as error:
            require(reason in str(error), f'TURN cut control failed at the wrong boundary: {name}, {error}')
            rejected.append(name)
        else:
            raise ValueError(f'TURN cut control escaped detection: {name}')
    return rejected


def verify_watch_disabled_controls(result):
    def substitute_endpoint(peer, selected, unaffected):
        peer[unaffected].update(state=selected['state'], now_us=selected['now_us'], last_recv_us=selected['last_recv_us'])
        selected.update(state='connected', last_recv_us=selected['now_us'])

    def delay_expiry(peer, selected, unaffected):
        if selected['state'] == 'terminated':
            selected['now_us'] += 4000000

    controls = (
        ('unaffected_peer_expiry', 'disabled receive watch did not expire on the selected pair', substitute_endpoint),
        ('late_expiry', 'expiry did not cross the deadline', delay_expiry),
    )
    rejected = []
    for name, reason, mutate in controls:
        sample = deepcopy(result)
        for index in (0, 1):
            clocks = sample['after'][index]['turn_expiry_clocks']
            if clocks:
                mutate(clocks, clocks[sample['before'][1 - index]['uuid']], sample['before'][2]['uuid'])
        try:
            validate_room(sample, 'watch-disabled')
        except ValueError as error:
            require(reason in str(error), f'TURN timeout control failed at the wrong boundary: {name}, {error}')
            rejected.append(name)
        else:
            raise ValueError(f'TURN timeout control escaped detection: {name}')
    return rejected


def run_turn_mesh(browser, environment, output, version, timings, server):
    rooms = []
    for mode in MODES:
        stem = f'{version}-online-turn-mesh-{mode}'
        launch = browser + [f'turn-mesh-{mode}', str(output / f'{stem}-events.log'), '4']
        with timings.measure(f'browser_turn_mesh_{mode}'):
            result = json.loads(run_browser(launch, environment, output / f'{stem}.log', rooms=1))
            server.verify_live()
            comparisons = validate_room(result, mode)
            rejected = []
            if mode == 'cut':
                rejected = verify_cut_controls(result)
            elif mode == 'watch-disabled':
                rejected = verify_watch_disabled_controls(result)
        rooms.append({'result': result, 'command': launch, 'canonical_comparisons': comparisons, 'rejected_controls': rejected})
    require(len({room['result']['before'][0]['room_id'] for room in rooms}) == len(MODES), 'control rooms reused the cut room')
    return {'rooms': rooms}
