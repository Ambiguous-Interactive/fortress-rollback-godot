"""Exercise delay-two scheduling in TLC and reconcile the runtime byte evidence."""
from copy import deepcopy
from itertools import product
import json

from launch import ROOT, digest, execute, require_unchanged
from prediction_exhaustive import ADVANCE, CONFIRMED, OBSERVER, check_trace as check_observation, expected_trace, prefix_states, receive, scenario
from sync_floor_corpus import MAX_PREDICTION, PLAYERS, QUEUE_CAPACITY
from sync_floor_launch import parse_godot
from tlc_trace import check_trace, complete_state_counts, run_model


MODEL = ROOT / 'scripts/oracle/tla/DelayScheduling.tla'
ADAPTER = MODEL.with_name('DelayObservedTrace.tla')
NAME = 'delay-two'
DELAY = 2
HISTORY_SLOTS = MAX_PREDICTION + 1
EARLY_LOAD = DELAY + 1
WRAPPED_LOAD = EARLY_LOAD + 2 * HISTORY_SLOTS
STALL_FRAME = WRAPPED_LOAD + MAX_PREDICTION - 1
FRAMES = STALL_FRAME + 3
REACHABLE_CURSOR = 7


def case(revision):
    samples = [1 - frame % 2 for frame in range(FRAMES)]
    original = [(0, 0, 0)] * DELAY
    original.extend((samples[frame - DELAY], 1 - frame % 2, int(frame % 3 == 0 or frame == DELAY)) for frame in range(DELAY, FRAMES))
    for frame in range(WRAPPED_LOAD, STALL_FRAME + 1):
        original[frame] = (original[frame][0], 0, original[WRAPPED_LOAD - 1][2])

    operations = []
    for frame, value in enumerate(samples):
        submit = dict(kind='submit', player=0, frame=frame, bytes=f'{value:02x}')
        operations.append(submit)
        if frame == 0:
            operations.extend(receive(p, DELAY, original) for p in (1, 2))
        elif DELAY < frame < WRAPPED_LOAD or frame > STALL_FRAME:
            if frame != EARLY_LOAD:
                start = EARLY_LOAD if frame == EARLY_LOAD + 1 else frame
                operations.extend(receive(1, f, original) for f in range(start, frame + 1))
            operations.append(receive(2, frame, original))
        operations.append(dict(kind=ADVANCE))
        if frame == STALL_FRAME:
            operations.extend((submit, dict(submit, bytes='ff')))
            for player in (1, 2):
                operations.extend(receive(player, row, original) for row in range(WRAPPED_LOAD, frame + 1))
                operations.append(dict(kind=ADVANCE))
        tags = {0: (0, 1), QUEUE_CAPACITY: (0, QUEUE_CAPACITY),
                STALL_FRAME: (STALL_FRAME - QUEUE_CAPACITY, STALL_FRAME)}.get(frame, ())
        operations.extend(dict(kind=CONFIRMED, player=player, frame=tag) for player, tag in product(range(PLAYERS), tags))
    return scenario(revision, operations, DELAY), original


def scheduling_rows(trace):
    for record in trace['operations']:
        kind = record['kind']
        if kind == CONFIRMED:
            continue
        if kind == ADVANCE:
            requests = []
            for request in record['requests']:
                requests.append(dict(kind=request['kind'], frame=request['frame'],
                                     values=[int(item['bytes'], 16) for item in request['inputs']],
                                     confirmed=[item['status'] == 'confirmed' for item in request['inputs']]))
            yield dict(kind=kind, cursor=record['current_frame'], pending=record['pending_before'], confirmed=record['confirmed_frame'],
                       advanced=record['advanced'], code=record['advance_code'], completion=record['completion_code'] or 'none', requests=requests)
        else:
            yield dict(kind=kind, player=record['player'] + 1, frame=record['frame'], value=int(record['bytes'], 16),
                       accepted=record['accepted'], **({'scheduled': record['scheduled']} if kind == 'submit' else {}))


def pinned_projection(trace):
    """Stutter on retries and hold each future actual until eligible in Rollback.tla."""
    buffered = [{} for _ in range(PLAYERS)]
    projected = [-1] * PLAYERS
    cursor = 0
    rows = []
    for record in trace['operations']:
        kind = record['kind']
        if kind in ('submit', 'receive') and record['accepted']:
            player = record['player']
            frame = record['scheduled'] if kind == 'submit' else record['frame']
            if projected[player] == -1 and not buffered[player]:
                buffered[player].update((f, '00') for f in range(DELAY))
            if frame > projected[player]:
                buffered[player][frame] = record['bytes']
        if kind == ADVANCE:
            # Report the installed prefix before admitting values at the next cursor.
            rows.append(dict(record, confirmed_frame=min(projected)))
            cursor = record['current_frame']
        for player, samples in enumerate(buffered):
            for frame in sorted(f for f in samples if f <= cursor):
                rows.append(dict(kind='submit' if player == 0 else 'receive', player=player, frame=frame, bytes=samples.pop(frame)))
                projected[player] = frame
    deferred = [dict(player=player, frame=frame, bytes=value) for player, samples in enumerate(buffered) for frame, value in sorted(samples.items())]
    if [(sample['player'], sample['frame']) for sample in deferred] != [(0, FRAMES + DELAY - 1)]:
        raise ValueError(f'{NAME}: unexpected deferred inputs at cursor {cursor}: {deferred}')
    return dict(format=trace['format'], operations=rows), deferred


def tla(value):
    if type(value) is bool:
        return 'TRUE' if value else 'FALSE'
    if type(value) is int or type(value) is str:
        return json.dumps(value)
    if type(value) is list:
        return '<<' + ', '.join(map(tla, value)) + '>>'
    if type(value) is dict:
        return '[' + ', '.join(f'{field} |-> {tla(item)}' for field, item in value.items()) + ']'
    raise ValueError(f'unsupported TLA+ row value {value!r}')


def config(max_cursor, values):
    alphabet = '{' + ', '.join(map(str, values)) + '}'
    return f'CONSTANTS Delay = {DELAY}\nWindow = {MAX_PREDICTION}\nMaxCursor = {max_cursor}\nBytes = {alphabet}\nINVARIANT Safety\n'


def check_scheduling(rows, directory, jar, *, blocked_at=None):
    body = ',\n    '.join(map(tla, rows))
    module = f'---- MODULE DelayObservedRows ----\nEXTENDS Integers\nRows == <<\n    {body}\n>>\n====\n'
    consumed = len(rows) if blocked_at is None else blocked_at
    result = check_trace(directory, jar, MODEL, ADAPTER, ('DelayObservedRows.tla', module),
                         'INIT TraceInit\nNEXT TraceNext\n' + config(FRAMES, range(256)), consumed=consumed, blocked=blocked_at is not None)
    if blocked_at is None:
        print(f'{NAME}: verified all {consumed} observed scheduling transitions', flush=True)
    else:
        print(f'{NAME}/{directory.name}: rejected transition {consumed + 1} after {consumed} valid transitions', flush=True)
    return result


def check_reachability(directory, jar):
    directory.mkdir(exist_ok=True)
    (directory / MODEL.name).write_bytes(MODEL.read_bytes())
    configuration = directory / MODEL.with_suffix('.cfg').name
    configuration.write_text('INIT SchedulingInit\nNEXT ReachableNext\n' + config(REACHABLE_CURSOR, range(3)))
    returncode, output = run_model(directory, jar, MODEL.stem)
    log = directory / 'tlc.log'
    if returncode != 0 or 'Model checking completed. No error has been found.' not in output:
        raise ValueError(f'{NAME}: reachability failed, see {log}')
    generated, distinct = complete_state_counts(output, log)
    print(f'{NAME}: reached {distinct} distinct scheduling states ({generated} generated)', flush=True)
    return dict(generated_states=generated, distinct_states=distinct, max_cursor=REACHABLE_CURSOR,
                config_sha256=digest(configuration), log_sha256=digest(log))


def controls(rows):
    first = next(index for index, row in enumerate(rows) if row['kind'] == 'submit')
    wrong = deepcopy(rows)
    wrong[first]['scheduled'] = wrong[first]['frame']
    yield 'changed-schedule', first, wrong

    stall = next(index for index, row in enumerate(rows) if row.get('code') == 'PREDICTION_STALL')
    retry, refusal = stall + 1, stall + 2
    first_value = rows[stall - 1]['value']
    if (rows[stall - 1]['kind'] != 'submit' or rows[retry] != rows[stall - 1] or rows[refusal]['kind'] != 'submit'
            or rows[refusal]['accepted'] or rows[refusal]['value'] == first_value):
        raise ValueError(f'{NAME}: missing accepted staged retry and refused substitution')
    wrong = deepcopy(rows)
    wrong[retry]['value'] = rows[refusal]['value']
    yield 'substituted-retry', retry, wrong


def verify_coverage(records):
    advances = [row for row in records if row['kind'] == ADVANCE]
    repairs = [(row, request) for row in advances for request in row['requests'] if request['kind'] == 'load']
    if (len(repairs) != 2 or [load['frame'] for _, load in repairs] != [EARLY_LOAD, WRAPPED_LOAD]
            or repairs[0][1]['state_bytes'] == repairs[1][1]['state_bytes']):
        raise ValueError(f'{NAME}: missing distinct LOADs for one snapshot slot')
    repair, _ = repairs[1]
    stalls = [row for row in advances if row['current_frame'] == STALL_FRAME and not row['advanced']]
    if (len(stalls) != 2 or stalls[0]['advance_code'] != 'PREDICTION_STALL' or stalls[1] != repair
            or repair['confirmed_frame'] != WRAPPED_LOAD - 1 or repair['completion_code'] != 'PREDICTION_STALL'
            or advances[-1]['current_frame'] != FRAMES or advances[-1]['confirmed_frame'] != FRAMES - 1):
        raise ValueError(f'{NAME}: missing full-window stall, repair-only batch or forward continuation')


def run_case(revision, directory, engine, jar):
    directory.mkdir(exist_ok=True)
    authored, original = case(revision)
    fixture = directory / 'scenario.json'
    fixture.write_text(json.dumps(authored, indent=2) + '\n')
    fixture_hash = digest(fixture)
    command = [str(engine), '--headless', '--path', str(ROOT), '--script', f'res://{OBSERVER}', '--',
               '--source-revision', revision, '--artifact', str(fixture.resolve())]
    expected, _ = expected_trace(authored, original)
    for index in (1, 2):
        stdout, stderr = execute(command, directory / f'godot-{index}.log')
        trace = parse_godot(stdout, stderr)
        check_observation(trace, expected, f'{NAME} repeat {index}')
    verify_coverage(trace['operations'])
    trace_file = directory / 'godot-trace.json'
    trace_file.write_text(json.dumps(trace, sort_keys=True) + '\n')
    rows = list(scheduling_rows(trace))
    observed = check_scheduling(rows, directory / 'observed', jar)
    controls_result = {label: check_scheduling(mutant, directory / label, jar, blocked_at=index)
                       for label, index, mutant in controls(rows)}
    reachability = check_reachability(directory / 'reachability', jar)
    require_unchanged(f'{NAME} scenario', fixture_hash, digest(fixture))
    return trace, dict(scenario_sha256=fixture_hash, godot_trace_sha256=digest(trace_file),
                       recovered_state_bytes=prefix_states(original)[-1].hex(), max_cursor=FRAMES, window=MAX_PREDICTION,
                       delay=DELAY, observed=observed, controls=controls_result, reachability=reachability)
