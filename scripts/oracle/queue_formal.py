#!/usr/bin/env python3
"""Check observed confirmed input against the pinned InputQueue model."""
from copy import deepcopy
import json
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory

from launch import CACHE, ROOT, digest, execute, git_identity, load_manifest, require_unchanged, sources
from engine_path import resolve_engine
from queue_contract import compare, validate_bundle
from queue_launch import parse_godot
from receipt_arguments import OwnedReceiptParser
from tlc_artifact import ARTIFACT, ensure_jar


CASE = 'confirmed-overwrite'
SAMPLES = ((0, '01'), (1, '02'), (1, '03'), (2, '03'))
FRAMES = range(3)
OVERWRITE = 2
MODEL = ROOT / 'scripts/oracle/tla/QueueObservedTrace.tla'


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


def run_tlc(command, directory, log, *, timeout=60):
    with log.open('wb') as stream:
        stream.write(f'COMMAND_STARTED: {command!r}\n'.encode('utf-8'))
        stream.flush()
        try:
            result = subprocess.run(command, cwd=directory, stdout=stream, stderr=subprocess.STDOUT, timeout=timeout)
        except subprocess.TimeoutExpired:
            stream.write(f'\nTIMEOUT: TLC exceeded {timeout} seconds\n'.encode('utf-8'))
            raise
        except OSError as error:
            stream.write(f'\nTOOL_FAILURE: {error}\n'.encode('utf-8', errors='backslashreplace'))
            raise
    try:
        return result.returncode, log.read_text(encoding='utf-8')
    except UnicodeDecodeError as error:
        with log.open('ab') as stream:
            stream.write(b'\nTOOL_FAILURE: invalid UTF-8 in TLC output\n')
        raise ValueError(f'TLC output is not valid UTF-8, see {log}') from error


def check_tlc(rows, directory, jar, upstream_model, *, blocked_at=None):
    directory.mkdir(exist_ok=True)
    local_model = directory / upstream_model.name
    local_model.write_bytes(upstream_model.read_bytes())
    trace_model = directory / MODEL.name
    trace_model.write_bytes(MODEL.read_bytes())
    row_module = directory / 'QueueObservedRows.tla'
    row_module.write_text(render_rows(rows))
    configuration = directory / 'QueueObservedTrace.cfg'
    configuration.write_text('INIT TraceInit\nNEXT TraceNext\nCONSTANTS QUEUE_LENGTH = 3\nMAX_FRAME = 2\nNULL_FRAME = 999\n')
    log = directory / 'tlc.log'
    with TemporaryDirectory(dir=directory.resolve()) as temporary:
        command = ['java', '-XX:+UseParallelGC', f'-Djava.io.tmpdir={temporary}', '-cp', str(jar), 'tlc2.TLC',
                   '-workers', '1', '-seed', '0', '-fp', '0', '-noGenerateSpecTE', '-metadir', temporary, trace_model.stem]
        returncode, output = run_tlc(command, directory, log)
    states = re.findall(r'(\d+) states generated, (\d+) distinct states found, (\d+) states left on queue\.', output)
    if blocked_at is None:
        distinct = len(rows) + 1
        if returncode or 'Model checking completed. No error has been found.' not in output:
            raise ValueError(f'{CASE}: observed trace failed TLC, see {log}')
        message = f'{CASE}: TLC consumed all {len(rows)} observed transitions ({distinct} distinct states)'
    else:
        distinct = blocked_at + 1
        indices = [int(value) for value in re.findall(r'^/\\ traceIndex = (\d+)$', output, re.MULTILINE)]
        if returncode != 11 or 'Error: Deadlock reached.' not in output or indices != list(range(distinct)):
            raise ValueError(f'{CASE}: TLC did not reject the overwrite after {blocked_at} transitions, see {log}')
        message = f'{CASE}: TLC rejected the conflicting overwrite at transition {blocked_at + 1}'
    if len(states) != 1 or tuple(map(int, states[0][1:])) != (distinct, 0):
        raise ValueError(f'{CASE}: incomplete TLC state counts, see {log}')
    print(message, flush=True)
    return {'distinct_states': distinct, 'consumed_transitions': distinct - 1, 'generated_states': int(states[0][0]),
            'exit_code': returncode, 'rows_sha256': digest(row_module), 'config_sha256': digest(configuration),
            'log_sha256': digest(log)}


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
    source_paths = [jar_source, MODEL, ROOT / 'docs/reference/pins.json',
                    ROOT / 'tests/oracle/queue_trace.gd', *(ROOT / 'addons/fortress_rollback/core').glob('input_queue*.gd'),
                    *(oracle / name for name in ('queue_formal.py', 'queue_launch.py', 'queue_contract.py', 'tlc_artifact.py',
                                                 'launch.py', 'contract.py', 'source_wire.py')),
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
    java, java_stderr = execute(['java', '-version'], args.output / 'java-version.log')
    version, _ = execute([str(engine), '--version'], args.output / 'engine-version.log')
    require_unchanged('queue model sources', source_hashes, {str(path.relative_to(ROOT)): digest(path) for path in source_paths})
    require_unchanged('queue model tools', tool_hashes, {name: digest(path) for name, path in tool_paths.items()})
    require_unchanged('repository identity', identity, git_identity())
    receipt.write_text(json.dumps({'format': 1, 'complete': True, 'passed': True, **identity, 'upstream_revision': revision,
                                   **tool_hashes, 'engine': version.strip(), 'java': (java + java_stderr).strip(),
                                   'scenario_sha256': digest(fixture), 'godot_trace_sha256': digest(trace),
                                   'operations': operations, 'godot_repeat_equal': True, 'source_sha256': source_hashes,
                                   'observed': accepted, 'overwrite': rejected}, indent=2) + '\n')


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
