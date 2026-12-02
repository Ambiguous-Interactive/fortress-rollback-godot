#!/usr/bin/env python3
"""Check Godot pacing transitions against the pinned window and aggregation models."""
from copy import deepcopy
import json
from pathlib import Path

from contract import fields, integer
from launch import CACHE, ROOT, digest, executable_fingerprint, execute, git_identity, load_manifest, require_unchanged, sources
from engine_path import resolve_engine
from receipt_arguments import OwnedReceiptParser
from source_wire import decode_trace
from tlc_artifact import ARTIFACT, ensure_jar
from tlc_trace import check_trace


MODEL = ROOT / 'scripts/oracle/tla/PacingObservedTrace.tla'
OBSERVER = 'tests/oracle/pacing_trace.gd'
WINDOW = 2
MAX_FRAME = 67
MAX_ADVANTAGE = 16
THRESHOLD = 3
COOLDOWN = 60
FIRST_ADVICE = 4
BOUNDARY = FIRST_ADVICE + COOLDOWN

CONFIG = f'''INIT TraceInit
NEXT TraceNext
CONSTANTS
    NUM_PEERS = 2
    WINDOW_SIZE = {WINDOW}
    MAX_FRAME = {MAX_FRAME}
    MAX_ADVANTAGE = {MAX_ADVANTAGE}
    NULL_FRAME = 999
    MIN_RECOMMENDATION = {THRESHOLD}
    COOLDOWN = {COOLDOWN}
INVARIANT TraceInvariant
'''


def bounded_tuple(value, size, low, high, label):
    if type(value) is not list or len(value) != size:
        raise ValueError(f'{label}: wrong tuple size')
    for item in value:
        integer(item, low, high, label)


def parse_godot(stdout, stderr):
    if any(marker in stdout + stderr for marker in ('SCRIPT ERROR:', 'ERROR:', 'Parse Error:')):
        raise ValueError('pacing: Godot engine error')
    prefix = 'FORTRESS_PACING_RESULT '
    records = [decode_trace(line[len(prefix):]) for line in stdout.splitlines() if line.startswith(prefix)]
    if len(records) != 1 or type(records[0]) is not list or len(records[0]) != MAX_FRAME + 3:
        raise ValueError('pacing: incomplete observation')
    rows = records[0]
    for index, row in enumerate(rows):
        label = f'pacing row {index}'
        fields(row, 'kind target frame peers aggregate diagnostic_aggregate advice dropped', label)
        if row['kind'] not in ('initial', 'step', 'depart'):
            raise ValueError(f'{label}: unsupported operation')
        integer(row['target'], 0, 2, label)
        integer(row['frame'], 0, MAX_FRAME, label)
        for field in ('aggregate', 'diagnostic_aggregate'):
            integer(row[field], -MAX_ADVANTAGE, MAX_ADVANTAGE, label)
        for field, low, high in (('advice', 1, MAX_ADVANTAGE), ('dropped', 1, 2)):
            if type(row[field]) is not list or len(row[field]) > 1:
                raise ValueError(f'{label}: invalid {field}')
            bounded_tuple(row[field], len(row[field]), low, high, label)
        if type(row['peers']) is not list or len(row['peers']) != 2:
            raise ValueError(f'{label}: wrong endpoint count')
        for position, peer in enumerate(row['peers']):
            fields(peer, 'active handles sample_frame local remote local_window remote_window average', label)
            if type(peer['active']) is not bool:
                raise ValueError(f'{label}: invalid endpoint membership')
            bounded_tuple(peer['handles'], 2 - position, 2, 4, label)
            integer(peer['sample_frame'], -1, MAX_FRAME, label)
            for field in ('local', 'remote', 'average'):
                integer(peer[field], -MAX_ADVANTAGE, MAX_ADVANTAGE, label)
            for field in ('local_window', 'remote_window'):
                bounded_tuple(peer[field], WINDOW, -MAX_ADVANTAGE, MAX_ADVANTAGE, label)
    return rows


def tla(value):
    if isinstance(value, dict):
        return '[' + ', '.join(f'{key} |-> {tla(item)}' for key, item in value.items()) + ']'
    if isinstance(value, list):
        return '<<' + ', '.join(map(tla, value)) + '>>'
    if isinstance(value, bool):
        return 'TRUE' if value else 'FALSE'
    return json.dumps(value)


def check(rows, directory, jar, upstream, *, rejected_at=None):
    entries = ',\n    '.join(map(tla, rows))
    module = f'---- MODULE PacingObservedRows ----\nEXTENDS Integers\nRows == <<\n    {entries}\n>>\n====\n'
    blocked = rejected_at is not None
    consumed = rejected_at - 1 if blocked else len(rows) - 1
    result = check_trace(directory, jar, upstream / 'TimeSync.tla', MODEL, ('PacingObservedRows.tla', module), CONFIG,
                         consumed=consumed, blocked=blocked, dependencies=(upstream / 'FrameAdvantageAggregation.tla',))
    if blocked:
        print(f'{directory.name}: rejected transition {rejected_at} after {consumed} valid transitions', flush=True)
    else:
        print(f'{directory.name}: consumed all {consumed} transitions ({result["distinct_states"]} distinct states)', flush=True)
    return result


def controls(rows):
    warmup = 1
    fractional = rows[warmup]['peers'][0]
    numerator = sum(fractional['remote_window']) - sum(fractional['local_window'])
    floored = numerator // (2 * WINDOW)
    last_departure = next(index for index, row in enumerate(rows) if row['kind'] == 'depart' and row['target'] == 1)
    retired = rows[last_departure]
    retired_average = retired['peers'][0]['average']
    boundary_row = BOUNDARY + 1
    early = rows[boundary_row]
    if (fractional['remote_window'] != [-7, 0] or floored >= fractional['average']
            or rows[2]['peers'][0]['remote_window'] != [-7, -8] or rows[3]['peers'][0]['remote_window'] != [14, -8]
            or rows[2]['aggregate'] != -1 or rows[FIRST_ADVICE]['aggregate'] != THRESHOLD - 1 or rows[FIRST_ADVICE]['advice']
            or rows[FIRST_ADVICE + 1]['advice'] != [THRESHOLD] or early['aggregate'] != THRESHOLD or early['advice']
            or rows[boundary_row + 1]['advice'] != [THRESHOLD] or retired['aggregate'] != 0 or retired_average != THRESHOLD
            or retired['dropped'] != [1] or any(peer['active'] for peer in retired['peers'])):
        raise ValueError('pacing: missing warmup, wrap, signed fold, threshold, cooldown, or retirement coverage')

    floor = deepcopy(rows)
    floor[warmup]['peers'][0]['average'] = floored
    yield 'floor-negative', warmup, floor

    include = deepcopy(rows)
    include[last_departure].update(aggregate=retired_average, diagnostic_aggregate=retired_average)
    yield 'include-retired', last_departure, include

    too_early = deepcopy(rows)
    too_early[boundary_row]['advice'] = [THRESHOLD]
    yield 'early-recommendation', boundary_row, too_early


def run(args):
    receipt = args.output / 'receipt.json'
    receipt.unlink(missing_ok=True)
    identity = git_identity()
    manifest = load_manifest()
    fortress = manifest['sources']['fortress']
    upstream = sources({**manifest, 'sources': {'fortress': fortress}}, offline=args.offline)['fortress'] / 'specs/tla'
    artifact = manifest['artifacts'][ARTIFACT]
    jar = ROOT / artifact['repository_path']
    ensure_jar(jar, jar, artifact['digest'])
    engine = resolve_engine(args.godot)
    engine_identity = executable_fingerprint(engine)
    paths = sorted({MODEL, ROOT / 'tests/unit/test_peer_session.gd', ROOT / 'docs/reference/pins.json', ROOT / 'project.godot',
                    *(ROOT / 'addons/fortress_rollback').rglob('*.gd'), *(ROOT / 'tests/oracle').glob('*.gd'),
                    *(ROOT / 'tests/runner').glob('*.gd'), *(ROOT / 'scripts/oracle').glob('*.py'),
                    *(ROOT / 'scripts/reference').glob('*.py'), jar, upstream / 'TimeSync.tla', upstream / 'FrameAdvantageAggregation.tla'})
    hashes = {str(path.relative_to(ROOT)): digest(path) for path in paths}
    command = [str(engine), '--headless', '--path', str(ROOT), '--script', f'res://{OBSERVER}']
    first, second = (parse_godot(*execute(command, args.output / f'godot-{repeat}.log')) for repeat in (1, 2))
    require_unchanged('pacing observation in a fresh process', first, second)
    trace = args.output / 'godot-trace.json'
    trace.write_text(json.dumps(first, indent=2) + '\n')
    observed = check(first, args.output / 'observed', jar, upstream)
    negative = {name: check(rows, args.output / name, jar, upstream, rejected_at=index) for name, index, rows in controls(first)}
    version, _ = execute([str(engine), '--version'], args.output / 'engine-version.log')
    java, java_stderr = execute(['java', '-version'], args.output / 'java-version.log')
    require_unchanged('pacing model sources', hashes, {str(path.relative_to(ROOT)): digest(path) for path in paths})
    require_unchanged('pacing engine identity', engine_identity, executable_fingerprint(engine))
    require_unchanged('repository', identity, git_identity())
    receipt.write_text(json.dumps({
        'format': 1, 'passed': True, 'complete': True, **identity, 'upstream_revision': fortress['revision'],
        'engine': version.strip(), 'engine_sha256': engine_identity['sha256'], 'java': (java + java_stderr).strip(),
        'source_sha256': hashes, 'godot_trace_sha256': digest(trace), 'fresh_processes': 2,
        'observed': observed, 'controls': negative,
    }, indent=2) + '\n')


def main():
    parser = OwnedReceiptParser(description=__doc__, receipt='receipt.json')
    parser.add_argument('--godot', required=True)
    parser.add_argument('--offline', action='store_true')
    parser.add_argument('--output', type=Path, default=CACHE / 'results/pacing-formal')
    args = parser.parse_args()
    with parser.claim_output(args.output):
        run(args)


if __name__ == '__main__':
    main()
