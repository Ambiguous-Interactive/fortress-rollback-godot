#!/usr/bin/env python3
"""Exhaust the bounded two-slot delivery schedules through the Godot session."""
from collections import Counter
from copy import deepcopy
from itertools import product
import json
from pathlib import Path

from launch import CACHE, ROOT, digest, executable_fingerprint, execute, git_identity, load_manifest, require_unchanged
from contract import checksum
from engine_path import resolve_engine
from receipt_arguments import OwnedReceiptParser
from sync_floor_corpus import INPUT_DELAY, INPUT_WIDTH, MAX_PREDICTION, PLAYERS, QUEUE_CAPACITY, simulate, state_bytes
from sync_floor_launch import parse_godot


OBSERVER = 'tests/oracle/sync_floor_trace.gd'
FRAMES = MAX_PREDICTION + 1
ADVANCE = 'advance_status'
CONFIRMED = 'read_confirmed'
INITIAL_STATE = state_bytes(0, 8173, 0, 0)
WRAPPED_INPUT_DELAY = 2


def scenario(revision, operations, input_delay=INPUT_DELAY):
    return dict(format=1, upstream_revision=revision, players=PLAYERS, max_prediction=MAX_PREDICTION,
                queue_capacity=QUEUE_CAPACITY, input_width=INPUT_WIDTH, input_delay=input_delay, operations=operations)


def receive(player, frame, original):
    return dict(kind='receive', player=player, frame=frame, bytes=f'{original[frame][player]:02x}')


def schedules(revision):
    prefixes = list(product((0, 1), repeat=2))
    for first, second, left, right in product(range(FRAMES), range(FRAMES), prefixes, prefixes):
        name = f'release-{first}-{second}-bits-{left[0]}{left[1]}-{right[0]}{right[1]}'
        original = [(1 + frame % 2, left[frame] if frame < 2 else 0, right[frame] if frame < 2 else 0) for frame in range(FRAMES)]
        operations = []
        for frame in range(FRAMES):
            operations.append(dict(kind='submit', player=0, frame=frame, bytes=f'{original[frame][0]:02x}'))
            if frame == MAX_PREDICTION and MAX_PREDICTION in (first, second):
                operations.append(dict(kind=ADVANCE))
            for player, release in enumerate((first, second), 1):
                if frame >= release:
                    for incoming in range(0 if frame == release else frame, frame + 1):
                        operations.append(receive(player, incoming, original))
            operations.append(dict(kind=ADVANCE))
        yield name, scenario(revision, operations), original


def warm_schedules(revision):
    """Begin with distinct confirmed nonzero rows, then withhold either remote suffix."""
    initial = (17, 29)
    releases = range(1, FRAMES + 1)
    for first, second, left, right in product(releases, releases, (False, True), (False, True)):
        name = f'warm-{first}-{second}-match-{int(left)}{int(right)}'
        remaining = (initial[0] if left else 0, initial[1] if right else 0)
        original = [(1 + frame % 2, *(initial if frame == 0 else remaining)) for frame in range(FRAMES)]
        operations = []
        for frame in range(FRAMES):
            operations.append(dict(kind='submit', player=0, frame=frame, bytes=f'{original[frame][0]:02x}'))
            for player, release in enumerate((first, second), 1):
                if frame == 0 or frame > release:
                    operations.append(receive(player, frame, original))
                elif frame == release:
                    operations.extend(receive(player, row, original) for row in range(1, frame + 1))
            operations.append(dict(kind=ADVANCE))
        if FRAMES in (first, second):
            # Both a pure stall and a repair-only batch can leave the last sample staged.
            for player, release in enumerate((first, second), 1):
                if release == FRAMES:
                    operations.extend(receive(player, row, original) for row in range(1, FRAMES))
            operations.append(dict(kind=ADVANCE))
        yield name, scenario(revision, operations), original


def wrapped_schedules(revision, input_delay=INPUT_DELAY):
    """Replay a warm repair, reuse the input ring, then exhaust a second prediction cut."""
    cut = QUEUE_CAPACITY + 2 + input_delay
    retry_frame = cut + MAX_PREDICTION - 1
    first_held = input_delay + 1
    reads = {0: (0,), QUEUE_CAPACITY: (0, QUEUE_CAPACITY), retry_frame: (retry_frame - QUEUE_CAPACITY, retry_frame)}
    if input_delay:
        reused = retry_frame - QUEUE_CAPACITY
        reads.update({input_delay: tuple(range(input_delay)), reused: (reused,)})
    for first, second, left, right in product(range(FRAMES), range(FRAMES), (False, True), (False, True)):
        name = f'wrapped-{first}-{second}-match-{int(left)}{int(right)}'
        local_samples = [1 + frame % 2 for frame in range(retry_frame + 3)]
        original = [(0, 0, 0)] * input_delay
        original += [(local_samples[frame - input_delay], 17 + frame, 29 + frame)
                     for frame in range(input_delay, len(local_samples))]
        before_cut = original[cut - 1]
        suffix = (before_cut[1] if left else 1, before_cut[2] if right else 2)
        for frame in range(cut, retry_frame + 1):
            original[frame] = (original[frame][0], *suffix)

        operations = []
        for frame, sample in enumerate(local_samples):
            operations.append(dict(kind='submit', player=0, frame=frame, bytes=f'{sample:02x}'))
            delayed = []
            for player, release in enumerate((first, second), 1):
                if frame < cut or frame > retry_frame:
                    if frame < input_delay or (player == 1 and frame == first_held):
                        continue
                    start = first_held if player == 1 and frame == first_held + 1 else frame
                elif release == FRAMES - 1:
                    if frame == retry_frame:
                        delayed.extend(receive(player, incoming, original) for incoming in range(cut, frame + 1))
                    continue
                elif frame < cut + release:
                    continue
                else:
                    start = cut if frame == cut + release else frame
                operations.extend(receive(player, incoming, original) for incoming in range(start, frame + 1))
            operations.append(dict(kind=ADVANCE))
            if delayed:
                operations.extend(delayed)
                operations.append(dict(kind=ADVANCE))

            operations.extend(dict(kind=CONFIRMED, player=player, frame=tag)
                              for player, tag in product(range(PLAYERS), reads.get(frame, ())))
        yield name, scenario(revision, operations, input_delay), original


def prefix_states(rows):
    states = [INITIAL_STATE]
    for row in rows:
        states.append(simulate(states[-1], row))
    return states


def callback(kind, frame, state, inputs=()):
    return dict(kind=kind, frame=frame, state_bytes=state.hex(), checksum=checksum(state), inputs=list(inputs))


def expected_trace(scenario, original):
    input_delay = scenario['input_delay']
    actual = [[] for _ in range(PLAYERS)]
    applied = []
    records, states = [], set()
    canonical = prefix_states(original)
    for index, operation in enumerate(scenario['operations']):
        kind = operation['kind']
        record = dict(index=index, **operation)
        records.append(record)
        if kind == CONFIRMED:
            samples = actual[operation['player']]
            frame = operation['frame']
            resident = max(0, len(samples) - QUEUE_CAPACITY) <= frame < len(samples)
            record['bytes'] = f'{samples[frame]:02x}' if resident else None
            continue
        if kind != ADVANCE:
            samples = actual[operation['player']]
            frame = operation['frame']
            if kind == 'submit':
                frame += input_delay
                record['scheduled'] = frame
                if operation['frame'] != len(applied):
                    raise ValueError('authored local sample is outside the current frame')
                if frame < len(samples):
                    same = int(operation['bytes'], 16) == samples[frame]
                    record.update(accepted=same, scheduled=frame if same else -1)
                    continue
            if not samples and frame == input_delay:
                samples.extend([0] * input_delay)
            if frame != len(samples):
                raise ValueError('noncontiguous authored delivery')
            samples.append(int(operation['bytes'], 16))
            record['accepted'] = True
            continue

        cursor = len(applied)
        frontier = min(map(len, actual)) - 1
        oldest = next((frame for frame, row in enumerate(applied)
                       if any(frame < len(samples) and samples[frame] != row[player] for player, samples in enumerate(actual))), -1)
        blocked = cursor - max(0, frontier) >= MAX_PREDICTION
        requests = []
        if oldest >= 0 or not blocked:
            start = oldest if oldest >= 0 else cursor
            state = prefix_states(applied[:start])[-1]
            if oldest >= 0:
                requests.append(callback('load', start, state))
            del applied[start:]
            stop = cursor if blocked else cursor + 1
            for frame in range(start, stop):
                if frame != oldest:
                    requests.append(callback('save', frame, state))
                known = [frame < len(samples) for samples in actual]
                row = tuple(samples[frame] if known[player] else (samples[-1] if samples else 0) for player, samples in enumerate(actual))
                inputs = [dict(player=player, bytes=f'{value:02x}', status='confirmed' if known[player] else 'predicted')
                          for player, value in enumerate(row)]
                state = simulate(state, row)
                applied.append(row)
                requests.append(callback('advance', frame, state, inputs))
                if frame <= frontier and state != canonical[frame + 1]:
                    raise ValueError(f'canonical prefix diverges at frame {frame}')

        completion = ('PREDICTION_STALL' if blocked else 'OK') if requests else None
        record.update(advanced=not blocked, advance_code='READY' if requests else 'PREDICTION_STALL', completion_code=completion,
                      confirmed_frame=frontier, current_frame=len(applied), pending_before=oldest, pending_after=-1, requests=requests)
        states.add((tuple(map(tuple, actual)), tuple(applied)))
    if applied != original:
        raise ValueError('schedule ended without the uninterrupted input prefix')
    return dict(format=1, operations=records), states


def check_trace(trace, expected, name):
    if not isinstance(trace, dict) or set(trace) != {'format', 'operations'} or type(trace['format']) is not int or trace['format'] != 1:
        raise ValueError(f'{name}: invalid trace envelope')
    records = trace['operations']
    if not isinstance(records, list) or len(records) != len(expected['operations']):
        raise ValueError(f'{name}: missing or extra operations')
    for index, (observed, wanted) in enumerate(zip(records, expected['operations'], strict=True)):
        if not isinstance(observed, dict) or set(observed) != set(wanted):
            raise ValueError(f'{name}: operation {index}: wrong fields')
        for field in wanted:
            if json.dumps(observed[field], sort_keys=True) != json.dumps(wanted[field], sort_keys=True):
                raise ValueError(f'{name}: operation {index}: {field} expected {wanted[field]!r}, observed {observed[field]!r}')


def cold_controls(trace):
    records = trace['operations']
    stalled = next(row for row in records if row.get('advance_code') == 'PREDICTION_STALL')
    corrected = next(row for row in records if row.get('pending_before', -1) >= 0)
    speculative = next(row for row in records if row.get('advanced') and row['confirmed_frame'] == -1)
    return (
        ('advanced_while_full', stalled, 'advance_code', lambda row: row.update(advance_code='READY')),
        ('early_confirmation', speculative, 'confirmed_frame', lambda row: row.update(confirmed_frame=0)),
        ('wrong_load', corrected, 'requests', lambda row: row['requests'][0].update(frame=row['pending_before'] + 1)),
        ('missing_callback', corrected, 'requests', lambda row: row['requests'].pop(1)),
        ('wrong_predicted_byte', speculative, 'requests', lambda row: row['requests'][-1]['inputs'][1].update(bytes='01')),
    )


def warm_controls(trace):
    # This schedule corrects the first remote's prediction at the stall boundary
    # while the second remote still withholds its suffix.
    prediction = next(row for row in trace['operations'] if row.get('current_frame') == 2)
    repair = next(row for row in trace['operations'] if row.get('advance_code') == 'READY' and not row['advanced'])
    return (
        ('neutralized_warm_prediction', prediction, 'requests', lambda row: row['requests'][-1]['inputs'][1].update(bytes='00')),
        ('advance_during_repair_only', repair, 'advanced', lambda row: row.update(advanced=True)),
    )


def wrapped_controls(trace):
    records = trace['operations']
    before, after = (row for row in records if row.get('pending_before', -1) >= 0)
    old_snapshot = before['requests'][0]
    new_snapshot = after['requests'][0]
    distance = new_snapshot['frame'] - old_snapshot['frame']
    if (old_snapshot['kind'] != 'load' or new_snapshot['kind'] != 'load'
            or distance <= 0 or distance % (MAX_PREDICTION + 1) != 0
            or old_snapshot['state_bytes'] == new_snapshot['state_bytes']):
        raise ValueError('missing same-slot rollback snapshot reuse')

    def stale_load(record):
        record['requests'][0].update(state_bytes=old_snapshot['state_bytes'], checksum=old_snapshot['checksum'])

    outcomes = [('stale_wrapped_load', after, 'requests', stale_load)]
    reused_slots = [(old, new) for old, new in zip(records, records[1:])
                    if old['kind'] == new['kind'] == CONFIRMED and old['player'] == new['player'] == 1
                    and new['frame'] == old['frame'] + QUEUE_CAPACITY]
    for name, (old, new) in zip(('stale_wrapped_input_tag', 'stale_refilled_input_tag'), reused_slots, strict=True):
        if old['bytes'] is not None or new['bytes'] is None:
            raise ValueError('missing confirmed input slot reuse')
        outcomes.append((name, old, 'bytes', lambda row, value=new['bytes']: row.update(bytes=value)))
    return outcomes


def delayed_controls(trace):
    operations = trace['operations']
    first_submit = next(row for row in operations if row['kind'] == 'submit')
    first_advance = next(row for row in operations if row['kind'] == ADVANCE)
    padding = next(row for row in operations if row['kind'] == CONFIRMED and row['player'] == 1 and row['frame'] == WRAPPED_INPUT_DELAY - 1)
    return (
        ('scheduled_without_delay', first_submit, 'scheduled', lambda row: row.update(scheduled=row['frame'])),
        ('sample_replaces_neutral_prefill', first_advance, 'requests',
         lambda row: row['requests'][-1]['inputs'][0].update(bytes=first_submit['bytes'])),
        ('missing_remote_padding', padding, 'bytes', lambda row: row.update(bytes=None)),
        *wrapped_controls(trace),
    )


def controls(trace, name, mutations):
    outcomes = {}
    for control, row, field, mutate in mutations:
        mutant = deepcopy(trace)
        index = row['index']
        mutate(mutant['operations'][index])
        try:
            check_trace(mutant, trace, name)
        except ValueError as error:
            prefix = f'{name}: operation {index}: {field} expected '
            if not str(error).startswith(prefix):
                raise
            outcomes[control] = {'operation': index, 'field': field}
        else:
            raise ValueError(f'{name}: accepted {control}')
    return outcomes


def matching_release_sizes(operations):
    cursor = 0
    late_slots = set()
    for row in operations:
        if row['kind'] == 'receive' and row['frame'] < cursor:
            late_slots.add(row['player'])
        elif row['kind'] == ADVANCE:
            if late_slots and row['advanced'] and all(request['kind'] != 'load' for request in row['requests']):
                yield len(late_slots)
            late_slots.clear()
            cursor = row['current_frame']


def source_hashes():
    files = [ROOT / OBSERVER, ROOT / 'docs/reference/pins.json',
             *(ROOT / 'addons/fortress_rollback/core').glob('*.gd'),
             *(ROOT / 'scripts/oracle').glob('*.py'), *(ROOT / 'scripts/reference').glob('*.py')]
    return {str(path.relative_to(ROOT)): digest(path) for path in sorted(files)}


def run_profile(engine, revision, output, authored, controls_by_case, prefix=''):
    artifact = output / f'{prefix}schedules.json'
    artifact.write_text(json.dumps(dict(format=1, cases=[dict(name=name, scenario=scenario) for name, scenario, _ in authored])) + '\n')
    artifact_hash = digest(artifact)
    command = [str(engine), '--headless', '--path', str(ROOT), '--script', f'res://{OBSERVER}', '--',
               '--source-revision', revision, '--bundle', str(artifact.resolve())]
    observed = []
    for repeat in (1, 2):
        stdout, stderr = execute(command, output / f'{prefix}godot-{repeat}.log')
        result = parse_godot(stdout, stderr)
        if (not isinstance(result, dict) or set(result) != {'format', 'cases'} or type(result['format']) is not int or result['format'] != 1
                or not isinstance(result['cases'], list) or len(result['cases']) != len(authored)):
            raise ValueError(f'repeat {repeat}: invalid prediction bundle result')
        observed.append(result['cases'])

    states = set()
    matches = Counter()
    attempts = stalls = loads = 0
    repair_only = warm_predictions = 0
    outcomes = {}
    for (name, scenario, original), first, second in zip(authored, *observed, strict=True):
        expected, reached = expected_trace(scenario, original)
        for repeat, entry in enumerate((first, second), 1):
            if not isinstance(entry, dict) or set(entry) != {'name', 'trace'} or entry['name'] != name:
                raise ValueError(f'repeat {repeat}: missing or reordered case {name}')
            check_trace(entry['trace'], expected, name)
        trace = first['trace']
        states.update(reached)
        advances = [row for row in trace['operations'] if row['kind'] == ADVANCE]
        attempts += len(advances)
        stalls += sum(not row['advanced'] for row in advances)
        repair_only += sum(not row['advanced'] and bool(row['requests']) for row in advances)
        warm_predictions += sum(
            any(sample['status'] == 'predicted' and sample['bytes'] != '00' for sample in request['inputs'])
            for row in advances for request in row['requests'])
        loads += sum(request['kind'] == 'load' for row in advances for request in row['requests'])
        matches.update(matching_release_sizes(trace['operations']))
        if name in controls_by_case:
            outcomes.update(controls(trace, name, controls_by_case[name](trace)))
    counts = dict(cases=len(authored), advance_attempts=attempts, stalls=stalls, loads=loads, distinct_advance_states=len(states),
                  matching_single_slot_releases=matches[1], matching_two_slot_releases=matches[2],
                  repair_only_attempts=repair_only, warm_prediction_callbacks=warm_predictions)
    path = output / f'{prefix}godot-traces.json'
    path.write_text(json.dumps(dict(format=1, cases=observed[0]), sort_keys=True) + '\n')
    require_unchanged('prediction schedules', artifact_hash, digest(artifact))
    print(f'prediction exploration: {counts}, {len(outcomes)} controls passed', flush=True)
    return dict(**counts, schedules_sha256=artifact_hash, traces_sha256=digest(path), controls=outcomes)


def require_coverage(profile, result, expected, control_count):
    counts = tuple(value for key, value in result.items() if key not in ('schedules_sha256', 'traces_sha256', 'controls'))
    if counts != expected or len(result['controls']) != control_count:
        raise ValueError(f'incomplete {profile} prediction coverage: {counts}')


def run(args):
    receipt = args.output / 'receipt.json'
    receipt.unlink(missing_ok=True)
    identity = git_identity()
    sources = source_hashes()
    revision = load_manifest()['sources']['fortress']['revision']
    engine = resolve_engine(args.godot)
    engine_hash = executable_fingerprint(engine)
    startup = run_profile(engine, revision, args.output, [*schedules(revision), *warm_schedules(revision)], {
        'release-4-4-bits-10-01': cold_controls, 'warm-4-5-match-00': warm_controls,
    })
    require_coverage('startup', startup, (500, 2680, 180, 485, 146, 220, 11, 4, 284), 7)
    wrapped = run_profile(engine, revision, args.output, list(wrapped_schedules(revision)), {
        'wrapped-4-4-match-00': wrapped_controls,
    }, prefix='wrapped-')
    require_coverage('wrapped', wrapped, (100, 1736, 36, 176, 55, 60, 4, 4, 384), 3)
    delayed = run_profile(engine, revision, args.output, list(wrapped_schedules(revision, WRAPPED_INPUT_DELAY)), {
        'wrapped-4-4-match-00': delayed_controls,
    }, prefix='delayed-')
    require_coverage('delayed', delayed, (100, 1936, 36, 176, 57, 60, 4, 4, 384), 6)
    version, _ = execute([str(engine), '--version'], args.output / 'engine-version.log')
    require_unchanged('prediction sources', sources, source_hashes())
    require_unchanged('prediction engine', engine_hash, executable_fingerprint(engine))
    require_unchanged('repository identity', identity, git_identity())
    receipt.write_text(json.dumps({'format': 2, 'passed': True, 'complete': True, **identity, **startup, 'wrapped': wrapped, 'delayed': delayed,
                                   'upstream_revision': revision, 'engine': version.strip(), 'engine_sha256': engine_hash['sha256'],
                                   'engine_identity': engine_hash,
                                   'fresh_processes_per_profile': 2, 'source_sha256': sources}, indent=2) + '\n')


def main():
    parser = OwnedReceiptParser(description=__doc__, receipt='receipt.json')
    parser.add_argument('--godot', required=True)
    parser.add_argument('--output', type=Path, default=CACHE / 'results/prediction-exhaustive')
    args = parser.parse_args()
    with parser.claim_output(args.output):
        run(args)


if __name__ == '__main__':
    main()
