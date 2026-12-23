#!/usr/bin/env python3
"""Check observed confirmed input against the pinned InputQueue model."""
from copy import deepcopy
import json
from pathlib import Path

from launch import CACHE, ROOT, digest, execute, git_identity, load_manifest, require_unchanged, sources
from engine_path import resolve_engine
from queue_contract import compare, validate_bundle
from queue_launch import parse_godot
from receipt_arguments import OwnedReceiptParser
from tlc_artifact import ARTIFACT, ensure_jar
from tlc_trace import check_trace


CASE = 'confirmed-overwrite'
SAMPLES = ((0, '01'), (1, '02'), (1, '03'), (2, '03'))
FRAMES = range(3)
OVERWRITE = 2
MODEL = ROOT / 'scripts/oracle/tla/QueueObservedTrace.tla'
FREEZE_CASE = 'frozen-repeat'
FREEZE_MODEL = ROOT / 'scripts/oracle/tla/QueueFreezeObservedTrace.tla'
FREEZE_SAMPLES = ((0, '01'), (1, '02'), (2, '03'))
FREEZE_CUT = 1


def scenario(revision):
    operations = []
    for frame, sample in SAMPLES:
        operations.append({'kind': 'add', 'frame': frame, 'bytes': sample})
        operations.extend({'kind': 'confirmed', 'frame': tag} for tag in FRAMES)
    return validate_bundle({'format': 1, 'upstream_revision': revision,
                            'cases': [{'name': CASE, 'capacity': 3, 'input_width': 1, 'player': 0, 'operations': operations}]},
                           source_revision=revision)


def project(trace, submitted):
    operations = submitted['cases'][0]['operations']
    compare(trace, trace, [CASE], [len(operations)], source_revision=submitted['upstream_revision'])
    observed = trace['cases'][0]['records']
    for index, (operation, record) in enumerate(zip(operations, observed, strict=True)):
        if record['kind'] != operation['kind'] or record['delay'] != 0 or record['first_incorrect'] != -1:
            raise ValueError(f'{CASE}: operation {index} outside model scope')
    rows = []
    stride = 1 + len(FRAMES)
    for offset in range(0, len(operations), stride):
        operation, add = operations[offset], observed[offset]
        frame = operation['frame']
        if (add['frame'], add['bytes'], add['status']) != (frame if add['accepted'] else -1, '', 'none'):
            raise ValueError(f'{CASE}: operation {offset} invalid add result')
        confirmed = []
        reads = observed[offset + 1:offset + stride]
        for tag, read in zip(FRAMES, reads, strict=True):
            if read['accepted'] and (read['frame'], read['status']) == (tag, 'confirmed') and read['bytes'] in ('00', '01', '02', '03'):
                confirmed.append(int(read['bytes'], 16))
            elif not read['accepted'] and (read['frame'], read['status'], read['bytes']) == (-1, 'none', ''):
                confirmed.append(-1)
            else:
                raise ValueError(f'{CASE}: operation {read["index"]} invalid tagged read')
        rows.append({'frame': frame, 'value': int(operation['bytes'], 16), 'accepted': add['accepted'], 'confirmed': confirmed})
    return rows


def overwrite_control(rows):
    row = rows[OVERWRITE]
    previous = rows[OVERWRITE - 1]
    tag = row['frame']
    if not previous['accepted'] or row['accepted'] or row['confirmed'] != previous['confirmed'] or row['confirmed'][tag] in (-1, row['value']):
        raise ValueError(f'{CASE}: missing conflicting overwrite refusal')
    mutant = deepcopy(rows)
    mutant[OVERWRITE]['accepted'] = True
    for observation in mutant[OVERWRITE:]:
        observation['confirmed'][tag] = row['value']
    return mutant


def render_rows(rows):
    entries = []
    for row in rows:
        values = ', '.join(map(str, row['confirmed']))
        accepted = 'TRUE' if row['accepted'] else 'FALSE'
        entries.append(f'[frame |-> {row["frame"]}, value |-> {row["value"]}, accepted |-> {accepted}, confirmed |-> <<{values}>>]')
    body = ',\n    '.join(entries)
    return f'---- MODULE QueueObservedRows ----\nEXTENDS Integers\nRows == <<\n    {body}\n>>\n====\n'


def check_tlc(rows, directory, jar, upstream_model, *, blocked_at=None):
    config = 'INIT TraceInit\nNEXT TraceNext\nCONSTANTS QUEUE_LENGTH = 3\nMAX_FRAME = 2\nNULL_FRAME = 999\n'
    consumed = len(rows) if blocked_at is None else blocked_at
    result = check_trace(directory, jar, upstream_model, MODEL, ('QueueObservedRows.tla', render_rows(rows)), config,
                         consumed=consumed, blocked=blocked_at is not None)
    if blocked_at is None:
        print(f'{CASE}: TLC consumed all {consumed} observed transitions ({result["distinct_states"]} distinct states)', flush=True)
    else:
        print(f'{CASE}: TLC rejected the conflicting overwrite at transition {consumed + 1}', flush=True)
    return result


def freeze_scenario(revision):
    operations = [{'kind': 'add', 'frame': frame, 'bytes': sample} for frame, sample in FREEZE_SAMPLES]
    operations.extend([
        {'kind': 'freeze_at', 'frame': FREEZE_CUT},
        {'kind': 'reset'},
        {'kind': 'freeze_at', 'frame': FREEZE_CUT - 1},
        {'kind': 'read', 'frame': FREEZE_CUT},
        {'kind': 'read', 'frame': FREEZE_CUT + 1},
        {'kind': 'delay', 'value': 2},
        {'kind': 'read', 'frame': 0},
        {'kind': 'read', 'frame': 4},
    ])
    return validate_bundle({'format': 1, 'upstream_revision': revision,
                            'cases': [{'name': FREEZE_CASE, 'capacity': 4, 'input_width': 1, 'player': 0,
                                       'operations': operations}]}, source_revision=revision)


def project_freeze(trace, submitted):
    operations = submitted['cases'][0]['operations']
    compare(trace, trace, [FREEZE_CASE], [len(operations)], source_revision=submitted['upstream_revision'])
    observed = trace['cases'][0]['records']
    allowed_reads = {sample for _, sample in FREEZE_SAMPLES}
    rows = []
    for index, (operation, record) in enumerate(zip(operations, observed, strict=True)):
        if record['kind'] != operation['kind'] or record['delay'] != 0:
            raise ValueError(f'{FREEZE_CASE}: operation {index} outside model scope')
        row = {'kind': operation['kind'], 'frame': -1, 'value': 0, 'accepted': record['accepted'],
               'delay': record['delay'], 'status': 'none', 'output_frame': -1}
        if operation['kind'] == 'add':
            row.update(frame=operation['frame'], value=int(operation['bytes'], 16))
            if (record['frame'], record['bytes'], record['status']) != (
                    operation['frame'] if record['accepted'] else -1, '', 'none'):
                raise ValueError(f'{FREEZE_CASE}: operation {index} invalid add result')
        elif operation['kind'] == 'freeze_at':
            row.update(frame=operation['frame'])
            if record['frame'] != -1 or record['bytes'] != '' or record['status'] != 'none':
                raise ValueError(f'{FREEZE_CASE}: operation {index} invalid freeze result')
        elif operation['kind'] == 'reset':
            if not record['accepted'] or record['frame'] != -1 or record['bytes'] != '' or record['status'] != 'none':
                raise ValueError(f'{FREEZE_CASE}: operation {index} invalid reset result')
        elif operation['kind'] == 'delay':
            row.update(value=operation['value'])
            if record['frame'] != -1 or record['bytes'] != '' or record['status'] != 'none':
                raise ValueError(f'{FREEZE_CASE}: operation {index} invalid delay result')
        elif operation['kind'] == 'read':
            if (not record['accepted'] or record['frame'] != operation['frame']
                    or record['status'] not in ('confirmed', 'disconnected') or record['bytes'] not in allowed_reads):
                raise ValueError(f'{FREEZE_CASE}: operation {index} invalid read result')
            row.update(frame=operation['frame'], value=int(record['bytes'], 16), status=record['status'],
                       output_frame=record['frame'])
        else:
            raise ValueError(f'{FREEZE_CASE}: operation {index} outside model scope')
        rows.append(row)
    return rows


def freeze_control(rows):
    index = next(index for index, row in enumerate(rows)
                 if row['kind'] == 'read' and row['status'] == 'disconnected')
    latest = next(row['value'] for row in reversed(rows) if row['kind'] == 'add' and row['accepted'])
    if rows[index]['value'] == latest:
        raise ValueError(f'{FREEZE_CASE}: frozen tail did not roll back from the latest add')
    mutant = deepcopy(rows)
    mutant[index]['value'] = latest
    return mutant, index


def refreeze_control(rows):
    refreeze = next(index for index, row in enumerate(rows)
                    if row['kind'] == 'freeze_at' and row['frame'] == FREEZE_CUT - 1)
    frozen_sample = int(FREEZE_SAMPLES[FREEZE_CUT][1], 16)
    index = next(index for index in range(refreeze + 1, len(rows))
                 if rows[index]['kind'] == 'read' and rows[index]['frame'] == FREEZE_CUT)
    if rows[index]['status'] != 'confirmed' or rows[index]['value'] != frozen_sample:
        raise ValueError(f'{FREEZE_CASE}: refreeze read does not show the original frozen frame')
    mutant = deepcopy(rows)
    mutant[index]['status'] = 'disconnected'
    mutant[index]['value'] = int(FREEZE_SAMPLES[FREEZE_CUT - 1][1], 16)
    return mutant, index


def confirmed_value_control(rows):
    frozen_sample = int(FREEZE_SAMPLES[FREEZE_CUT][1], 16)
    index = next(index for index, row in enumerate(rows)
                 if row['kind'] == 'read' and row['status'] == 'confirmed' and row['frame'] == FREEZE_CUT)
    if rows[index]['value'] != frozen_sample:
        raise ValueError(f'{FREEZE_CASE}: confirmed read does not show the frozen sample')
    mutant = deepcopy(rows)
    mutant[index]['value'] = int(FREEZE_SAMPLES[FREEZE_CUT - 1][1], 16)
    return mutant, index


def render_freeze_rows(rows):
    entries = []
    for row in rows:
        accepted = 'TRUE' if row['accepted'] else 'FALSE'
        entries.append(
            f'[kind |-> "{row["kind"]}", frame |-> {row["frame"]}, value |-> {row["value"]}, '
            f'accepted |-> {accepted}, delay |-> {row["delay"]}, '
            f'status |-> "{row["status"]}", output_frame |-> {row["output_frame"]}]'
        )
    body = ',\n    '.join(entries)
    return f'---- MODULE QueueFreezeObservedRows ----\nEXTENDS Integers\nRows == <<\n    {body}\n>>\n====\n'


def check_tlc_freeze(rows, directory, jar, upstream_model, *, blocked_at=None, reason='conflicting frozen value'):
    config = ('INIT TraceInit\nNEXT TraceNext\nCONSTANTS QUEUE_LENGTH = 4\nMAX_FRAME = 5\nNULL_FRAME = 999\n'
              'INVARIANT SafetyInvariant\nCONSTRAINT StateConstraint\n')
    consumed = len(rows) if blocked_at is None else blocked_at
    result = check_trace(directory, jar, upstream_model, FREEZE_MODEL,
                         ('QueueFreezeObservedRows.tla', render_freeze_rows(rows)), config,
                         consumed=consumed, blocked=blocked_at is not None)
    if blocked_at is None:
        print(f'{FREEZE_CASE}: TLC consumed all {consumed} observed transitions ({result["distinct_states"]} distinct states)', flush=True)
    else:
        print(f'{FREEZE_CASE}: TLC rejected the {reason} at transition {consumed + 1}', flush=True)
    return result


def run(args):
    receipt = args.output / 'receipt.json'
    receipt.unlink(missing_ok=True)
    identity = git_identity()
    manifest = load_manifest()
    fortress = manifest['sources']['fortress']
    revision = fortress['revision']
    upstream = sources({**manifest, 'sources': {'fortress': fortress}}, offline=args.offline)['fortress'] / 'specs/tla/InputQueue.tla'
    artifact = manifest['artifacts'][ARTIFACT]
    jar_source = ROOT / artifact['repository_path']
    jar = args.tlc_jar.resolve()
    ensure_jar(jar, jar_source, artifact['digest'])
    engine = resolve_engine(args.godot)
    oracle = ROOT / 'scripts/oracle'
    reference = ROOT / 'scripts/reference'
    source_paths = [jar_source, MODEL, FREEZE_MODEL, ROOT / 'docs/reference/pins.json',
                    ROOT / 'tests/oracle/queue_trace.gd', *(ROOT / 'addons/fortress_rollback/core').glob('input_queue*.gd'),
                    *(oracle / name for name in ('queue_formal.py', 'queue_launch.py', 'queue_contract.py', 'tlc_artifact.py',
                                                 'launch.py', 'contract.py', 'source_wire.py', 'tlc_trace.py')),
                    *(reference / name for name in ('fetch.py', 'receipt_arguments.py', 'local_ownership.py', 'engine_path.py'))]
    source_hashes = {str(path.relative_to(ROOT)): digest(path) for path in source_paths}
    tool_paths = {'engine_sha256': engine, 'tlc_sha256': jar, 'upstream_model_sha256': upstream}
    tool_hashes = {name: digest(path) for name, path in tool_paths.items()}

    submitted = scenario(revision)
    fixture = args.output / 'scenario.json'
    fixture.write_text(json.dumps(submitted, indent=2) + '\n')
    command = [str(engine), '--headless', '--path', str(ROOT), '--script', 'res://tests/oracle/queue_trace.gd',
               '--', '--bundle', str(fixture.resolve()), '--source-revision', revision]
    actual = []
    for run_number in (1, 2):
        stdout, stderr = execute(command, args.output / f'godot-{run_number}.log')
        actual.append(parse_godot(stdout, stderr))
    operations = len(submitted['cases'][0]['operations'])
    compare(actual[0], actual[1], [CASE], [operations], source_revision=revision)
    trace = args.output / 'godot-trace.json'
    trace.write_text(json.dumps(actual[0], indent=2) + '\n')
    rows = project(actual[0], submitted)
    accepted = check_tlc(rows, args.output / 'observed', jar, upstream)
    mutant = overwrite_control(rows)
    rejected = check_tlc(mutant, args.output / 'overwrite', jar, upstream, blocked_at=OVERWRITE)
    submitted_freeze = freeze_scenario(revision)
    freeze_fixture = args.output / 'freeze-scenario.json'
    freeze_fixture.write_text(json.dumps(submitted_freeze, indent=2) + '\n')
    freeze_command = [str(engine), '--headless', '--path', str(ROOT), '--script', 'res://tests/oracle/queue_trace.gd',
                      '--', '--bundle', str(freeze_fixture.resolve()), '--source-revision', revision]
    freeze_actual = []
    for run_number in (1, 2):
        stdout, stderr = execute(freeze_command, args.output / f'freeze-godot-{run_number}.log')
        freeze_actual.append(parse_godot(stdout, stderr))
    freeze_operations = len(submitted_freeze['cases'][0]['operations'])
    compare(freeze_actual[0], freeze_actual[1], [FREEZE_CASE], [freeze_operations], source_revision=revision)
    freeze_trace = args.output / 'freeze-godot-trace.json'
    freeze_trace.write_text(json.dumps(freeze_actual[0], indent=2) + '\n')
    freeze_rows = project_freeze(freeze_actual[0], submitted_freeze)
    freeze_accepted = check_tlc_freeze(freeze_rows, args.output / 'freeze-observed', jar, upstream)
    freeze_mutant, freeze_index = freeze_control(freeze_rows)
    freeze_rejected = check_tlc_freeze(freeze_mutant, args.output / 'freeze-control', jar, upstream, blocked_at=freeze_index)
    refreeze_mutant, refreeze_index = refreeze_control(freeze_rows)
    refreeze_rejected = check_tlc_freeze(refreeze_mutant, args.output / 'freeze-refreeze-control', jar, upstream,
                                         blocked_at=refreeze_index, reason='refreeze rollback')
    value_mutant, value_index = confirmed_value_control(freeze_rows)
    value_rejected = check_tlc_freeze(value_mutant, args.output / 'freeze-confirmed-value-control', jar, upstream,
                                      blocked_at=value_index, reason='confirmed-read value')
    java, java_stderr = execute(['java', '-version'], args.output / 'java-version.log')
    version, _ = execute([str(engine), '--version'], args.output / 'engine-version.log')
    require_unchanged('queue model sources', source_hashes, {str(path.relative_to(ROOT)): digest(path) for path in source_paths})
    require_unchanged('queue model tools', tool_hashes, {name: digest(path) for name, path in tool_paths.items()})
    require_unchanged('repository identity', identity, git_identity())
    receipt.write_text(json.dumps({'format': 1, 'complete': True, 'passed': True, **identity, 'upstream_revision': revision,
                                   **tool_hashes, 'engine': version.strip(), 'java': (java + java_stderr).strip(),
                                   'scenario_sha256': digest(fixture), 'godot_trace_sha256': digest(trace),
                                   'operations': operations, 'godot_repeat_equal': True, 'source_sha256': source_hashes,
                                   'observed': accepted, 'overwrite': rejected,
                                   'freeze_operations': freeze_operations, 'freeze_scenario_sha256': digest(freeze_fixture),
                                   'freeze_godot_trace_sha256': digest(freeze_trace), 'freeze_godot_repeat_equal': True,
                                   'freeze_observed': freeze_accepted, 'freeze_control': freeze_rejected,
                                   'freeze_refreeze_control': refreeze_rejected,
                                   'freeze_confirmed_value_control': value_rejected}, indent=2) + '\n')


def main():
    parser = OwnedReceiptParser(description=__doc__, receipt='receipt.json')
    parser.add_argument('--godot', required=True)
    parser.add_argument('--offline', action='store_true')
    parser.add_argument('--tlc-jar', type=Path, default=CACHE / 'tla2tools.jar')
    parser.add_argument('--output', type=Path, default=CACHE / 'results/queue-formal')
    args = parser.parse_args()
    with parser.claim_output(args.output):
        run(args)


if __name__ == '__main__':
    main()
