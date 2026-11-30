#!/usr/bin/env python3
"""Project observed rollback episodes onto the pinned Rollback model."""
from copy import deepcopy
import json
from pathlib import Path

import rollback_delay
from launch import CACHE, ROOT, digest, executable_fingerprint, execute, git_identity, load_manifest, require_unchanged, sources
from engine_path import resolve_engine
from receipt_arguments import OwnedReceiptParser
from prediction_exhaustive import ADVANCE, OBSERVER, check_trace as check_observation, expected_trace, prefix_states, receive, scenario
from sync_floor_corpus import MAX_PREDICTION, PLAYERS
from sync_floor_launch import parse_godot
from tlc_artifact import ARTIFACT, ensure_jar
from tlc_trace import check_trace


MODEL = ROOT / 'scripts/oracle/tla/RollbackObservedTrace.tla'
EXACT_WINDOW = 'exact-window'
CONFIRMED_PREFIX = 'confirmed-prefix-recovery'


def schedules(revision):
    cold_rows = [(frame % 2, 1, 1) for frame in range(MAX_PREDICTION + 1)]
    warm_rows = [(frame % 2, int(frame >= 1), int(frame < 3)) for frame in range(7)]
    for name, original, delayed, repairs in (
        (EXACT_WINDOW, cold_rows, {1: range(0, 4)}, [(0, 4)]),
        (CONFIRMED_PREFIX, warm_rows, {1: range(1, 2), 2: range(3, 6)}, [(1, 1), (3, 3)]),
    ):
        def arrivals(player, frame):
            held = delayed.get(player, range(0))
            if frame in held:
                return
            incoming = range(held.start, frame + 1) if frame == held.stop else (frame,)
            yield from (receive(player, sent, original) for sent in incoming)

        operations = []
        for frame, values in enumerate(original):
            operations.extend((*arrivals(1, frame), dict(kind='submit', player=0, frame=frame, bytes=f'{values[0]:02x}'),
                               *arrivals(2, frame), dict(kind=ADVANCE)))
        yield name, scenario(revision, operations), original, repairs


def project(trace):
    rows, repairs = [], []
    cursor = 0
    for record in trace['operations']:
        kind = record['kind']
        if kind != ADVANCE:
            rows.append(dict(kind=kind, frame=record['frame'], player=record['player'] + 1, cursor=cursor, value=int(record['bytes'], 16)))
            continue
        resume_at = cursor
        rollback_depth = 0
        for request in record['requests']:
            action, frame = request['kind'], request['frame']
            values, confirmed = [], []
            if action == 'load':
                rollback_depth = resume_at - frame
                repairs.append((frame, rollback_depth))
                rows.append(dict(kind='start', frame=frame, cursor=cursor))
                cursor = frame
            elif action == 'advance':
                for item in request['inputs']:
                    value = int(item['bytes'], 16)
                    values.append(value)
                    actual = item['status'] == 'confirmed'
                    confirmed.append(actual)
                    # Resimulation reuses the prediction already recorded on the first pass.
                    if not actual and frame >= resume_at:
                        rows.append(dict(kind='predict', frame=frame, player=item['player'] + 1, value=value, cursor=cursor))
                cursor += 1
            rows.append(dict(kind=action, frame=frame, cursor=cursor, values=values, confirmed=confirmed))
            if action == 'advance' and cursor == resume_at and 0 < rollback_depth < MAX_PREDICTION:
                rows.append(dict(kind='resume', frame=cursor, cursor=cursor))
        rows.append(dict(kind='confirmed', frame=record['confirmed_frame'], cursor=cursor))
    return rows, repairs


def render_rows(rows):
    entries = []
    for row in rows:
        values = ', '.join(map(str, row.get('values', [])))
        statuses = ', '.join('TRUE' if actual else 'FALSE' for actual in row.get('confirmed', []))
        frame = row['frame'] if row['frame'] >= 0 else 999
        entries.append(f'[kind |-> "{row["kind"]}", frame |-> {frame}, cursor |-> {row["cursor"]}, player |-> {row.get("player", 0)}, '
                       f'value |-> {row.get("value", 0)}, values |-> <<{values}>>, confirmed |-> <<{statuses}>>]')
    joined = ',\n    '.join(entries)
    return f'---- MODULE RollbackObservedRows ----\nRows == <<\n    {joined}\n>>\n====\n'


def check(rows, directory, jar, upstream, frames, *, failure_at=None):
    config = (f'INIT TraceInit\nNEXT TraceNext\nCONSTANTS NUM_PLAYERS = {PLAYERS}\nMAX_PREDICTION = {MAX_PREDICTION}\n'
              f'MAX_FRAME = {frames}\nNULL_FRAME = 999\nINVARIANTS SafetyInvariant TypeInvariant\n')
    consumed = len(rows) if failure_at is None else failure_at
    result = check_trace(directory, jar, upstream, MODEL, ('RollbackObservedRows.tla', render_rows(rows)), config,
                         consumed=consumed, blocked=failure_at is not None)
    label = f'{directory.parent.name}/{directory.name}'
    if failure_at is None:
        print(f'{label}: consumed all {consumed} transitions ({result["distinct_states"]} distinct states)', flush=True)
    else:
        print(f'{label}: rejected transition {consumed + 1} after {consumed} valid transitions', flush=True)
    return result


def controls(rows, name):
    if name == EXACT_WINDOW:
        load = next(index for index, row in enumerate(rows) if row['kind'] == 'load')
        wrong_load = deepcopy(rows)
        wrong_load[load].update(frame=1, cursor=1)
        yield 'wrong-load', load, wrong_load
        return

    start = next(index for index, row in enumerate(rows) if row['kind'] == 'start')
    wrong_target = deepcopy(rows)
    wrong_target[start]['frame'] = 0
    yield 'wrong-start-target', start, wrong_target

    resume = next(index for index, row in enumerate(rows) if row['kind'] == 'resume')
    too_early = next(index for index in range(start, resume) if rows[index]['kind'] == 'advance')
    early_resume = deepcopy(rows)
    early_resume.pop(resume)
    early_resume.insert(too_early, dict(kind='resume', frame=1, cursor=1))
    yield 'early-resume', too_early, early_resume


def run_case(name, authored, original, expected_repairs, directory, engine, jar, upstream):
    directory.mkdir(exist_ok=True)
    fixture = directory / 'scenario.json'
    fixture.write_text(json.dumps(authored, indent=2) + '\n')
    fixture_hash = digest(fixture)
    expected, _ = expected_trace(authored, original)
    command = [str(engine), '--headless', '--path', str(ROOT), '--script', f'res://{OBSERVER}', '--',
               '--source-revision', authored['upstream_revision'], '--artifact', str(fixture.resolve())]
    traces = []
    for index in (1, 2):
        stdout, stderr = execute(command, directory / f'godot-{index}.log')
        trace = parse_godot(stdout, stderr)
        check_observation(trace, expected, f'{name} repeat {index}')
        traces.append(trace)
    rows, repairs = project(traces[0])
    final = traces[0]['operations'][-1]
    if repairs != expected_repairs or final['confirmed_frame'] != len(original) - 1:
        raise ValueError(f'{name}: incomplete rollback and confirmation coverage: {repairs}')
    trace_file = directory / 'godot-trace.json'
    trace_file.write_text(json.dumps(traces[0], indent=2) + '\n')
    accepted = check(rows, directory / 'observed', jar, upstream, len(original))
    rejected = {label: check(changed, directory / label, jar, upstream, len(original), failure_at=index)
                for label, index, changed in controls(rows, name)}
    require_unchanged(f'{name} scenario', fixture_hash, digest(fixture))
    return {'confirmed_frame': final['confirmed_frame'], 'repairs': [{'load': load, 'depth': depth} for load, depth in repairs],
            'recovered_state_bytes': prefix_states(original)[-1].hex(), 'scenario_sha256': fixture_hash,
            'godot_trace_sha256': digest(trace_file), 'observed': accepted, 'controls': rejected}


def run(args):
    receipt = args.output / 'receipt.json'
    receipt.unlink(missing_ok=True)
    identity = git_identity()
    manifest = load_manifest()
    fortress = manifest['sources']['fortress']
    revision = fortress['revision']
    upstream = sources({**manifest, 'sources': {'fortress': fortress}}, offline=args.offline)['fortress'] / 'specs/tla/Rollback.tla'
    artifact = manifest['artifacts'][ARTIFACT]
    jar = args.tlc_jar.resolve()
    ensure_jar(jar, ROOT / artifact['repository_path'], artifact['digest'])
    engine = resolve_engine(args.godot)
    paths = sorted([MODEL, rollback_delay.MODEL, rollback_delay.ADAPTER, ROOT / OBSERVER, ROOT / 'docs/reference/pins.json',
                    *(ROOT / 'addons/fortress_rollback/core').glob('*.gd'),
                    *(ROOT / 'scripts/oracle').glob('*.py'), *(ROOT / 'scripts/reference').glob('*.py')])
    source_hashes = {str(path.relative_to(ROOT)): digest(path) for path in paths}
    engine_identity = executable_fingerprint(engine)
    tool_hashes = {'engine_sha256': engine_identity['sha256'], 'tlc_sha256': digest(jar), 'upstream_model_sha256': digest(upstream)}
    cases = {name: run_case(name, authored, original, repairs, args.output / name, engine, jar, upstream)
             for name, authored, original, repairs in schedules(revision)}
    delayed, evidence = rollback_delay.run_case(revision, args.output / rollback_delay.NAME, engine, jar)
    projected, deferred = rollback_delay.pinned_projection(delayed)
    rows, repairs = project(projected)
    evidence['pinned_projection'] = check(rows, args.output / rollback_delay.NAME / 'pinned', jar, upstream, rollback_delay.FRAMES)
    evidence['pinned_projection']['deferred_inputs'] = deferred
    if repairs != [(rollback_delay.EARLY_LOAD, 1), (rollback_delay.WRAPPED_LOAD, MAX_PREDICTION - 1)]:
        raise ValueError(f'{rollback_delay.NAME}: unexpected projected recovery {repairs}')
    evidence['repairs'] = [{'load': load, 'depth': depth} for load, depth in repairs]
    cases[rollback_delay.NAME] = evidence
    version, _ = execute([str(engine), '--version'], args.output / 'engine-version.log')
    java, java_stderr = execute(['java', '-version'], args.output / 'java-version.log')
    require_unchanged('rollback model sources', source_hashes, {str(path.relative_to(ROOT)): digest(path) for path in paths})
    require_unchanged('rollback model tools', tool_hashes,
                      {'engine_sha256': digest(engine), 'tlc_sha256': digest(jar), 'upstream_model_sha256': digest(upstream)})
    require_unchanged('rollback engine identity', engine_identity, executable_fingerprint(engine))
    require_unchanged('repository', identity, git_identity())
    receipt.write_text(json.dumps({'format': 3, 'passed': True, 'complete': True, **identity, **tool_hashes,
                                   'upstream_revision': revision, 'source_sha256': source_hashes,
                                   'engine': version.strip(), 'java': (java + java_stderr).strip(),
                                   'fresh_processes_per_case': 2, 'cases': cases}, indent=2) + '\n')


def main():
    parser = OwnedReceiptParser(description=__doc__, receipt='receipt.json')
    parser.add_argument('--godot', required=True)
    parser.add_argument('--offline', action='store_true')
    parser.add_argument('--tlc-jar', type=Path, default=CACHE / 'tla2tools.jar')
    parser.add_argument('--output', type=Path, default=CACHE / 'results/rollback-formal')
    args = parser.parse_args()
    with parser.claim_output(args.output):
        run(args)


if __name__ == '__main__':
    main()
