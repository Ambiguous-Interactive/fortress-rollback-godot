"""Validate the four-seat open-channel suspension and its one-way control."""
from copy import deepcopy
import hashlib
import struct

from online_example_probe import (INPUT_DELAY, MAX_OBSERVED_FRAMES, MIXED_BROWSER_INPUT_BOUNDARY, expected_states,
                                  relay_input_carrier, snapshot_retained, validate_held_input, validate_observed_snapshots)
from wire import INPUT_HEADER

WIDE_MESH_SILENCE_US = 1200000
SUSPENSION_CONFIRMATIONS = 6
SUSPENSION_WAIT_FLOOR_MS = 4000
SUSPENSION_WAIT_CAP_MS = 30000


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def _quality_receipts(peer, donor, rows, outbound, inbound):
    receipts = {}
    previous = 0
    for row in rows:
        direction = row['direction']
        order = row['order']
        require(direction in ('sent', 'received', 'dropped') and type(order) is int and order > previous,
                'invalid physical quality receipt order')
        previous = order
        raw = bytes.fromhex(row['wire'])
        kind = raw[6]
        owner = peer if direction == 'sent' else donor
        identity = outbound if direction == 'sent' else inbound
        require(raw[:6] == INPUT_HEADER[:6] and raw[7] == 0 and (kind, len(raw)) in ((5, 62), (6, 60))
                and raw[8:24].hex() == owner['session_id'] and raw[24:32] == hashlib.sha256(owner['uuid'].encode('ascii')).digest()[:8]
                and raw[32:40] == identity and struct.unpack('<I', raw[40:44])[0] == len(raw) - 44,
                'quality receipt does not name the original connection')
        receipts.setdefault((direction, kind), []).append((row['wire'], raw[-16:], order, row['at_us']))
    return receipts


def _round_trip(source, remote, entry, exit_, promotion_us, reply_direction='received'):
    received = {wire: order for wire, _, order, _ in remote.get(('received', 5), ())}
    replied = {wire: order for wire, _, order, _ in remote.get(('sent', 6), ())}
    reports = {token: (order, received[wire], at_us) for wire, token, order, at_us in source.get(('sent', 5), ())
               if entry < order < exit_ and wire in received}
    # DOM receipt and route publication share the source page clock.
    return any(entry < order < exit_ and token in reports and wire in replied
               and reports[token][0] < order and reports[token][1] < replied[wire]
               and 0 <= at_us - reports[token][2] < WIDE_MESH_SILENCE_US
               and (promotion_us is None or 0 <= promotion_us - at_us < WIDE_MESH_SILENCE_US)
               for wire, token, order, at_us in source.get((reply_direction, 6), ()))


def _validate_clock(rows, events):
    trace = sorted((*rows, *events), key=lambda row: row['order'])
    previous_order, previous_us = 0, 0
    for row in trace:
        order, at_us = row['order'], row.get('at_us')
        require(type(order) is int and previous_order < order and type(at_us) is int and previous_us <= at_us,
                'physical quality receipts and route transitions lost their page clock order')
        previous_order, previous_us = order, at_us


def _relay_interval(events, muted, required):
    active_states = [event['active'] for event in events]
    # A non-muted pair may briefly re-arm while the peer drains its relay output; the final
    # state must still be direct. The muted one-way pair must remain active through promotion.
    valid_states = ([True],) if muted else ([True, False], [True, False, True, False]) if required else ([], [True, False], [True, False, True, False])
    require(all(type(event['order']) is int and type(event['active']) is bool for event in events)
            and active_states in valid_states and all(events[index]['order'] < events[index + 1]['order'] for index in range(len(events) - 1)),
            'suspended link did not stay on its expected route after first fallback')
    if not events:
        return None
    exit_ = events[1] if len(events) >= 2 else None
    return events[0]['order'], exit_['order'] if exit_ else float('inf'), exit_['at_us'] if exit_ else None


def _validate_gap(evidence, before, during):
    require(evidence['label'] == 'wide-mesh-star' and evidence['method'] == 'cdp-debugger-pause'
            and type(evidence['requested_ms']) is int and evidence['requested_ms'] == 2100
            and type(evidence['frozen_elapsed_us']) is int and 2100000 <= evidence['frozen_elapsed_us'] < 4000000
            and len(evidence['peers']) == 1, 'missing measured Chromium suspension')
    resume = evidence['peers'][0]
    fields = ('host_before_us', 'host_after_us', 'gap_us', 'protocol_before_us', 'protocol_after_us', 'epoch_us', 'frame_before', 'frame_after')
    require(all(type(resume[key]) is int and resume[key] >= 0 for key in fields)
            and resume['label'] == evidence['label'] and resume['state'] == 'playing'
            and resume['session_id'] == before[0]['session_id'] and resume['epoch_us'] == before[0]['epoch_us']
            and resume['host_after_us'] - resume['host_before_us'] == resume['gap_us']
            and WIDE_MESH_SILENCE_US < evidence['frozen_elapsed_us'] <= resume['gap_us'] < 4000000
            and resume['host_before_us'] >= before[0]['host_now_us'] and resume['host_after_us'] <= during[0]['host_now_us']
            and resume['protocol_before_us'] + resume['epoch_us'] == resume['host_before_us']
            and resume['protocol_after_us'] + resume['epoch_us'] == resume['host_after_us']
            and before[0]['frame'] <= resume['frame_before'] <= resume['frame_after'] <= resume['frame_before'] + 1,
            'suspended Chromium did not preserve its session and advance the service clock inside the receive watch window')
    require(all(not peer['resume'] and 0 <= peer['suspension_sample']['service_gap_peak_us'] < WIDE_MESH_SILENCE_US for peer in during[1:]),
            'suspension did not leave the other browser seats servicing their room')
    return max(resume['frame_before'], *(peer['confirmed'] for peer in before))


def _covers_snapshot(first, count, snapshots, fence):
    latest = max(snapshots, default=-1)
    post_fence = range(max(first, fence + 1), first + count)
    if not post_fence:
        return False
    if latest <= fence:
        return True
    return any(frame < latest for frame in post_fence)


def stage_retained_checkpoints(previous, fence, confirmed, ceiling):
    if confirmed <= 0:
        return []
    return [frame for frame in range(max(previous, fence) + 1, confirmed)
            if frame <= ceiling and snapshot_retained(frame)]


def _validate_wait(result, before):
    wait = result.get('confirmation_wait')
    pages = wait.get('pages') if isinstance(wait, dict) else None
    require(isinstance(wait, dict) and isinstance(pages, list) and len(pages) == 4
            and all(isinstance(page, dict) and type(page.get('confirmed')) is int
                    and type(page.get('confirmationGapUs')) is int and page['confirmationGapUs'] >= 0 for page in pages),
            'invalid suspension wait receipt')
    suspension_gap_us = result['suspension']['peers'][0]['gap_us']
    require(type(wait.get('timeout_ms')) is int and wait.get('suspension_gap_us') == suspension_gap_us
            and [page['confirmed'] for page in pages] == [peer['confirmed'] for peer in before]
            and [page['confirmationGapUs'] for page in pages] == [peer['scheduling']['confirmation_max_gap_us'] for peer in before],
            'suspension wait does not name the measured pre-fault room')
    measured_us = suspension_gap_us + max(page['confirmationGapUs'] for page in pages)
    expected = min(SUSPENSION_WAIT_CAP_MS,
                   max(SUSPENSION_WAIT_FLOOR_MS, (SUSPENSION_CONFIRMATIONS * measured_us + 999) // 1000))
    require(wait['timeout_ms'] == expected, 'suspension wait does not cover the measured gaps')


def validate_suspended_mesh(result, *, silent):
    before, during, after, restored, teardown = (result[key] for key in ('before', 'during', 'after', 'restored', 'teardown'))
    require(result['passed'] is True and result['errors'] == []
            and all(len(phase) == 4 for phase in (before, during, after, restored, teardown)), 'incomplete open-channel suspension receipt')
    owners = {peer['slot']: peer for peer in after}
    roster = {peer['uuid'].replace('-', ''): peer for peer in after}
    require(set(owners) == set(range(4)) and len(roster) == 4
            and all(len({peer[key] for peer in after}) == 1 for key in ('session_id', 'room', 'room_id')), 'changed suspended room roster')
    histories = [owners[slot].get('inputs') for slot in range(4)]
    require(all(isinstance(rows, list) and 1 <= len(rows) <= MAX_OBSERVED_FRAMES
                and all(type(value) is int and 0 <= value <= 15 for value in rows) for rows in histories),
            'suspended mesh input history is invalid')
    common = min(map(len, histories))
    canonical = expected_states(histories, common)
    phase_maps = {
        'start': {peer['slot']: peer for peer in before},
        'fallback': {peer['slot']: peer for peer in during},
        'end': {peer['slot']: peer for peer in after},
    }
    for mapping in phase_maps.values():
        require(set(mapping) == set(owners)
                and all(mapping[slot].get('uuid') == owners[slot]['uuid'] for slot in owners),
                'changed suspended room roster')
        for slot, peer in mapping.items():
            inputs = peer.get('inputs')
            tail = owners[slot]['inputs']
            confirmed = peer.get('confirmed')
            require(isinstance(inputs, list) and len(inputs) <= MAX_OBSERVED_FRAMES
                    and inputs == tail[:len(inputs)] and type(confirmed) is int and -1 <= confirmed < len(inputs),
                    'suspended mesh stage history does not cover its frontier')
    for earlier, later in (('start', 'fallback'), ('fallback', 'end')):
        require(all(len(phase_maps[earlier][slot]['inputs']) <= len(phase_maps[later][slot]['inputs']) for slot in owners),
                'suspended mesh stage history does not cover its frontier')
    cut = _validate_gap(result['suspension'], before, during)
    _validate_wait(result, before)
    comparisons = 0
    control_links = {}
    relay_windows = {}
    initial = {peer['slot']: peer for peer in before}
    for index, (start, fallback, end, promotion_frame, closed) in enumerate(zip(before, during, after, restored, teardown, strict=True)):
        affected = {peer['slot'] for remote, peer in enumerate(after) if remote != index and (index == 0 or remote == 0)}
        muted = {after[1 - index]['slot']} if silent and index < 2 else set()
        remotes = set(owners) - {end['slot']}
        originals = start['direct_channels']
        require({int(slot) for slot in originals} == remotes and all(type(channel) is int and channel > 0 for channel in originals.values())
                and len(set(originals.values())) == 3, 'missing original unreliable channel inventory')
        regained = {owners[slot]['uuid'] for slot in affected}
        previous = -1
        stages = ((start, set(), set(), -1, 'start'),
                  (fallback, muted if index == 0 else affected, affected, cut, 'fallback'),
                  (end, muted, muted, promotion_frame, 'end'))
        for phase, required_relay, carriers, fence, phase_name in stages:
            route = phase['mesh_observation']
            routes = set(route['relay_peers'])
            seen = set(route['relay_peers_seen'])
            links = {owners[slot]['uuid'] for slot in required_relay}
            require(phase['state'] == 'playing' and not phase['failure'] and phase['terminal_reason'] == 0
                    and all(phase[key] and phase[key] == start[key] for key in ('room', 'room_id', 'uuid', 'session_id', 'game_lifetime', 'epoch_us'))
                    and phase['slot'] == end['slot'] and route['route'] == 'mesh' and route['generation']
                    and all(route[key] == start['mesh_observation'][key] for key in ('generation', 'revision'))
                    and phase['mesh_setup'] == {'game_slots': 4, 'configured_poll_packets': 256, 'socket_poll_packets': 256},
                    'suspended mesh changed matchup or original inputs')
            allowed = regained if phase is not start else set()
            require(links <= routes <= seen <= allowed and (phase is fallback or routes == links),
                    'suspended mesh used relay on an unaffected link or restored the wrong link')
            require(all(type(route['sampled_queue_peaks'].get(key)) is int and 0 <= route['sampled_queue_peaks'][key] <= 128
                        for key in ('direct_pending', 'relay_pending', 'relay_received', 'coordinator_pending')),
                    'suspended mesh queue exceeded the packet bound')
            confirmed = phase['confirmed']
            require(type(confirmed) is int and previous < confirmed < common and type(phase['frame']) is int and -INPUT_DELAY <= phase['frame'] - confirmed <= 9,
                    'suspended mesh lost bounded confirmation')
            require(isinstance(phase.get('inputs'), list) and len(phase['inputs']) > confirmed
                    and phase['inputs'] == end['inputs'][:len(phase['inputs'])],
                    'suspended mesh changed matchup or original inputs')
            require(phase['direct_channels'] == originals, 'suspended mesh replaced an original physical channel')
            if phase is not start:
                sample = phase['suspension_sample']
                require(set(sample['original_open_slots']) == remotes and type(sample['prediction_peak']) is int and 0 <= sample['prediction_peak'] <= 9,
                        'original channel closed or prediction exceeded the configured window')
            snapshots = validate_observed_snapshots(
                phase, canonical,
                omitted='suspended mesh omitted canonical checkpoints',
                diverged='suspended mesh canonical snapshots differ from submitted inputs',
            )
            phase_map = phase_maps[phase_name]
            phase_histories = {slot: peer['inputs'] for slot, peer in phase_map.items()}
            phase_roster = {peer['uuid'].replace('-', ''): peer for peer in phase_map.values()}
            for slot in remotes - carriers:
                direct = phase['direct'].get(str(slot))
                require(direct, 'missing original direct input')
                first, count = validate_held_input(
                    direct, phase_map[slot], phase_map[slot], minimum_inputs=1, players=4,
                    max_frames=MAX_OBSERVED_FRAMES, peer_histories=phase_histories, receiver=phase['slot'],
                )
                require(phase is start or _covers_snapshot(first, count, snapshots, fence),
                        'original direct channel carried no input in a post-fence canonical snapshot')
            require(set(phase['relay']) <= {uuid.replace('-', '') for uuid in allowed},
                    'suspended mesh received a relay carrier from an unaffected link')
            for slot in carriers:
                donor = owners[slot]['uuid'].replace('-', '')
                carrier = phase['relay'].get(donor, {}).get('carrier')
                require(carrier, 'missing private relay input')
                source, _, _, _, first, count = relay_input_carrier(
                    carrier, phase, phase_roster, 4,
                    max_frames=MAX_OBSERVED_FRAMES, minimum_inputs=1,
                    peer_histories=phase_histories, receiver=phase['slot'],
                )
                require(source == donor and _covers_snapshot(first, count, snapshots, fence),
                        'private relay carried no input in a post-fence canonical snapshot')
            available = stage_retained_checkpoints(previous, fence, confirmed, phase['snapshot_ceiling'])
            require(sum(max(previous, fence) < frame < confirmed for frame in snapshots) >= min(4, len(available)),
                    'suspended mesh canonical snapshots differ from submitted inputs')
            comparisons += len(snapshots)
            previous = confirmed
        require(type(promotion_frame) is int and fallback['confirmed'] < promotion_frame <= end['confirmed'] - 12
                and end['confirmed'] > MIXED_BROWSER_INPUT_BOUNDARY
                and all(str(frame) in end['snapshots'] for frame in range(1, MIXED_BROWSER_INPUT_BOUNDARY + 1)),
                'suspended mesh did not extend its canonical prefix after recovery')
        if muted:
            require(end['host_now_us'] - fallback['host_now_us'] >= 1250000,
                    'one-way silent link did not remain on relay through the observation window')
        receipts = end['suspension_sample']['controls']
        transitions = end['suspension_sample']['transitions']
        require(set(receipts) == set(transitions) == {str(slot) for slot in affected}, 'physical quality receipts missed a suspended link')
        for slot in affected:
            local = str(end['slot'])
            outbound = bytes.fromhex(initial[slot]['direct'][local])[32:40]
            inbound = bytes.fromhex(start['direct'][str(slot)])[32:40]
            events = transitions[str(slot)]
            saw_relay = owners[slot]['uuid'] in end['mesh_observation']['relay_peers_seen']
            require(bool(events) == saw_relay, 'suspended link transition history differs from published relay routes')
            rows = receipts[str(slot)]
            _validate_clock(rows, events)
            relay_windows[end['slot'], slot] = _relay_interval(events, slot in muted, required=index != 0 or saw_relay)
            control_links[end['slot'], slot] = _quality_receipts(end, owners[slot], rows, outbound, inbound)
        require(closed['channels'] == closed['channels_closed'] == 9 and closed['connections'] >= 3
                and closed['connections'] == closed['connections_closed'] == closed['ice_closed']
                and closed['websockets'] == closed['websockets_closed'] == 1, 'suspended mesh retained or recreated physical resources')
    suspended = after[0]['slot']
    for remote in (peer['slot'] for peer in after[1:]):
        source, partner = control_links[suspended, remote], control_links[remote, suspended]
        source_window, partner_window = relay_windows[suspended, remote], relay_windows[remote, suspended]
        if silent and remote == after[1]['slot']:
            require(_round_trip(source, partner, *source_window, reply_direction='dropped')
                    and not source.get(('received', 5)) and not source.get(('received', 6))
                    and not partner.get(('dropped', 5)) and not partner.get(('dropped', 6)),
                    'one-way silence was not observed on exactly one original channel direction')
        else:
            require((source_window is None or _round_trip(source, partner, *source_window)) and _round_trip(partner, source, *partner_window)
                    and not any(direction == 'dropped' for direction, _ in source.keys() | partner.keys()),
                    'original channel lacks a fresh direct quality round trip before first promotion')
    return comparisons


def check_suspension_controls(result, *, silent):
    def recovery_trace(sample):
        source, partner = sample['after'][0], sample['after'][2 if silent else 1]
        trace = partner['suspension_sample']
        return trace['controls'][str(source['slot'])], trace['transitions'][str(source['slot'])]

    def early_promotion(sample):
        rows, transitions = recovery_trace(sample)
        for row in rows:
            row['order'] += transitions[-1]['order']
            row['at_us'] += transitions[-1]['at_us']

    def delay_replies(rows, transitions, direction):
        elapsed = 0
        for row in sorted((*rows, *transitions), key=lambda row: row['order']):
            if row.get('direction') == direction and bytes.fromhex(row['wire'])[6] == 6:
                elapsed += WIDE_MESH_SILENCE_US
            row['at_us'] += elapsed

    def stale_reply(sample):
        rows, transitions = recovery_trace(sample)
        delay_replies(rows, transitions, 'received')

    def stale_promotion(sample):
        rows, transitions = recovery_trace(sample)
        promotion = transitions[1]
        for event in transitions[1:]:
            event['at_us'] += WIDE_MESH_SILENCE_US
        for row in rows:
            if row['order'] > promotion['order']:
                row['at_us'] += WIDE_MESH_SILENCE_US

    def stale_dropped_reply(sample):
        muted, partner = sample['after'][:2]
        trace = muted['suspension_sample']
        delay_replies(trace['controls'][str(partner['slot'])], trace['transitions'][str(partner['slot'])], 'dropped')

    def silent_route_flicker(sample):
        muted, partner = sample['after'][:2]
        trace = muted['suspension_sample']
        events = trace['transitions'][str(partner['slot'])]
        last = max((*events, *trace['controls'][str(partner['slot'])]), key=lambda row: row['order'])
        events.extend([{'order': last['order'] + 1, 'at_us': last['at_us'], 'active': False},
                       {'order': last['order'] + 2, 'at_us': last['at_us'], 'active': True}])

    def omit_route_history(sample):
        paused = sample['after'][0]
        observed = paused['mesh_observation']['relay_peers_seen']
        owner = next(peer for peer in sample['after'][1:] if peer['uuid'] in observed)
        paused['suspension_sample']['transitions'][str(owner['slot'])].clear()

    controls = [
        ('early_promotion', 'fresh direct quality round trip', early_promotion),
        ('stale_reply', 'fresh direct quality round trip', stale_reply),
        ('stale_promotion', 'fresh direct quality round trip', stale_promotion),
        ('expired_pause', 'inside the receive watch window', lambda sample: sample['suspension']['peers'][0].update(gap_us=4000000)),
        ('replacement', 'replaced an original physical channel',
         lambda sample: sample['after'][0]['direct_channels'].update({str(sample['after'][1]['slot']): 1000})),
    ]
    if silent:
        controls.extend((('silent_route_flicker', 'expected route after first fallback', silent_route_flicker),
                         ('stale_dropped_reply', 'one-way silence was not observed', stale_dropped_reply)))
    if result['after'][0]['mesh_observation']['relay_peers_seen']:
        controls.append(('omit_route_history', 'transition history differs from published relay routes', omit_route_history))
    if result['confirmation_wait']['timeout_ms'] > SUSPENSION_WAIT_FLOOR_MS:
        controls.append(('short_wait', 'suspension wait does not cover the measured gaps',
                         lambda sample: sample['confirmation_wait'].update(timeout_ms=SUSPENSION_WAIT_FLOOR_MS)))
    rejected = []
    for name, reason, corrupt in controls:
        sample = deepcopy(result)
        corrupt(sample)
        try:
            validate_suspended_mesh(sample, silent=silent)
        except ValueError as error:
            require(reason in str(error), f'suspension control failed at the wrong boundary: {name}, {error}')
            rejected.append(name)
        else:
            raise ValueError(f'suspension control escaped detection: {name}')
    return rejected
