#!/usr/bin/env python3
"""Project an observed exact-window correction onto the pinned Rollback model."""
from copy import deepcopy
import json
from pathlib import Path

from launch import CACHE, ROOT, digest, execute, git_identity, load_manifest, require_unchanged, sources
from contract import checksum, fields, hex_bytes, integer
from engine_path import resolve_engine
from receipt_arguments import OwnedReceiptParser
from sync_floor_corpus import simulate, state_bytes
from sync_floor_launch import parse_godot
from tlc_artifact import ARTIFACT, ensure_jar
from tlc_trace import check_trace


MODEL = ROOT / 'scripts/oracle/tla/RollbackObservedTrace.tla'
OBSERVER = 'tests/oracle/sync_floor_trace.gd'
WINDOW = 4
PLAYERS = 3


def scenario(revision):
    def row(kind, player, frame, value):
        return {'kind': kind, 'player': player, 'frame': frame, 'bytes': f'{value:02x}'}

    operations = []
    for frame in range(WINDOW + 1):
        if frame == WINDOW:
            operations.extend(row('receive', 1, past, 1) for past in range(WINDOW + 1))
        operations.extend((row('submit', 0, frame, frame % 2), row('receive', 2, frame, 1), {'kind': 'advance'}))
    return {'format': 1, 'upstream_revision': revision, 'players': PLAYERS, 'max_prediction': WINDOW, 'queue_capacity': 9,
            'input_width': 1, 'input_delay': 0, 'operations': operations}


def project(trace, submitted):
    fields(trace, 'format operations', 'rollback trace')
    integer(trace['format'], 1, 1, 'rollback trace format')
    rows = []
    cursor = 0
    canonical = state_bytes(0, 8173, 0, 0)
    saved = {}
    for index, (operation, record) in enumerate(zip(submitted['operations'], trace['operations'], strict=True)):
        kind = operation['kind']
        integer(record['index'], index, index, 'rollback record index')
        if record['kind'] != kind:
            raise ValueError(f'rollback operation {index}: observed kind mismatch')
        if kind != 'advance':
            fields(record, 'index kind player frame bytes accepted' + (' scheduled' if kind == 'submit' else ''), 'rollback input operation')
            for key in ('player', 'frame'):
                integer(record[key], operation[key], operation[key], f'rollback input {key}')
            if record['bytes'] != operation['bytes'] or record['accepted'] is not True:
                raise ValueError(f'rollback operation {index}: input receipt mismatch')
            if kind == 'submit':
                integer(record['scheduled'], operation['frame'], operation['frame'], 'rollback input scheduling')
            rows.append(dict(kind=kind, frame=record['frame'], player=record['player'] + 1, cursor=cursor, value=int(record['bytes'], 16)))
            continue
        fields(record, 'index kind advanced confirmed_frame requests', 'rollback advance operation')
        if record['advanced'] is not True:
            raise ValueError(f'rollback operation {index}: batch refused')
        expected = [('save', cursor), ('advance', cursor)]
        if cursor == WINDOW:
            expected = [('load', 0), ('advance', 0)]
            expected += [(action, frame) for frame in range(1, WINDOW + 1) for action in ('save', 'advance')]
        for (action, frame), request in zip(expected, record['requests'], strict=True):
            fields(request, 'kind frame state_bytes checksum inputs', 'rollback request')
            integer(request['frame'], frame, frame, 'rollback request frame')
            hex_bytes(request['state_bytes'], 16, 'rollback request state')
            hex_bytes(request['checksum'], 16, 'rollback request checksum')
            if request['kind'] != action or (action != 'advance' and request['inputs'] != []):
                raise ValueError(f'rollback operation {index}: request kind or inputs')
            values, confirmed = [], []
            if action == 'load':
                rows.append(dict(kind='start', frame=frame, cursor=cursor))
                cursor = frame
                canonical = saved[frame]
            elif action == 'save':
                saved[frame] = canonical
            else:
                for player, item in zip(range(PLAYERS), request['inputs'], strict=True):
                    fields(item, 'player bytes status', 'rollback input view')
                    integer(item['player'], player, player, 'rollback input order')
                    if item['bytes'] not in ('00', '01') or item['status'] not in ('confirmed', 'predicted'):
                        raise ValueError(f'rollback operation {index}: invalid binary input view')
                    value = int(item['bytes'], 16)
                    values.append(value)
                    actual = item['status'] == 'confirmed'
                    confirmed.append(actual)
                    if not actual:
                        rows.append(dict(kind='predict', frame=frame, player=player + 1, value=value, cursor=cursor))
                canonical = simulate(canonical, values)
                cursor += 1
            if canonical.hex() != request['state_bytes'] or checksum(canonical) != request['checksum']:
                raise ValueError(f'rollback operation {index}: {action} canonical bytes at frame {frame}')
            rows.append(dict(kind=action, frame=frame, cursor=cursor, values=values, confirmed=confirmed))
        expected_confirmation = WINDOW if cursor == WINDOW + 1 else -1
        integer(record['confirmed_frame'], expected_confirmation, expected_confirmation, 'rollback confirmed frontier')
        rows.append(dict(kind='confirmed', frame=record['confirmed_frame'], cursor=cursor))
    uninterrupted = state_bytes(0, 8173, 0, 0)
    for frame in range(WINDOW + 1):
        uninterrupted = simulate(uninterrupted, [frame % 2, 1, 1])
    if canonical != uninterrupted or cursor != WINDOW + 1 or sum(row['kind'] == 'predict' for row in rows) != WINDOW:
        raise ValueError('rollback witness missed speculation or corrected continuation')
    return rows, canonical.hex()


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


def check(rows, directory, jar, upstream, *, failure_at=None):
    config = ('INIT TraceInit\nNEXT TraceNext\nCONSTANTS NUM_PLAYERS = 3\nMAX_PREDICTION = 4\n'
              'MAX_FRAME = 5\nNULL_FRAME = 999\nINVARIANT SafetyInvariant\n')
    consumed = len(rows) if failure_at is None else failure_at
    result = check_trace(directory, jar, upstream, MODEL, ('RollbackObservedRows.tla', render_rows(rows)), config,
                         consumed=consumed, blocked=failure_at is not None)
    if failure_at is None:
        print(f'rollback model consumed all {consumed} transitions ({result["distinct_states"]} distinct states)', flush=True)
    else:
        print(f'rollback model rejected wrong-target LOAD at transition {consumed + 1}', flush=True)
    return result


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
    paths = sorted([MODEL, ROOT / OBSERVER, ROOT / 'docs/reference/pins.json',
                    *(ROOT / 'addons/fortress_rollback/core').glob('*.gd'),
                    *(ROOT / 'scripts/oracle').glob('*.py'), *(ROOT / 'scripts/reference').glob('*.py')])
    source_hashes = {str(path.relative_to(ROOT)): digest(path) for path in paths}
    tool_hashes = {'engine_sha256': digest(engine), 'tlc_sha256': digest(jar), 'upstream_model_sha256': digest(upstream)}
    inputs = scenario(revision)
    fixture = args.output / 'scenario.json'
    fixture.write_text(json.dumps(inputs, indent=2) + '\n')
    command = [str(engine), '--headless', '--path', str(ROOT), '--script', f'res://{OBSERVER}',
               '--', '--source-revision', revision, '--artifact', str(fixture.resolve())]
    traces, projections = [], []
    for index in (1, 2):
        stdout, stderr = execute(command, args.output / f'godot-{index}.log')
        traces.append(parse_godot(stdout, stderr))
        projections.append(project(traces[-1], inputs))
    if traces[0] != traces[1]:
        raise ValueError('rollback observer diverged on repeat')
    trace_file = args.output / 'godot-trace.json'
    trace_file.write_text(json.dumps(traces[0], indent=2) + '\n')
    rows, recovered = projections[0]
    accepted = check(rows, args.output / 'observed', jar, upstream)
    bad = deepcopy(rows)
    load = next(index for index, row in enumerate(rows) if row['kind'] == 'load')
    bad[load].update(frame=1, cursor=1)
    rejected = check(bad, args.output / 'wrong-target', jar, upstream, failure_at=load)
    version, _ = execute([str(engine), '--version'], args.output / 'engine-version.log')
    java, java_stderr = execute(['java', '-version'], args.output / 'java-version.log')
    require_unchanged('rollback model sources', source_hashes, {str(path.relative_to(ROOT)): digest(path) for path in paths})
    require_unchanged('rollback model tools', tool_hashes,
                      {'engine_sha256': digest(engine), 'tlc_sha256': digest(jar), 'upstream_model_sha256': digest(upstream)})
    require_unchanged('repository', identity, git_identity())
    receipt.write_text(json.dumps({'format': 1, 'passed': True, 'complete': True, **identity, **tool_hashes,
                                   'upstream_revision': revision, 'source_sha256': source_hashes,
                                   'engine': version.strip(), 'java': (java + java_stderr).strip(), 'repeat_equal': True,
                                   'confirmed_frame': WINDOW, 'recovered_state_bytes': recovered,
                                   'scenario_sha256': digest(fixture), 'godot_trace_sha256': digest(trace_file),
                                   'observed': accepted, 'wrong_target': rejected}, indent=2) + '\n')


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
