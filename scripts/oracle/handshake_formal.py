"""Project observed Godot handshake states into the pinned bounded TLA trace checker."""
import json
from copy import deepcopy
from pathlib import Path
import re
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'reference'))
from fetch import digest
from launch import require_unchanged
from handshake_contract import strict_match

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
    for event, step, disposition in zip(observed, mapping, dispositions):
        row = rows[step + 1]
        if event['disposition'] != disposition or event['mismatch'] or event['timeout_sent']:
            raise ValueError('model projection unsupported runtime transition')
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
    return rows, bindings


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


def write_pair(output, rows, control, mutation):
    positive = output / (rows[0]['trace'] + '.ndjson')
    negative = output / (control + '.ndjson')
    positive.write_text(''.join(json.dumps(row) + '\n' for row in rows), encoding='utf-8')
    negative.write_text(json.dumps({'schema': 1, 'trace': control, 'expect': 'reject',
        'description': 'Change one observed value at its modeled action.', 'derived_from': positive.name,
        'mutation': dict(mutation, peer='p1')}) + '\n', encoding='utf-8')
    return positive, negative


def check(matching, mismatch, mismatch_fixture, output, jar, *, upstream, jar_digest):
    if digest(jar) != jar_digest:
        raise ValueError('TLC artifact hash mismatch')
    traces = upstream / 'specs/tla/traces/sync-handshake-v1'
    matching_source = traces / 'matching.ndjson'
    mismatch_source = traces / 'mismatch.ndjson'
    checker = upstream / 'scripts/verification/verify-sync-handshake-traces.py'
    models = [upstream / name for name in ('specs/tla/SyncHandshakeV1.tla', 'specs/tla/SyncHandshakeV1Trace.tla')]
    dependencies = [matching_source, mismatch_source, checker, *models]
    before = {path: digest(path) for path in dependencies}
    matching_scheduler = [json.loads(line) for line in matching_source.read_text(encoding='utf-8').splitlines()]
    rows, bindings = project_matching(matching, matching_scheduler)
    mutant = deepcopy(matching)
    mutant['records'][0]['transitions'][0].update(remaining=0, state='running')
    try:
        project_matching(mutant, matching_scheduler)
    except ValueError as error:
        if 'formal begin' not in str(error):
            raise ValueError('formal initial control failed at unrelated boundary') from error
    else:
        raise ValueError('formal initial control survived')
    positive, negative = write_pair(output, rows, 'godot-observed-duplicate-decrement',
                                    {'step': 9, 'variable': 'syncRemaining', 'from': 1, 'to': 0})
    mismatch_scheduler = [json.loads(line) for line in mismatch_source.read_text(encoding='utf-8').splitlines()]
    mismatch_rows, mismatch_bindings = project_mismatch(
        *mismatch['records'][:2], mismatch_fixture['operations'][1]['message'], mismatch_scheduler)
    mismatch_positive, mismatch_negative = write_pair(output, mismatch_rows, 'godot-observed-missing-incompatibility',
        {'step': 3, 'variable': 'incompatibleEventCount', 'from': 1, 'to': 0})
    command = ['python3', str(checker), '--jar', str(jar), '--verbose', str(positive), str(negative),
               str(mismatch_positive), str(mismatch_negative)]
    result = subprocess.run(command, capture_output=True, text=True, encoding='utf-8', timeout=240)
    (output / 'godot-observed-tlc.log').write_text(result.stdout + result.stderr, encoding='utf-8')
    verdicts = [(positive, 'accepted'), (negative, 'rejected as required'),
                (mismatch_positive, 'accepted'), (mismatch_negative, 'rejected as required')]
    if result.returncode != 0 or any(f'PASS {path.stem}: {verdict} (' not in result.stdout for path, verdict in verdicts):
        raise ValueError('TLC observation/control failed; inspect godot-observed-tlc.log')
    # The checker runs the two accepted traces first, then the two controls.
    _, _, mismatch_control = result.stdout.partition(f'\nPASS {negative.stem}:')
    strict_match(re.findall(r'^/\\ traceIndex = (\d+)$', mismatch_control, re.MULTILINE),
                 ['1', '2', '3'], 'formal mismatch control consumed prefix')
    for line in result.stdout.splitlines():
        if line.startswith('PASS '):
            print(line, flush=True)
    java = subprocess.run(['java', '-version'], capture_output=True, text=True, encoding='utf-8', timeout=20)
    if java.returncode:
        raise ValueError('Java version probe failed')
    require_unchanged('handshake formal sources', before, {path: digest(path) for path in dependencies})
    return {'complete': True, 'java_version': java.stdout + java.stderr,
            'model_sha256': {str(path.relative_to(upstream)): before[path] for path in models},
            'positive_sha256': digest(positive), 'negative_sha256': digest(negative), 'TLC_sha256': jar_digest,
            'raw_token_mapping': bindings, 'scheduler_sha256': before[matching_source],
            'checker_sha256': before[checker], 'invalid_begin_rejected': True,
            'mismatch': {'positive_sha256': digest(mismatch_positive), 'negative_sha256': digest(mismatch_negative),
                         'scheduler_sha256': before[mismatch_source], 'raw_token_mapping': mismatch_bindings}}


def validate_begin(value):
    expected = {'action': 'begin_synchronization', 'token': '', 'disposition': '', 'state': 'synchronizing', 'remaining': 2,
                'outstanding_request_count': 0, 'remote_connection': '', 'timeout_sent': False, 'mismatch': {}, 'elapsed_ms': -1}
    strict_match(value, expected, 'formal begin')
