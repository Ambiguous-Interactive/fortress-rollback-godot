"""Qualify the two-player, network-only smoke seed 3 from the pinned Fortress fleet."""

from contextlib import nullcontext
from copy import deepcopy
from functools import partial
import json
from pathlib import Path

from contract import advance_game_state, initial_game_state
from fetch import digest
from launch import execute
from p2p_artifact import observe_godot, replay_source
from p2p_contract import compare, fold_input, normalize, validate
from source_wire import decode_trace


NAME = 'fleet_two_peer_smoke_seed_3'
FIXTURE = Path(__file__).parent / 'fixtures/fleet/pr-smoke-two-peer-seed-3.json'
BANDWIDTH_FIXTURE = FIXTURE.with_name('pr-smoke-two-peer-seed-3-bandwidth.json')
BANDWIDTH_NAME = f'{NAME}_bandwidth'
SOURCE = 'tests/simulation/fleet.rs'
SOURCE_SHA256 = '96532f138450d6495a1fa1fdefe32647cfacaf1f735456d6f042f2f778ccb0fe'
FIXTURE_SHA256 = '8aa902fa7b338afbbc40edef688717ebf5b4a1956800d790b126efaa235394e9'
REVISION = '25e8020d1a5fd40c4f16b37f97b5ec5329a8566d'


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2) + '\n', encoding='utf-8')
    return digest(path)


def canonical_confirmed_rows(trace, schedule):
    """Rebuild the confirmed prefix from the fleet sample formula and compare its applied state."""
    scenario = trace['scenario']
    players = scenario['players']
    delay = scenario['input_delay']
    submitted = [{frame: '00000000' for frame in range(delay)} for _ in range(players)]
    applied = [{} for _ in range(players)]
    ends = [-1] * players
    step_count = 0
    step_us = schedule['config']['step_dt_ms'] * 1000
    for record, operation in zip(trace['records'], scenario['operations'], strict=True):
        peer = record['peer']
        if operation['kind'] == 'step':
            step, slot = divmod(step_count, players)
            if peer != slot or operation['now_us'] != step * step_us:
                raise ValueError(f'fleet source submission clock/order at step {step}, peer {slot}')
            original = (step * 31 + peer * 7 + 1).to_bytes(4, 'little').hex()
            kept = submitted[peer].setdefault(record['frame_before'] + delay, original)
            if kept != operation['bytes']:
                raise ValueError(f'fleet original sample mismatch at step {step}, peer {peer}')
            step_count += 1
        ends[peer] = min(record['confirmed_frame'], record['frame_after'] - 1)
        for request in record['requests']:
            if request['kind'] == 'advance':
                row = [entry['bytes'] for entry in request['inputs']]
                applied[peer][request['frame']] = (row, request['state_bytes'])
    if step_count != schedule['config']['steps'] * players:
        raise ValueError('fleet source submission count')
    frontier = min(ends)
    if frontier < 500:
        raise ValueError(f'fleet confirmed mesh only reached frame {frontier}')
    state = initial_game_state(players, 2)
    confirmed = []
    for frame in range(frontier + 1):
        if any(frame not in samples for samples in submitted):
            raise ValueError(f'fleet missing submitted input at frame {frame}')
        row = [samples[frame] for samples in submitted]
        state = advance_game_state(state, list(map(fold_input, row)), 2)
        if any(rows.get(frame) != (row, state.hex()) for rows in applied):
            raise ValueError(f'fleet confirmed row mismatch at frame {frame}')
        confirmed.append(dict(frame=frame, inputs=row, state_after=state.hex()))
    return confirmed


def recovery(plan, schedule):
    trace = plan['trace']
    packets = trace['packets']
    operations = trace['scenario']['operations']
    records = trace['records']
    events = plan['events']
    times = [step * schedule['config']['step_dt_ms'] * 1000 for step, _event in schedule['events']]
    for index, (event, now_us) in enumerate(zip(events, times, strict=True)):
        first = event['first_operation']
        if event != {'event_index': index, 'step': schedule['events'][index][0], 'now_us': now_us, 'first_operation': first}:
            raise ValueError(f'fleet event {index}: translation evidence')
        if operations[first]['now_us'] != now_us or operations[first - 1]['now_us'] >= now_us:
            raise ValueError(f'fleet event {index}: clock/order boundary')
    start, reopen, heal = times
    blocked_packets = {
        packet_id for record, op in zip(records, operations, strict=True)
        if start <= op['now_us'] < reopen for packet_id in record['outgoing']
        if packets[packet_id]['from'] == 0 and packets[packet_id]['to'] == 1
    }
    delivered_ids = [op['packet'] for op in operations if op['kind'] == 'deliver']
    stats = plan['network']
    if len(blocked_packets) != stats['dropped_blocked'] or blocked_packets.intersection(delivered_ids):
        raise ValueError('fleet blocked link leaked or changed send inventory')
    blocked_inputs = sum(packets[packet_id]['semantic']['kind'] == 'input' for packet_id in blocked_packets)
    if blocked_inputs == 0 or stats['delivered'] != len(delivered_ids) or stats['sent'] != len(packets):
        raise ValueError('fleet loss/delivery premise')
    stalls = [record['index'] for record, op in zip(records, operations, strict=True)
              if record['peer'] == 1 and op['kind'] == 'step' and start <= op['now_us'] < reopen
              and record['frame_after'] == record['frame_before']]
    resumed = [record['index'] for record, op in zip(records, operations, strict=True)
               if record['peer'] == 1 and op['kind'] == 'step' and reopen <= op['now_us'] < heal
               and record['frame_after'] > record['frame_before']]
    if not stalls or not resumed:
        raise ValueError('fleet never stalled during the cut or advanced after reopening')
    first_input = next((index for index, op in enumerate(operations[:resumed[0]])
                        if reopen <= op['now_us'] and op['kind'] == 'deliver'
                        and [packets[op['packet']][field] for field in ('from', 'to')] == [0, 1]
                        and packets[op['packet']]['semantic']['kind'] == 'input'), None)
    if first_input is None:
        raise ValueError('fleet recovery lacked a delivery before forward progress')
    reopened = records[resumed[0]]
    stalled = records[stalls[-1]]
    if (reopened['confirmed_frame'] <= stalled['confirmed_frame'] or not reopened['requests']
            or reopened['requests'][0]['kind'] != 'load'):
        raise ValueError('fleet recovery did not replay and confirm the stalled prefix')
    return {'blocked_inputs': blocked_inputs, 'stalled_operation': stalls[0], 'recovered_operation': resumed[0],
            'recovery_delivery_operation': first_input, 'confirmation_before': stalled['confirmed_frame'],
            'confirmation_after': reopened['confirmed_frame'], 'loaded_frame': reopened['requests'][0]['frame']}


def operation_observation(trace, index):
    record = trace['records'][index]
    return record, [trace['packets'][packet_id] for packet_id in record['outgoing']]


def delivery_control(name, engine, expected, actual, recovery_operation, output, *, phase=nullcontext):
    """Replace the first recovered delivery with a poll at the same recipient and time."""
    with phase('comparison_validation'):
        prefix = deepcopy(expected['scenario'])
        prefix['operations'] = prefix['operations'][:recovery_operation + 1]
        delivery = prefix['operations'][-1]
        recipient = expected['packets'][delivery['packet']]['to']
        replacement = {'kind': 'poll', 'peer': recipient, 'now_us': delivery['now_us']}
        prefix['operations'][-1] = replacement
    submitted = output / f'{name}-control-scenario.json'
    with phase('evidence_publication'):
        scenario_sha256 = write_json(submitted, prefix)
    with phase('comparison_validation'):
        unmodified = normalize(actual)
    observations = []
    for repeat in (1, 2):
        observed = observe_godot(engine, submitted, output / f'{name}-control-godot-{repeat}.log', phase=phase)
        with phase('comparison_validation'):
            validate(observed, prefix)
            mutated = normalize(observed)
            first = next((index for index in range(recovery_operation + 1)
                          if operation_observation(unmodified, index) != operation_observation(mutated, index)), None)
            if first != recovery_operation:
                raise ValueError(f'fleet control first divergence {first}, expected {recovery_operation}')
        observations.append(observed)
    with phase('comparison_validation'):
        if observations[0] != observations[1]:
            raise ValueError('fleet delivery control repeat mismatch')
        after = normalize(observations[0])['records'][-1]
        before = unmodified['records'][recovery_operation]
        fields = [key for key in before if before[key] != after[key]]
        sent = [expected['packets'][packet_id] for packet_id in before['outgoing']]
        if (after['confirmed_frame'] >= before['confirmed_frame'] or after['outgoing'] or len(sent) != 1
                or sent[0]['semantic']['kind'] != 'input_ack'):
            raise ValueError(f'fleet control expected a changed confirmation and acknowledgement at operation {recovery_operation}')
    with phase('evidence_publication'):
        observed_sha256 = write_json(output / f'{name}-control-godot.json', observations[0])
    return {'operation': recovery_operation, 'original': delivery, 'replacement': replacement,
            'different_fields': fields, 'original_record': before, 'observed_record': after,
            'scenario_sha256': scenario_sha256, 'observed_sha256': observed_sha256, 'fresh_process_repeat_equal': True}


def reject_unsupported_event(planner, schedule, output):
    changed = deepcopy(schedule)
    index = 1
    changed['events'][index][1] = {'PeerStall': {'peer': 1, 'steps': 1}}
    log = output / f'{NAME}-unsupported-event.log'
    try:
        execute([str(planner)], log, json.dumps(changed))
    except ValueError as error:
        diagnostic = log.read_text(encoding='utf-8').strip()
        if str(error) == f'process failed (2); see {log}' and diagnostic.startswith(f'fleet oracle: fleet event {index}: unsupported '):
            return diagnostic
        raise
    raise ValueError('fleet planner accepted an unsupported event')


def qualify_plan(binary, planner, engine, planner_input, confirmed_rows, source_revision, output, name, *, phase=nullcontext):
    difference_path = output / f'{name}-first-divergence.json'
    plans = []
    for repeat in (1, 2):
        with phase('upstream_subprocess'):
            stdout, stderr = execute([str(planner)], output / f'{name}-plan-{repeat}.log', planner_input)
        with phase('comparison_validation'):
            if stderr.strip():
                raise ValueError('fleet planner stderr')
            plans.append(decode_trace(stdout))
    with phase('comparison_validation'):
        if plans[0] != plans[1]:
            raise ValueError('fleet planning repeat mismatch')
    plan = plans[0]
    expected = plan['trace']
    scenario = expected['scenario']
    submitted = output / f'{name}-scenario.json'
    with phase('evidence_publication'):
        scenario_sha256 = write_json(submitted, scenario)
    replayed = replay_source(binary, submitted, scenario, output, name, source_revision=source_revision, phase=phase)
    with phase('comparison_validation'):
        if replayed != expected:
            raise ValueError('fleet planned trace differs from fresh Rust replay')
    observed = []
    for repeat in (1, 2):
        actual = None
        try:
            actual = observe_godot(engine, submitted, output / f'{name}-godot-{repeat}.log', phase=phase)
            with phase('comparison_validation'):
                compare(actual, expected, scenario, source_revision=source_revision)
        except ValueError as error:
            write_json(difference_path, {'diagnostic': str(error), 'repeat': repeat, 'actual': actual})
            raise
        observed.append(actual)
    with phase('comparison_validation'):
        if observed[0] != observed[1]:
            raise ValueError('fleet Godot repeat mismatch')
        rows = confirmed_rows(replayed)
        if confirmed_rows(observed[0]) != rows:
            raise ValueError('fleet canonical confirmed rows disagree')
    with phase('evidence_publication'):
        actual_sha256 = write_json(output / f'{name}-godot.json', observed[0])
        confirmed_sha256 = write_json(output / f'{name}-confirmed.json', rows)
        source_sha256 = digest(output / f'{name}-source.json')
    evidence = {'name': name, 'scenario_sha256': scenario_sha256, 'source_sha256': source_sha256,
                'actual_sha256': actual_sha256, 'confirmed_rows_sha256': confirmed_sha256, 'confirmed_rows': len(rows),
                'events': plan['events'], 'network': plan['network'], 'operations': len(scenario['operations']), 'packets': len(expected['packets']),
                'fresh_process_repeat_equal': True}
    return plan, observed[0], evidence


def bandwidth_recovery(plan, profile):
    bandwidth = plan['bandwidth']
    expected_link = [profile['from'], profile['to']]
    if bandwidth['profile'] != profile:
        raise ValueError('fleet bandwidth profile differs from declared direction or byte budget')
    stats = bandwidth['link']
    if (not 0 < stats.get('bandwidth_max_queue_bytes', 0) <= profile['policy']['queue_capacity_bytes']
            or not all(stats.get(field, 0) > 0 for field in ('bandwidth_queued_datagrams', 'bandwidth_tail_drops',
                                                       'bandwidth_tail_dropped_bytes', 'bandwidth_max_queue_delay_ns'))
            or any(stats.get(field, 0) for field in ('bandwidth_oversize_drops', 'bandwidth_reservation_cap_drops',
                                                      'bandwidth_time_overflow_drops'))):
        raise ValueError(f'fleet directed link {expected_link} never reached bounded bandwidth pressure')
    if not bandwidth['queue_at_heal']['queued_bytes'] or any(bandwidth['queue_at_end'].values()):
        raise ValueError('fleet bandwidth backlog did not survive heal and drain')
    return bandwidth


def qualify(binary, planner, engine, source_tree, source_revision, output):
    for name in (NAME, BANDWIDTH_NAME):
        (output / f'{name}-first-divergence.json').unlink(missing_ok=True)
    source_path = source_tree / SOURCE
    if source_revision != REVISION or digest(source_path) != SOURCE_SHA256 or digest(FIXTURE) != FIXTURE_SHA256:
        raise ValueError('fleet source revision, source file or retained schedule digest drift')
    source_text = FIXTURE.read_text(encoding='utf-8')
    source_schedule = decode_trace(source_text)
    unsupported_event = reject_unsupported_event(planner, source_schedule, output)
    source_schedule_sha256 = write_json(output / f'{NAME}-upstream-schedule.json', source_schedule)
    if source_schedule_sha256 != FIXTURE_SHA256:
        raise ValueError('fleet retained schedule bytes changed')
    confirmed_rows = partial(canonical_confirmed_rows, schedule=source_schedule)
    plan, actual, evidence = qualify_plan(binary, planner, engine, source_text, confirmed_rows, source_revision, output, NAME)
    observed_recovery = recovery(plan, source_schedule)
    control = delivery_control(NAME, engine, plan['trace'], actual, observed_recovery['recovery_delivery_operation'], output)

    profile = decode_trace(BANDWIDTH_FIXTURE.read_text(encoding='utf-8'))
    shaped_input = {'schedule': source_schedule, 'bandwidth': profile}
    shaped_path = output / f'{BANDWIDTH_NAME}-planner-input.json'
    shaped_input_sha256 = write_json(shaped_path, shaped_input)
    shaped_plan, _, shaped = qualify_plan(binary, planner, engine, shaped_path.read_text(encoding='utf-8'), confirmed_rows,
                                          source_revision, output, BANDWIDTH_NAME)
    shaped.update(bandwidth_recovery(shaped_plan, profile), planner_input_sha256=shaped_input_sha256,
                  profile_sha256=digest(BANDWIDTH_FIXTURE), recovery=recovery(shaped_plan, source_schedule))
    return dict(evidence, format=1, upstream_revision=source_revision, upstream_file=SOURCE, upstream_file_sha256=SOURCE_SHA256,
                schedule_sha256=source_schedule_sha256, schedule_schema=source_schedule['schema_version'], seed=source_schedule['seed'],
                link_seed=source_schedule['link_seed'], config=source_schedule['config'], recovery=observed_recovery, control=control,
                unsupported_event=unsupported_event, bandwidth=shaped)


def report(receipt):
    print(f'{NAME}: {receipt["confirmed_rows"]} confirmed rows and ordered requests match twice; '
          f'{receipt["recovery"]["blocked_inputs"]} input sends blocked before recovery; '
          f'delivery control diverges at operation {receipt["control"]["operation"]}', flush=True)
    shaped = receipt['bandwidth']
    print(f'{BANDWIDTH_NAME}: {shaped["confirmed_rows"]} confirmed rows and ordered requests match twice; '
          f'{shaped["link"]["bandwidth_queued_datagrams"]} queued, {shaped["link"]["bandwidth_tail_drops"]} tail dropped, '
          f'{shaped["queue_at_heal"]["queued_bytes"]} bytes at heal and 0 at finish', flush=True)
