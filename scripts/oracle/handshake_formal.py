"""Project observed Godot handshake states into the pinned bounded TLA trace checker."""
import hashlib
import json
from copy import deepcopy
from pathlib import Path
import math
import os
import re
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'reference'))
import owned_process
from fetch import digest
from launch import require_unchanged
from handshake_contract import strict_match
from run import rust_environment

def project_matching(actual, scheduler):
    rows = deepcopy(scheduler[:13])
    rows[0].update(trace='godot-observed-matching',
                   description='Observed production Godot p1 transitions; pinned scheduler supplies remote reply construction and transport duplication.')
    observed = [t for record in actual['records'] for t in record['transitions']]
    if observed[0]['action'] != 'begin_synchronization':
        raise ValueError('model projection missing begin')
    validate_begin(observed[0])
    observed = observed[1:]
    remaining = 2; phase = 'synchronizing'
    bindings = {}; accepted = []; mapping = [1, 3, 6, 7, 9, 10, 11]
    if len(observed) != len(mapping):
        raise ValueError('model projection unexpected observation count')
    dispositions = ['fresh', 'fresh', 'accepted', 'fresh', 'duplicate', 'accepted', 'not_synchronizing']
    duplicate_step = None
    for event, step, disposition in zip(observed, mapping, dispositions, strict=True):
        row = rows[step + 1]
        if event['disposition'] != disposition or event['mismatch'] or event['timeout_sent']:
            raise ValueError('model projection unsupported runtime transition')
        if disposition == 'duplicate':
            duplicate_step = step
        expected_action = 'send_request' if row['action'] == 'SendSyncRequest' else 'handle_reply'
        if event['action'] != expected_action:
            raise ValueError('model projection scheduler/action disagreement')
        token = event['token']
        if expected_action == 'send_request':
            if event['remaining'] != remaining or event['state'] != phase:
                raise ValueError('observed send must preserve prior modeled phase/remaining')
            if token in bindings:
                raise ValueError('model projection raw token collision')
            bindings[token] = len(bindings) + 1
            message = row['updates']['network'][-1]
            if message['token'] != bindings[token]:
                raise ValueError('model projection token order')
        else:
            if token not in bindings:
                raise ValueError('model projection unknown raw reply')
            if disposition == 'accepted':
                accepted.append(bindings[token])
            expected_token = {6: 1, 9: 1, 10: 3, 11: 2}[step]
            if bindings[token] != expected_token:
                raise ValueError('model projection reply identity/order')
            remaining = event['remaining']; phase = event['state']
            row['updates']['syncRemaining']['p1'] = remaining
            row['updates']['phase']['p1'] = {'synchronizing': 'Syncing', 'running': 'Synced'}[event['state']]
            row['updates']['acceptedTokens']['p1'] = sorted(accepted)
    if duplicate_step is None:
        raise ValueError('model projection requires an observed duplicate reply')
    return rows, bindings, {'duplicate_step': duplicate_step}


def project_mismatch(initial, failure, message, rows):
    """Project only the observed begin, send and first mismatching reply."""
    header, initialization, request, _, response = rows
    begin, send = initial['transitions']
    reply, = failure['transitions']
    packet, = initial['packets']
    event, = failure['events']
    validate_begin(begin)
    state = initialization['state']
    strict_match([state['phase']['p1'], state['syncRemaining']['p1']], ['Syncing', begin['remaining']], 'formal mismatch initial state')
    request_token = packet['token']
    strict_match(
        [send['action'], send['disposition'], send['state'], send['remaining'], send['token']],
        ['send_request', 'fresh', 'synchronizing', begin['remaining'], request_token], 'formal mismatch send')
    strict_match(
        [reply['action'], reply['disposition'], reply['state'], reply['token'], message['token']],
        ['handle_reply', 'incompatible', 'synchronizing', request_token, request_token], 'formal mismatch reply')
    config = state['localConfig']
    for observed, peer in ((packet, 'p1'), (message, 'p2')):
        strict_match({'numPlayers': observed['player_count'], 'inputWidth': observed['input_width']},
                     config[peer], f'formal mismatch {peer} config')
    strict_match(event, {'kind': 'incompatible', 'reason': {
        'field': 'player_count', 'ours': packet['player_count'], 'theirs': message['player_count']}}, 'formal mismatch event')
    reason = event['reason']
    strict_match(reply['mismatch'], reason, 'formal mismatch transition reason')
    header.update(trace='godot-observed-mismatch',
                  description='Observed Godot p1 transitions; the pinned schedule supplies p2 request handling and its reply.')
    updates = response['updates']
    # A sticky incompatibility stops Godot synchronization while its phase still reads synchronizing.
    updates['phase']['p1'] = 'Failed'
    updates['syncRemaining']['p1'] = reply['remaining']
    updates['acceptedTokens']['p1'] = []
    updates['incompatibleEventCount']['p1'] = len(failure['events'])
    updates['reasonField']['p1'] = 'NumPlayers'
    updates['reasonOurs']['p1'] = reason['ours']
    updates['reasonTheirs']['p1'] = reason['theirs']
    return rows, {request_token: request['updates']['network'][0]['token']}


RETRY_INTERVAL_US = 200000
TIMEOUT_US = 1000000
HARNESS = Path(__file__).resolve().parents[2] / 'tests/oracle/handshake_trace.gd'


def require_harness_constants():
    """Parse the active clock assignments and require exactly the pinned values.

    An exact whole-line match rejects a comment, a numeric prefix such as
    ``10000000``, and a shadowing duplicate assignment of the same option.
    """
    assignments = {}
    for number, line in enumerate(HARNESS.read_text(encoding='utf-8').splitlines(), start=1):
        match = re.fullmatch(r'\s*options\.(retry_interval_us|timeout_us) = (\d+)\s*', line)
        if match is not None:
            name, value = match.groups()
            if name in assignments:
                raise ValueError(f'handshake harness assigns options.{name} twice (line {number})')
            assignments[name] = int(value)
    for name, value in (('retry_interval_us', RETRY_INTERVAL_US), ('timeout_us', TIMEOUT_US)):
        if assignments.get(name) != value:
            raise ValueError(f'handshake harness {name} differs from the pinned model clock')


def timeout_schedule(operations):
    """The transitions Godot must produce for a reply-free synchronization.

    ``handshake_trace.gd`` pins roundtrips to two, the retry interval to 200ms and
    the timeout to one second, so the schedule is a pure function of the observed
    operation times. A send happens in ``begin`` and in any poll more than the
    retry interval after the previous send; the first poll more than the timeout
    after the start also reports the timeout.
    """
    if not operations or operations[0]['kind'] != 'begin':
        raise ValueError('formal timeout requires a zero-time begin')
    start = operations[0]['now_us']
    if start != 0:
        raise ValueError('formal timeout requires a zero-time begin')
    expected, last_send = [['begin_synchronization', 'send_request']], start
    for operation in operations[1:]:
        if operation['kind'] != 'poll':
            raise ValueError('formal timeout only permits polls after begin')
        actions = []
        if operation['now_us'] - start > TIMEOUT_US:
            actions.append('report_timeout')
        if operation['now_us'] - last_send > RETRY_INTERVAL_US:
            actions.append('send_request')
            last_send = operation['now_us']
        expected.append(actions)
    return expected


def project_timeout(actual, fixture, scheduler):
    """Project the observed timeout notification and its retry.

    Godot sends its first request inside ``begin`` and retries on its own
    schedule, so the bounded trace needs sends the pinned timeout scenario does
    not spell out. Every record must match ``timeout_schedule`` exactly: that
    rejects an early or duplicate report, a silently missing retry and an extra
    send. The model has no wall-clock, so its ``TickTimeout`` action stands for
    the deadline crossing the final poll performed; the poll and the reported
    elapsed value are both checked against the pinned deadline. The pinned trace
    supplies the TickTimeout and ReportSyncTimeout rows, and each observed send
    becomes a SendSyncRequest row in the model's identity order. The elapsed
    value is recorded, not modeled.
    """
    operations, records = fixture['operations'], actual['records']
    header, *pinned = scheduler
    require_harness_constants()
    if [row.get('action') for row in pinned] != ['Init', 'TickTimeout', 'ReportSyncTimeout', 'SendSyncRequest']:
        raise ValueError('pinned timeout schedule shape changed')
    if len(records) != len(operations) or len(operations) < 2:
        raise ValueError('formal timeout observations do not match the submitted operations')
    if operations[-1]['kind'] != 'poll':
        raise ValueError('formal timeout requires a final poll')
    expected = timeout_schedule(operations)
    if expected[-1] != ['report_timeout', 'send_request']:
        raise ValueError('formal timeout final poll must report and retry')
    sends = []
    for index, (record, actions) in enumerate(zip(records, expected, strict=True)):
        observed = [transition['action'] for transition in record['transitions']]
        if observed != actions:
            raise ValueError(f'formal timeout transitions at record {index} do not match the retry schedule')
        if record['events'] and index != len(records) - 1:
            raise ValueError(f'formal timeout unexpected events at record {index}')
        for transition in record['transitions']:
            if transition['action'] != 'send_request':
                continue
            packets = [packet for packet in record['packets'] if packet['token'] == transition['token']]
            if len(packets) != 1:
                raise ValueError(f'formal timeout send/{index} packet identity')
            sends.append((transition, packets[0]))
        # Every emitted packet must belong to a send transition; an unsolicited request is not modeled.
        if len(record['packets']) != sum(1 for action in actions if action == 'send_request'):
            raise ValueError(f'formal timeout unmodeled packets at record {index}')
    if len(sends) != 3 or len(records[-1]['events']) != 1:
        raise ValueError('formal timeout requires three sends and one report event')
    begin = records[0]['transitions'][0]
    validate_begin(begin)
    report, event = records[-1]['transitions'][0], records[-1]['events']
    if len(event) != 1:
        raise ValueError('formal timeout requires exactly one visible event')
    timeout_event, = event
    strict_match([report['action'], report['state'], report['remaining'], report['timeout_sent'], report['token']],
                 ['report_timeout', 'synchronizing', begin['remaining'], True, ''], 'formal timeout report')
    if report['elapsed_ms'] < 0:
        raise ValueError('formal timeout report elapsed')
    # Godot's elapsed is integer milliseconds of `now - start`; bind it to the exact observed times.
    start, deadline = operations[0]['now_us'], operations[0]['now_us'] + TIMEOUT_US
    if report['elapsed_ms'] != (operations[-1]['now_us'] - start) // 1000:
        raise ValueError('formal timeout report elapsed disagrees with the observed times')
    strict_match(timeout_event, {'kind': 'sync_timeout', 'elapsed_ms': report['elapsed_ms']}, 'formal timeout event')
    first_config = {'numPlayers': sends[0][1]['player_count'], 'inputWidth': sends[0][1]['input_width']}
    for transition, packet in sends:
        strict_match([packet['kind'], transition['disposition'], transition['state'], transition['remaining'],
                      transition['token'], packet['token']],
                     ['request', 'fresh', 'synchronizing', begin['remaining'], transition['token'], transition['token']],
                     'formal timeout send')
        # Every request advertises the same local config; a drifted retry must not project as pinned.
        strict_match({'numPlayers': packet['player_count'], 'inputWidth': packet['input_width']},
                     first_config, 'formal timeout send config')
    tokens = [transition['token'] for transition, _ in sends]
    if len(set(tokens)) != len(tokens):
        raise ValueError('formal timeout sends must use fresh request identities')
    if [transition['timeout_sent'] for transition, _ in sends] != [False] * (len(sends) - 1) + [True]:
        raise ValueError('formal timeout only the reporting poll retries after the event')
    rows = [deepcopy(header)]
    rows[0].update(trace='godot-observed-timeout',
                   description='Observed production Godot p1 timeout notification and retry; the pinned schedule supplies the modeled deadline crossing.')
    state = pinned[0]['state']
    first_packet = sends[0][1]
    for peer in ('p1', 'p2'):
        strict_match({'numPlayers': first_packet['player_count'], 'inputWidth': first_packet['input_width']},
                     state['localConfig'][peer], f'formal timeout {peer} config')
    steps = [pinned[0]]
    network = []
    for index in range(len(sends) - 1):
        network = network + [{'kind': 'SyncRequest', 'from': 'p1', 'to': 'p2', 'token': index + 1,
                              'config': state['localConfig']['p1']}]
        steps.append({'action': 'SendSyncRequest', 'peer': 'p1',
                      'updates': {'nextToken': {'p1': index + 2, 'p2': 1}, 'network': deepcopy(network)}})
    steps.extend(deepcopy(pinned[1:3]))
    report_step = len(steps) - 1
    network = network + [{'kind': 'SyncRequest', 'from': 'p1', 'to': 'p2', 'token': len(sends),
                          'config': state['localConfig']['p1']}]
    steps.append({'action': 'SendSyncRequest', 'peer': 'p1',
                  'updates': {'nextToken': {'p1': len(sends) + 1, 'p2': 1}, 'network': network}})
    for step, row in enumerate(steps):
        row = deepcopy(row)
        row['step'] = step
        rows.append(row)
    timing = {'elapsed_ms': report['elapsed_ms'], 'retry_now_us': operations[-1]['now_us'],
              'pre_deadline_sends': len(sends) - 1, 'report_step': report_step}
    return rows, {token: index + 1 for index, token in enumerate(tokens)}, timing


VERDICT = re.compile(r'^PASS (\S+): (accepted|rejected as required) \(\d+ trace rows, [0-9.]+s\)$', re.MULTILINE)
VERDICT_LINE = re.compile(r'^PASS .*$', re.MULTILINE)
TRACE_INDEX = re.compile(r'^/\\ traceIndex = (\d+)$', re.MULTILINE)


def verdict_blocks(transcript):
    """Split checker output into one TLC block per named verdict.

    The pinned checker prints a case's TLC output above its own ``PASS`` line,
    so the text since the previous verdict line belongs to the case the next
    line names. Binding by name keeps a reordered or renamed case from lending
    its counterexample to a neighbour. Every ``PASS``-prefixed line must be a
    complete verdict: a line this parser cannot read would otherwise hide a
    case without leaving a trace.
    """
    blocks = {}
    start = 0
    for line in VERDICT_LINE.finditer(transcript):
        match = VERDICT.fullmatch(line.group())
        if match is None:
            raise ValueError(f'formal TLC unrecognized verdict line: {line.group()!r}')
        name, disposition = match.groups()
        if name in blocks:
            raise ValueError(f'formal TLC verdict for {name} appears twice')
        blocks[name] = {'disposition': disposition, 'output': transcript[start:line.start()]}
        start = line.end()
    return blocks


def bind_verdicts(transcript, cases):
    """Bind each submitted case to its own verdict and counterexample prefix.

    ``cases`` maps a trace stem to ``(disposition, consumed_step)``, where
    ``consumed_step`` is the 0-based row the mutation targets and ``None`` marks
    an accepted trace. TLC enters the first row at ``traceIndex = 1``, so a
    control that cannot leave row ``n`` prints exactly ``1..n``. Deriving that
    prefix from the mutated row keeps a shorter observed schedule consistent
    with its own trace instead of failing against a stale literal.
    """
    blocks = verdict_blocks(transcript)
    strict_match(sorted(blocks), sorted(cases), 'formal TLC verdict names')
    bound = {}
    for name, (disposition, consumed_step) in cases.items():
        block = blocks[name]
        strict_match(block['disposition'], disposition, f'formal TLC {name} disposition')
        observed = [int(value) for value in TRACE_INDEX.findall(block['output'])]
        if consumed_step is None:
            if observed:
                raise ValueError(f'formal TLC accepted trace {name} printed a counterexample')
            bound[name] = None
            continue
        strict_match(observed, list(range(1, consumed_step + 1)), f'formal TLC {name} consumed prefix')
        bound[name] = observed
    return bound


def write_pair(output, rows, control, mutation):
    positive = output / (rows[0]['trace'] + '.ndjson')
    negative = output / (control + '.ndjson')
    positive.write_text(''.join(json.dumps(row) + '\n' for row in rows), encoding='utf-8')
    negative.write_text(json.dumps({'schema': 1, 'trace': control, 'expect': 'reject',
        'description': 'Change one observed value at its modeled action.', 'derived_from': positive.name,
        'mutation': dict(mutation, peer='p1')}) + '\n', encoding='utf-8')
    return positive, negative


def control_plan(matching_timing, mismatch_rows, timeout_timing):
    """The three rejected controls, each bound to the row its own projection named.

    The steps come from the projection results rather than from scalar arguments,
    so `check` cannot substitute a constant for a row the observed trace
    reported: there is no step value for it to pass in.
    """
    return {
        'godot-observed-duplicate-decrement': {'step': matching_timing['duplicate_step'], 'variable': 'syncRemaining', 'from': 1, 'to': 0},
        'godot-observed-missing-incompatibility': {
            'step': next(row['step'] for row in mismatch_rows if row.get('action') == 'HandleSyncReply'),
            'variable': 'incompatibleEventCount', 'from': 1, 'to': 0},
        'godot-observed-missing-timeout-event': {'step': timeout_timing['report_step'], 'variable': 'timeoutEventCount', 'from': 1, 'to': 0},
    }


SOURCE_TRACE_FIXTURES = {
    'matching.ndjson': ('matching', 'accept'),
    'mismatch.ndjson': ('mismatch', 'accept'),
    'timeout.ndjson': ('timeout', 'accept'),
    'duplicate-reply-decrement.ndjson': ('duplicate-reply-decrement', 'reject'),
}
SOURCE_TRACE_VERDICTS = (
    ('matching', 'accepted', 18),
    ('mismatch', 'accepted', 4),
    ('timeout', 'accepted', 4),
    ('runtime-matching', 'accepted', 17),
    ('runtime-mismatch', 'accepted', 7),
    ('runtime-timeout', 'accepted', 6),
    ('duplicate-reply-decrement', 'rejected as required', 18),
    ('runtime-duplicate-reply-decrement', 'rejected as required', 17),
)
SOURCE_VERDICT = re.compile(
    r'^PASS (?P<name>[a-z0-9]+(?:-[a-z0-9]+)*): '
    r'(?P<disposition>accepted|rejected as required) '
    r'\((?P<rows>[0-9]+) trace rows, (?P<duration>[0-9]+(?:\.[0-9]+)?)s\)$')
TRACE_CONTRACT_ERROR_MARKERS = (
    'Parsing or semantic analysis failed',
    'Unable to access jarfile',
    'Exception in thread',
    'TLC threw',
    'TLC timed out',
    'runtime trace producer failed',
    'Traceback (most recent call last)',
    'TraceError:',
)
TRACE_CONTRACT_MODELS = ('specs/tla/SyncHandshakeV1.tla', 'specs/tla/SyncHandshakeV1Trace.tla')
TRACE_CONTRACT_CHECKER = 'scripts/verification/verify-sync-handshake-traces.py'
TRACE_CONTRACT_LOG = 'source-trace-contract.log'
TRACE_CONTRACT_BUILD_LOG = 'source-trace-build.log'


def upstream_tree_inventory(upstream):
    """Hash every file in the pinned upstream tree so no mutation can hide."""
    return {str(path.relative_to(upstream)): digest(path)
            for path in sorted(upstream.rglob('*')) if path.is_file()}


def tree_inventory_digest(inventory):
    encoded = json.dumps(inventory, sort_keys=True, separators=(',', ':')).encode('utf-8')
    return hashlib.sha256(encoded).hexdigest()


def verify_upstream_tree(upstream, before):
    """Fail if any pinned upstream file changed or appeared during execution."""
    after = upstream_tree_inventory(upstream)
    changed = sorted(name for name in set(before) | set(after) if before.get(name) != after.get(name))
    if changed:
        raise ValueError('evidence identity changed: pinned upstream tree: ' + ', '.join(changed))
    return after


def source_trace_environment(rust_version, *, offline=False):
    """Pin the Rust environment needed by the upstream runtime-trace producer."""
    if not isinstance(rust_version, str) or not rust_version.strip():
        raise ValueError('pinned Rust version is missing')
    environment = rust_environment()
    environment.update(
        PATH=str(Path(environment['CARGO_HOME']) / 'bin') + os.pathsep + environment.get('PATH', ''),
        RUSTUP_TOOLCHAIN=rust_version,
        CARGO_TERM_COLOR='never',
    )
    if offline:
        environment['CARGO_NET_OFFLINE'] = 'true'
    else:
        environment.pop('CARGO_NET_OFFLINE', None)
    return environment


def source_trace_verdicts(transcript):
    """Strictly parse the default-manifest checker transcript into bound verdict rows."""
    for marker in TRACE_CONTRACT_ERROR_MARKERS:
        if marker in transcript:
            raise ValueError(f'formal trace contract reported a tool/parse/timeout error: {marker}')
    expected = {name: (disposition, rows) for name, disposition, rows in SOURCE_TRACE_VERDICTS}
    verdicts = {}
    order = []
    for number, line in enumerate(transcript.splitlines(), start=1):
        stripped = line.lstrip(' \t')
        if not (stripped == 'PASS' or stripped.startswith(('PASS ', 'PASS\t'))):
            continue
        match = SOURCE_VERDICT.fullmatch(line)
        if match is None:
            raise ValueError(f'formal trace contract unrecognized PASS line {number}: {line!r}')
        name = match.group('name')
        if name in verdicts:
            raise ValueError(f'formal trace contract verdict for {name} appears twice')
        if name not in expected:
            raise ValueError(f'formal trace contract unrecognized verdict name: {name}')
        disposition, rows = expected[name]
        observed_disposition = match.group('disposition')
        observed_rows = int(match.group('rows'))
        duration = float(match.group('duration'))
        if not math.isfinite(duration) or duration < 0:
            raise ValueError(f'formal trace contract invalid duration for {name}')
        if observed_disposition != disposition:
            raise ValueError(f'formal trace contract {name} disposition {observed_disposition!r} != {disposition!r}')
        if observed_rows != rows:
            raise ValueError(f'formal trace contract {name} trace rows {observed_rows} != {rows}')
        verdicts[name] = {'name': name, 'disposition': disposition, 'trace_rows': observed_rows,
                          'duration_seconds': duration}
        order.append(name)
    missing = sorted(set(expected) - set(verdicts))
    if missing:
        raise ValueError(f'formal trace contract missing verdicts: {missing}')
    return [verdicts[name] for name in order]


def validate_source_trace_result(returncode, stdout, stderr):
    """Validate one default-manifest checker result and return its bound verdict rows."""
    if returncode != 0:
        raise ValueError(f'formal trace contract checker failed ({returncode}); inspect {TRACE_CONTRACT_LOG}')
    if stderr:
        raise ValueError(f'formal trace contract checker wrote unexpected stderr; inspect {TRACE_CONTRACT_LOG}')
    for marker in TRACE_CONTRACT_ERROR_MARKERS:
        if marker in stdout:
            raise ValueError(f'formal trace contract reported a tool/parse/timeout error: {marker}')
    return source_trace_verdicts(stdout)


def _stream_text(value):
    # TimeoutExpired streams can be bytes even when subprocess used text=True.
    return value.decode('utf-8', errors='replace') if isinstance(value, bytes) else value or ''


def _run_owned_trace_command(command, environment, log, timeout, description, cwd):
    """Run a trace-contract command through the owned-process runner with timeout cleanup."""
    try:
        returncode, stdout, stderr = owned_process.run_split(
            command, environment, log, timeout, cwd=cwd)
    except subprocess.TimeoutExpired as error:
        if not log.exists() or 'TIMEOUT' not in log.read_text(encoding='utf-8'):
            log.write_text(_stream_text(error.output) + f'TIMEOUT: {description} exceeded {timeout} seconds\n',
                           encoding='utf-8')
        raise ValueError(f'{description} timed out; inspect {log.name}') from error
    except OSError as error:
        log.write_text(f'TOOL_FAILURE: {error}\n', encoding='utf-8')
        raise ValueError(f'{description} could not start: {error}') from error
    return returncode, stdout or '', stderr or ''


def prepare_source_trace_test_target(upstream, environment, rust_version, output):
    """Build the pinned upstream simulation test target and its exact crate closure first."""
    log = output / TRACE_CONTRACT_BUILD_LOG
    cargo = Path(environment['CARGO_HOME']) / 'bin' / 'cargo'
    command = [str(cargo), '+' + rust_version, 'test', '--test', 'simulation',
               '--features', 'trace-validation', '--no-run', '--locked',
               '--manifest-path', str((upstream / 'Cargo.toml').resolve())]
    description = 'formal trace test-target pre-build'
    returncode, stdout, stderr = _run_owned_trace_command(command, environment, log, 600, description, upstream)
    log.write_text(stdout + stderr, encoding='utf-8')
    if returncode != 0:
        raise ValueError(f'upstream trace test-target pre-build failed ({returncode}); inspect {log.name}')
    return {'log_name': log.name, 'log_sha256': digest(log)}


def run_source_trace_contract(upstream, jar, jar_digest, output, *, rust_version=None, tree_before=None, offline=False):
    """Execute the pinned upstream default trace-contract manifest and bind its evidence."""
    upstream = Path(upstream).resolve()
    jar = Path(jar).resolve()
    if digest(jar) != jar_digest:
        raise ValueError('TLC artifact hash mismatch')
    if rust_version is None:
        repository = Path(__file__).resolve().parents[2]
        pins = json.loads((repository / 'docs/reference/pins.json').read_text(encoding='utf-8'))
        rust_version = pins['rust']['version']
    if tree_before is None:
        tree_before = upstream_tree_inventory(upstream)
    if TRACE_CONTRACT_CHECKER not in tree_before:
        raise ValueError(f'pinned upstream trace-contract checker is missing: {TRACE_CONTRACT_CHECKER}')
    missing_models = [name for name in TRACE_CONTRACT_MODELS if name not in tree_before]
    if missing_models:
        raise ValueError(f'pinned upstream trace-contract models are missing: {missing_models}')
    fixtures = {}
    for filename, (trace, expect) in SOURCE_TRACE_FIXTURES.items():
        relative = f'specs/tla/traces/sync-handshake-v1/{filename}'
        if relative not in tree_before:
            raise ValueError(f'pinned source trace fixture is missing: {filename}')
        fixtures[filename] = {'trace': trace, 'expect': expect, 'sha256': tree_before[relative]}
    checker = upstream / TRACE_CONTRACT_CHECKER
    command = ['python3', str(checker), '--jar', str(jar), '--verbose']
    log = output / TRACE_CONTRACT_LOG
    environment = source_trace_environment(rust_version, offline=offline)
    prepared = prepare_source_trace_test_target(upstream, environment, rust_version, output)
    verify_upstream_tree(upstream, tree_before)
    returncode, stdout, stderr = _run_owned_trace_command(
        command, environment, log, 300, 'formal trace contract checker', upstream)
    log.write_text(stdout + stderr, encoding='utf-8')
    verdicts = validate_source_trace_result(returncode, stdout, stderr)
    if digest(jar) != jar_digest:
        raise ValueError('evidence identity changed: TLC artifact')
    verify_upstream_tree(upstream, tree_before)
    return {
        'manifest': 'default',
        'checker_name': TRACE_CONTRACT_CHECKER,
        'checker_sha256': tree_before[TRACE_CONTRACT_CHECKER],
        'source_trace_fixtures': fixtures,
        'model_sha256': {name: tree_before[name] for name in TRACE_CONTRACT_MODELS},
        'verdicts': verdicts,
        'log_name': log.name,
        'log_sha256': digest(log),
        'build_log_name': prepared['log_name'],
        'build_log_sha256': prepared['log_sha256'],
        'upstream_tree_sha256': tree_inventory_digest(tree_before),
        'tree_unchanged': True,
    }


def check(matching, mismatch, mismatch_fixture, timeout, timeout_fixture, output, jar, *, upstream, jar_digest,
          rust_version=None, offline=False):
    if digest(jar) != jar_digest:
        raise ValueError('TLC artifact hash mismatch')
    tree_before = upstream_tree_inventory(upstream)
    traces = upstream / 'specs/tla/traces/sync-handshake-v1'
    matching_source = traces / 'matching.ndjson'
    mismatch_source = traces / 'mismatch.ndjson'
    timeout_source = traces / 'timeout.ndjson'
    checker = upstream / TRACE_CONTRACT_CHECKER
    models = [upstream / name for name in ('specs/tla/SyncHandshakeV1.tla', 'specs/tla/SyncHandshakeV1Trace.tla')]
    dependencies = [*(traces / filename for filename in SOURCE_TRACE_FIXTURES), checker, *models]
    before = {path: digest(path) for path in dependencies}
    matching_scheduler = [json.loads(line) for line in matching_source.read_text(encoding='utf-8').splitlines()]
    rows, bindings, matching_timing = project_matching(matching, matching_scheduler)
    mutant = deepcopy(matching)
    mutant['records'][0]['transitions'][0].update(remaining=0, state='running')
    try:
        project_matching(mutant, matching_scheduler)
    except ValueError as error:
        if 'formal begin' not in str(error):
            raise ValueError('formal initial control failed at unrelated boundary') from error
    else:
        raise ValueError('formal initial control survived')
    mismatch_scheduler = [json.loads(line) for line in mismatch_source.read_text(encoding='utf-8').splitlines()]
    mismatch_rows, mismatch_bindings = project_mismatch(
        *mismatch['records'][:2], mismatch_fixture['operations'][1]['message'], mismatch_scheduler)
    timeout_scheduler = [json.loads(line) for line in timeout_source.read_text(encoding='utf-8').splitlines()]
    timeout_rows, timeout_bindings, timeout_timing = project_timeout(timeout, timeout_fixture, timeout_scheduler)
    plan = control_plan(matching_timing, mismatch_rows, timeout_timing)
    duplicate_mutation = plan['godot-observed-duplicate-decrement']
    mismatch_mutation = plan['godot-observed-missing-incompatibility']
    timeout_mutation = plan['godot-observed-missing-timeout-event']
    positive, negative = write_pair(output, rows, 'godot-observed-duplicate-decrement', duplicate_mutation)
    mismatch_positive, mismatch_negative = write_pair(output, mismatch_rows, 'godot-observed-missing-incompatibility',
                                                      mismatch_mutation)
    timeout_positive, timeout_negative = write_pair(output, timeout_rows, 'godot-observed-missing-timeout-event',
                                                    timeout_mutation)
    command = ['python3', str(checker), '--jar', str(jar), '--verbose', str(positive), str(negative),
               str(mismatch_positive), str(mismatch_negative), str(timeout_positive), str(timeout_negative)]
    result = subprocess.run(command, capture_output=True, text=True, encoding='utf-8', timeout=240)
    transcript = output / 'godot-observed-tlc.log'
    transcript.write_text(result.stdout + result.stderr, encoding='utf-8')
    cases = {positive.stem: ('accepted', None), negative.stem: ('rejected as required', duplicate_mutation['step']),
             mismatch_positive.stem: ('accepted', None),
             mismatch_negative.stem: ('rejected as required', mismatch_mutation['step']),
             timeout_positive.stem: ('accepted', None),
             timeout_negative.stem: ('rejected as required', timeout_mutation['step'])}
    if result.returncode != 0 or result.stderr.strip():
        raise ValueError('TLC observation/control failed; inspect godot-observed-tlc.log')
    consumed = bind_verdicts(result.stdout, cases)
    for line in result.stdout.splitlines():
        if line.startswith('PASS '):
            print(line, flush=True)
    java = subprocess.run(['java', '-version'], capture_output=True, text=True, encoding='utf-8', timeout=20)
    if java.returncode:
        raise ValueError('Java version probe failed')
    verify_upstream_tree(upstream, tree_before)
    source_contract = run_source_trace_contract(upstream, jar, jar_digest, output,
                                                rust_version=rust_version, tree_before=tree_before, offline=offline)
    for row in source_contract['verdicts']:
        print(f"PASS {row['name']}: {row['disposition']} ({row['trace_rows']} trace rows, {row['duration_seconds']:.3f}s)",
              flush=True)
    require_unchanged('handshake formal sources', before, {path: digest(path) for path in dependencies})
    return {'complete': True, 'java_version': java.stdout + java.stderr,
            'model_sha256': {str(path.relative_to(upstream)): before[path] for path in models},
            'positive_sha256': digest(positive), 'negative_sha256': digest(negative), 'TLC_sha256': jar_digest,
            'raw_token_mapping': bindings, 'scheduler_sha256': before[matching_source],
            'checker_sha256': before[checker], 'invalid_begin_rejected': True,
            'transcript_sha256': digest(transcript), 'control_prefixes': consumed,
            'source_trace_contract': source_contract,
            'mismatch': {'positive_sha256': digest(mismatch_positive), 'negative_sha256': digest(mismatch_negative),
                         'scheduler_sha256': before[mismatch_source], 'raw_token_mapping': mismatch_bindings,
                         'consumed_prefix': consumed[mismatch_negative.stem]},
            'timeout': {'positive_sha256': digest(timeout_positive), 'negative_sha256': digest(timeout_negative),
                        'scheduler_sha256': before[timeout_source], 'raw_token_mapping': timeout_bindings,
                        'reported_elapsed_ms': timeout_timing['elapsed_ms'], 'retry_now_us': timeout_timing['retry_now_us'],
                        'consumed_prefix': consumed[timeout_negative.stem]}}


def validate_begin(value):
    expected = {'action': 'begin_synchronization', 'token': '', 'disposition': '', 'state': 'synchronizing', 'remaining': 2,
                'outstanding_request_count': 0, 'remote_connection': '', 'timeout_sent': False, 'mismatch': {}, 'elapsed_ms': -1}
    strict_match(value, expected, 'formal begin')
