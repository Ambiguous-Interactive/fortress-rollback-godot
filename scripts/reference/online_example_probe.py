"""Export the shipped online scene and validate original local input prefixes."""
from copy import deepcopy
import hashlib
import json
from pathlib import Path
import re
import shutil
import struct
import sys
import time
import zipfile

from online_diagnostics import validate_download, validate_trace_history, game_checksum

from browser.webrtc_import import freeze_after_import
from browser.webrtc_matrix import validate_identity
from browser.webrtc_runner import run_browser
from godot_smoke import run
from signalfish_probe import inventory
from wire import INPUT_HEADER, decode_relay_carrier

DESYNC_REASON = 18
TERMINATED_REASON = 19
RELAY_WRONG_SOURCE = 5
RELAY_WRONG_SESSION = 6
# examples/online/match.gd schedules local input this many frames ahead of the current frame.
INPUT_DELAY = 2
MIXED_BROWSER_INPUT_BOUNDARY = 40
WIDE_MIXED_ROLES = ('healthy', 'chromium', 'firefox')
MESH_SUSPENSION_ROLES = ('suspended', 'suspended-silent')
WIDE_MIXED_SUSPENSION_CASES = ((4, 'healthy'), *((4, role) for role in MESH_SUSPENSION_ROLES))
WIDE_MIXED_CASES = (*((count, role) for count in (4, 8) for role in WIDE_MIXED_ROLES), *WIDE_MIXED_SUSPENSION_CASES[1:])
WIDE_MESH_QUEUE_FIELDS = ('relay_received', 'relay_pending', 'direct_pending', 'coordinator_pending')
# Mirrors online_bridge.gd: wide rooms can keep playing on relay while
# replacement signaling retries beyond the dense 256-frame snapshot window.
MAX_OBSERVED_FRAMES = 8192
DENSE_SNAPSHOT_FRAMES = 256
SPARSE_SNAPSHOT_INTERVAL = 16
SNAPSHOT_KEY_RE = re.compile(r'0|[1-9][0-9]*')
WIDE_MESH_TEARDOWN_FIELDS = ('channels', 'channels_closed', 'connections', 'connections_closed', 'ice_closed', 'websockets', 'websockets_closed')


def snapshot_retained(frame):
    """Whether the observer saves a canonical boundary once it is confirmed."""
    return 0 <= frame < MAX_OBSERVED_FRAMES and (
        frame < DENSE_SNAPSHOT_FRAMES or frame % SPARSE_SNAPSHOT_INTERVAL == 0
    )


def validate_observed_snapshots(stage, expected, *, omitted, diverged):
    """Require every producer-retained dense and sparse canonical checkpoint below the frontier."""
    snapshots = stage.get('snapshots')
    if not isinstance(snapshots, dict):
        raise ValueError(diverged)
    parsed = {}
    for frame, value in snapshots.items():
        if (not isinstance(frame, str) or not SNAPSHOT_KEY_RE.fullmatch(frame)
                or not isinstance(value, str) or not re.fullmatch('[0-9a-f]+', value)):
            raise ValueError(diverged)
        parsed[int(frame)] = value
    confirmed = stage.get('confirmed')
    frame = stage.get('frame')
    pending = stage.get('pending_rollback_frame')
    ceiling = stage.get('snapshot_ceiling')
    if (type(confirmed) is not int or type(frame) is not int or type(ceiling) is not int
            or type(pending) is not int or pending < -1):
        raise ValueError(diverged)
    expected_ceiling = min(frame - 1, confirmed - 1)
    if pending != -1:
        expected_ceiling = min(expected_ceiling, pending)
    if ceiling != max(expected_ceiling, -1):
        raise ValueError(diverged)
    if confirmed <= 0 or (stage.get('state') == 'failed' and ceiling == -1):
        required = set()
    elif not 0 <= ceiling < confirmed:
        raise ValueError(diverged)
    else:
        required = {frame for frame in range(ceiling + 1) if snapshot_retained(frame)}
    if not required <= parsed.keys():
        raise ValueError(omitted)
    if parsed.keys() - required:
        raise ValueError(diverged)
    if any(frame not in expected or expected[frame] != value for frame, value in parsed.items()):
        raise ValueError(diverged)
    return parsed


class StepTimings:
    """The elapsed time of every step of the online probe, next to the step it belongs to."""

    def __init__(self):
        self.steps = []

    def measure(self, name):
        """Measure one step. The elapsed time is recorded even when the step raises."""
        return _MeasuredStep(self, name)

    def record(self, name, elapsed_us, failed=False):
        self.steps.append({'step': name, 'elapsed_us': int(elapsed_us), 'failed': failed})

    def failed(self):
        return next((step for step in self.steps if step['failed']), None)

    def summary(self):
        """The measured durations, ready for the receipt."""
        return [dict(step) for step in self.steps]


class _MeasuredStep:
    """One measured step of the online probe."""

    def __init__(self, timings, name):
        self.timings = timings
        self.name = name
        self.started = 0.0

    def __enter__(self):
        self.started = time.monotonic()
        return self

    def __exit__(self, kind, value, traceback):
        elapsed_us = round((time.monotonic() - self.started) * 1000000)
        self.timings.record(self.name, elapsed_us, failed=kind is not None)
        if kind is not None and value is not None:
            report_step_failure(value, self.timings, self.name, elapsed_us)
        return False


def report_step_failure(error, timings, name, elapsed_us):
    """A rejected run names the step that failed and how long it took."""
    error.step_durations = timings.summary()
    error.failed_step = name
    error.args = (f'online example step {name} failed after {elapsed_us} us: {error}',)


def browser_step_durations(result):
    """The sub-step durations the browser reported, as step names and elapsed times."""
    timings = result.get('timings')
    if not isinstance(timings, dict):
        raise ValueError('online example browser step timings missing')
    durations = []
    for name, value in sorted(timings.items()):
        if not isinstance(name, str) or type(value) is not int or value < 0:
            raise ValueError('online example browser step timing invalid')
        durations.append((f'browser.{name.removesuffix("_us")}', value))
    return durations


def expected_states(histories, count):
    """Independent integer game, fed sender-owned input queues, never remote callbacks."""
    frame, rng = 0, 1701
    players = len(histories)
    x = [120, 360] if players == 2 else [70 + (slot % 4) * 110 for slot in range(players)]
    y = [160, 160] if players == 2 else [80 + (slot >> 2) * 150 for slot in range(players)]
    pending, pending_color, event_id, event_frame = [-1] * players, [0] * players, [0] * players, [-1] * players
    color = [slot % 4 for slot in range(players)]
    states = {}
    for _ in range(count):
        fields = [1, frame, rng]
        for player in range(players):
            fields.extend((x[player], y[player], pending[player], pending_color[player], event_id[player], event_frame[player], color[player]))
        states[frame] = struct.pack(f'<{len(fields)}q', *fields).hex()
        for player in range(players):
            buttons = histories[player][frame]
            x[player] = min(460, max(20, x[player] + 2 * (bool(buttons & 2) - bool(buttons & 1))))
            y[player] = min(280, max(20, y[player] + 2 * (bool(buttons & 8) - bool(buttons & 4))))
            if pending[player] == frame:
                color[player], event_id[player], event_frame[player], pending[player] = pending_color[player], frame * players + player + 1, frame, -1
            rng = (rng * 1103515245 + 12345) & 0x7fffffff
            if frame % 20 == 0:
                pending_color[player], pending[player] = (rng >> 16) % 4, frame + 3
        frame += 1
    return states


def validate_replay_download(value, expected_engine, round_record):
    if (not isinstance(value, dict) or value.get('filename') != 'fortress-online.frrp' or value.get('disabled_peer') is not True
            or not isinstance(value.get('hex'), str) or not re.fullmatch(r'(?:[0-9a-f]{2}){23,16384}', value['hex'])):
        raise ValueError('online replay download missing or unbounded')
    boundaries = value.get('command_boundaries')
    expected = {'accepted': 33792, 'rejected': 33793, 'binary_limit': 16384}
    if (not isinstance(boundaries, dict) or boundaries != expected
            or any(type(boundaries.get(key)) is not int for key in expected)):
        raise ValueError('online replay command envelope boundaries missing or invalid')
    before, after = value.get('before'), value.get('after')
    if (not isinstance(before, dict) or not isinstance(after, dict) or before != after or before.get('state') != 'failed'
            or any(type(boundary.get(key)) is not int for boundary in (before, after) for key in ('frame', 'restores'))
            or not 100 <= before['frame'] <= 256 or before['restores'] < 1):
        raise ValueError('online replay download advanced a stopped match')
    raw = bytes.fromhex(value['hex'])
    version, players, width, frames, skipped, delay, prediction, sync = struct.unpack_from('<HBIIIHBB', raw, 4)
    if (raw[:4] != b'FRRP' or version != 6 or (players, width, skipped, delay, prediction, sync) != (2, 1, 0, 2, 8, 0)
            or not 100 <= frames <= min(before['frame'], 256) or raw[23:24] != b'\0'):
        raise ValueError('online replay configuration differs from the played match')
    capture = round_record.get('replay_capture')
    if (not isinstance(capture, dict) or capture.get('captured') is not True or type(capture.get('code')) is not int or capture['code'] != 0
            or type(capture.get('frame')) is not int or capture['frame'] != frames or frames != before['frame']
            or not isinstance(capture.get('before'), dict) or type(capture['before'].get('frame')) is not int
            or not 100 <= capture['before']['frame'] <= frames):
        raise ValueError('online replay lacks explicit finalized-boundary capture')
    cursor = validate_online_replay_metadata(raw, expected_engine)
    peers = value.get('peers')
    if (not isinstance(peers, list) or len(peers) != 2 or any(not isinstance(peer, dict) or type(peer.get('slot')) is not int for peer in peers)
            or sorted(peer['slot'] for peer in peers) != [0, 1]):
        raise ValueError('online replay original input identities missing')
    histories = [peer.get('inputs') for peer in sorted(peers, key=lambda peer: peer['slot'])]
    if any(not isinstance(history, list) or not frames <= len(history) <= 256
           or any(type(button) is not int or not 0 <= button <= 15 for button in history) for history in histories):
        raise ValueError('online replay original input histories incomplete')
    original = [peer['inputs'] for peer in sorted(round_record['peers'], key=lambda peer: peer['slot'])]
    stopped = round_record['terminal']['frame_after']
    retained = round_record['diagnostics'][1]['before']
    if histories != original or before['frame'] != stopped or before['frame'] != retained['frame'] or before['restores'] != retained['restores']:
        raise ValueError('online replay does not belong to the witnessed round')
    states = validate_online_replay_rows(raw, cursor, version, histories, frames)
    playback = value.get('playback')
    if (not isinstance(playback, dict) or any(type(playback.get(key)) is not int for key in ('decode_code', 'code', 'frames', 'failure_frame'))
            or playback != {'decode_code': 0, 'code': 16, 'frames': frames, 'failure_frame': -1, 'canonical': states[frames]}):
        raise ValueError('downloaded replay did not play back to its independent canonical state')
    return frames


def validate_online_replay_metadata(raw, expected_engine):
    cursor, texts = 24, []
    for _ in range(5):
        size = raw[cursor] if cursor < len(raw) else 129
        field = raw[cursor + 1:cursor + 1 + size]
        if size > 128 or len(field) != size or any(byte < 0x20 or byte > 0x7e for byte in field):
            raise ValueError('online replay metadata malformed')
        texts.append(field.decode('ascii'))
        cursor += 1 + size
    if (not isinstance(expected_engine, str) or not expected_engine or texts[0] != expected_engine or texts[1:] != ['0.1.0',
            'fortress-rollback d124c89080004d96971a629bb0427056ee1805e3', '1701', 'fortress-online-integer-v1']):
        raise ValueError('online replay lost its engine or game metadata')
    return cursor


def validate_online_replay_rows(raw, cursor, version, histories, frames):
    states = expected_states([history[:frames] + [0] for history in histories], frames + 1)
    checksums = 0
    players = len(histories)
    row_bytes = 2 * players
    for frame in range(frames):
        if cursor + row_bytes + 1 > len(raw) or raw[cursor:cursor + players] != bytes(history[frame] for history in histories):
            raise ValueError('online replay differs from original submitted input')
        row = raw[cursor:cursor + row_bytes]
        if row[players:] != bytes([1]) * players:
            raise ValueError('online replay player statuses differ from the played match')
        flag = raw[cursor + row_bytes]
        cursor += row_bytes + 1
        if flag not in (0, 1):
            raise ValueError('online replay contains skipped or malformed frames')
        if flag == 1:
            if raw[cursor:cursor + 16].hex() != game_checksum(states[frame]):
                raise ValueError('online replay checksum differs from canonical history')
            checksums += 1
            cursor += 16
        if raw[cursor:cursor + 16] != hashlib.sha256(row).digest()[:16]:
            raise ValueError('online replay input digest differs from the original row')
        cursor += 16
    if version == 6:
        if raw[cursor:cursor + 16].hex() != game_checksum(states[frames]):
            raise ValueError('online replay terminal checksum differs from canonical final state')
        cursor += 16
        checksums += 1
    if cursor != len(raw) or checksums == 0:
        raise ValueError('online replay missing checksum evidence or has trailing bytes')
    return states


SCHEDULING_FIELDS = ('turns', 'ticks_per_second', 'max_gap_us', 'max_gap_turns', 'max_gap_transport_us',
                     'confirmation_max_gap_us', 'confirmation_max_gap_turns', 'confirmed_frames')


def validate_scheduling(summary, confirmed=None):
    """The host's service cadence and confirmation waits must be published for every room.

    The counters describe one room: the page restarts them with the next room.
    ``confirmed_frames`` counts the frames the page saw confirmed, so it cannot
    exceed the room's own confirmed frontier by more than the frontier's first frame.
    """
    if (not isinstance(summary, dict) or set(summary) != set(SCHEDULING_FIELDS)
            or any(type(summary.get(field)) is not int or summary[field] < 0 for field in SCHEDULING_FIELDS)
            or summary['turns'] < 1 or summary['ticks_per_second'] < 1):
        raise ValueError('online example scheduling summary missing or malformed')
    ticks = summary['ticks_per_second']
    for gap, turns in (('max_gap_us', 'max_gap_turns'), ('confirmation_max_gap_us', 'confirmation_max_gap_turns')):
        if summary[turns] != max(1, summary[gap] * ticks // 1000000):
            raise ValueError('online example scheduling gap disagrees with its nominal turn count')
    # The page cannot confirm more frames than the room itself observed.
    if confirmed is not None and summary['confirmed_frames'] > confirmed + 1:
        raise ValueError('online example scheduling summary claims more confirmations than the room observed')


def validate_suspension(record, expired):
    evidence = record.get('suspension', {})
    label, duration = ('expired', 2500) if expired else ('short', 750)
    if (not isinstance(evidence, dict) or evidence.get('label') != label or evidence.get('method') != 'cdp-debugger-pause'
            or type(evidence.get('requested_ms')) is not int
            or evidence['requested_ms'] != duration or type(evidence.get('frozen_elapsed_us')) is not int
            or not duration * 1000 <= evidence['frozen_elapsed_us'] < 30000000):
        raise ValueError('online example actual page suspension missing')
    peers = evidence.get('peers')
    if not isinstance(peers, list) or len(peers) != 2:
        raise ValueError('online example resumed peers missing')
    frontiers = {peer['page_index']: peer for peer in record['peers']}
    for index, peer in enumerate(peers):
        fields = ('host_before_us', 'host_after_us', 'gap_us', 'protocol_before_us', 'protocol_after_us',
                  'epoch_us', 'frame_before', 'frame_after')
        if (not isinstance(peer, dict) or any(type(peer.get(field)) is not int or peer[field] < 0 for field in fields)
                or peer.get('label') != label or peer.get('session_id') != frontiers[index]['session_id']
                or peer['host_after_us'] - peer['host_before_us'] != peer['gap_us'] or peer['gap_us'] < duration * 1000
                or peer['protocol_before_us'] + peer['epoch_us'] != peer['host_before_us']
                or peer['protocol_after_us'] + peer['epoch_us'] != peer['host_after_us']
                or peer['frame_before'] < 40 or not peer['frame_before'] <= peer['frame_after'] <= peer['frame_before'] + 1):
            raise ValueError('online example truthful bounded resume evidence invalid')
        if expired:
            if (peer.get('state') != 'failed' or not isinstance(peer.get('message'), str) or 'fresh room' not in peer['message']
                    or peer['frame_before'] != peer['frame_after'] or peer['frame_before'] < frontiers[index]['frame']):
                raise ValueError('online example expired suspension advanced or revived gameplay')
        elif (peer.get('state') != 'playing' or peer['gap_us'] > 2000000
                or frontiers[index]['frame'] < peer['frame_after'] + 30):
            raise ValueError('online example short suspension did not recover gameplay')
    if expired:
        frozen = record.get('frozen_frames')
        if (not isinstance(frozen, list) or len(frozen) != 2 or any(not isinstance(frame, dict)
                or type(frame.get('before')) is not int or type(frame.get('after')) is not int or frame.get('state') != 'failed'
                or frame['before'] != peers[index]['frame_after'] or frame['after'] != frame['before'] for index, frame in enumerate(frozen))):
            raise ValueError('online example expired suspension lost its frozen frontier')


def validate_resources(evidence, round_index):
    if not isinstance(evidence, list) or len(evidence) != 2:
        raise ValueError('online example physical teardown missing')
    for closed in evidence:
        fields = ('channels', 'channels_closed', 'connections', 'connections_closed', 'ice_closed', 'websockets', 'websockets_closed')
        if (not isinstance(closed, dict) or any(type(closed.get(field)) is not int or closed[field] < 0 for field in fields)
                or closed['channels'] != 3 * (round_index + 1) or closed['channels_closed'] != closed['channels']
                or closed['connections'] < round_index + 1 or closed['connections_closed'] != closed['connections']
                or closed['ice_closed'] != closed['connections'] or closed['websockets'] != round_index + 1
                or closed['websockets_closed'] != closed['websockets']):
            raise ValueError('online example retained physical channels, ICE connections or websockets')


def validate_socket_loss(record):
    loss = record.get('socket_loss')
    if (not isinstance(loss, dict) or loss.get('kind') != 'signaling-websocket-socket-loss'
            or loss.get('method') != 'tls-proxy-destroy-both-pairs'
            or any(type(loss.get(key)) is not int or loss[key] != expected for key, expected in
                   (('proxy_pairs_before', 2), ('destroyed_pairs', 2), ('proxy_pairs_after', 0)))
            or loss.get('open_websockets_before') != [1, 1]
            or any(type(count) is not int for count in loss.get('open_websockets_before', []))
            or loss.get('upgrades_refused') is not True or loss.get('reopened') is not True
            or loss.get('before_user_leave') is not True or type(loss.get('refused_upgrade_attempts')) is not int
            or not 1 <= loss['refused_upgrade_attempts'] <= 100
            or any(type(loss.get(key)) is not int or not minimum <= loss[key] < 30000000
                   for key, minimum in (('held_elapsed_us', 750000), ('reopened_elapsed_us', 250000)))):
        raise ValueError('online example actual signaling socket loss missing')
    terminal = loss.get('terminal')
    if not isinstance(terminal, list) or len(terminal) != 2:
        raise ValueError('online example socket loss terminal peers missing')
    peers = {peer['page_index']: peer for peer in record['peers']}
    for index, observation in enumerate(terminal):
        if (not isinstance(observation, dict) or observation.get('state') != 'failed'
                or not isinstance(observation.get('message'), str) or 'fresh room' not in observation['message']
                or any(type(observation.get(key)) is not int for key in ('frame_before', 'frame_after'))
                or not peers[index]['frame'] <= observation['frame_before'] <= 256
                or observation['frame_after'] != observation['frame_before']
                or observation.get('session_before') != peers[index]['session_id']
                or observation.get('session_after') != peers[index]['session_id']):
            raise ValueError('online example socket loss advanced or revived gameplay')
    validate_resources(loss.get('resources'), 2)


def validate_held_input(payload, before, peer, minimum_inputs=100, players=2, max_frames=DENSE_SNAPSHOT_FRAMES,
                        frame_limit=None, peer_histories=None, receiver=None):
    raw = bytes.fromhex(payload)
    status_end = 57 + 7 * players
    inputs_start = status_end + 4
    if (len(raw) <= inputs_start or raw[:8] != INPUT_HEADER
            or raw[8:24].hex() != before['session_id'] or raw[24:32] != hashlib.sha256(peer['uuid'].encode('ascii')).digest()[:8]
            or raw[32:40] == bytes(8) or int.from_bytes(raw[40:44], 'little') != len(raw) - 44
            or raw[54:57] != bytes([1, peer['slot'], players])):
        raise ValueError('online example delayed original input header invalid')
    start, ack, count = struct.unpack('<iiH', raw[44:54])
    histories = before.get('inputs')
    limit = max_frames if frame_limit is None else min(max_frames, frame_limit)
    if peer_histories is not None:
        if (not isinstance(peer_histories, dict) or set(peer_histories) != set(range(players))
                or any(not isinstance(rows, list) or len(rows) > max_frames for rows in peer_histories.values())
                or receiver not in peer_histories):
            raise ValueError('online example delayed history inventory invalid')
        ack_limit = min(limit, len(peer_histories[receiver]))
    else:
        ack_limit = limit
    if (not isinstance(histories, list) or not minimum_inputs <= len(histories) <= max_frames
            or any(type(value) is not int or not 0 <= value <= 15 for value in histories)
            or not 0 <= start < len(histories) or not 1 <= count <= len(histories) - start
            or not -1 <= ack < ack_limit
            or len(raw) != inputs_start + count or int.from_bytes(raw[status_end:inputs_start], 'little') != count
            or raw[inputs_start:] != bytes(histories[start:start + count])):
        raise ValueError('online example delayed packet differs from original submitted inputs')
    for slot in range(players):
        offset = 57 + 7 * slot
        status, received, flags = struct.unpack('<BiH', raw[offset:offset + 7])
        slot_limit = min(limit, len(peer_histories[slot])) if peer_histories is not None else limit
        if status != 0 or not -1 <= received < slot_limit or flags != 0:
            raise ValueError('online example delayed input status invalid')
    return start, count


def relay_input_carrier(carrier, peer, roster, count, max_frames=DENSE_SNAPSHOT_FRAMES, frame_limit=None,
                        minimum_inputs=24, peer_histories=None, receiver=None):
    raw = bytes.fromhex(carrier)
    if raw[:1] != b'\x01':
        raise ValueError('pinned relay room did not use addressed delivery')
    sender, envelope, epoch, seq = decode_relay_carrier(raw)
    recipient = peer['uuid'].replace('-', '')
    expected_header = '4653523101' + peer['session_id'] + sender + recipient
    if (sender not in roster or sender == recipient or envelope[:106] != expected_header or int.from_bytes(
            bytes.fromhex(envelope[106:114]), 'little') != len(envelope[114:]) // 2):
        raise ValueError('relay envelope does not match the original sender, recipient and match')
    start, size = validate_held_input(
        envelope[114:], roster[sender], roster[sender], minimum_inputs=minimum_inputs, players=count,
        max_frames=max_frames, frame_limit=frame_limit, peer_histories=peer_histories, receiver=receiver,
    )
    return sender, envelope, epoch, str(seq), start, size


def validate_relay_reconnect(result, count):
    if result.get('passed') is not True or result.get('errors') != []:
        raise ValueError('relay reconnect browser flow failed')
    before, terminal, retired = (result[key] for key in ('before', 'terminal', 'retired'))
    prediction, corrected, fresh = (result[key] for key in ('prediction', 'corrected', 'fresh'))
    roles = (before, terminal, retired, prediction, corrected, fresh, result['released'])
    if count not in (2, 4, 8) or any(not isinstance(peers, list) or len(peers) != count for peers in roles):
        raise ValueError('relay reconnect evidence is missing browser seats')
    if any(peers[0].get('physics_paused') is not True for peers in (before, prediction)):
        raise ValueError('relay receipt sampled an unpaused cut or stale delivery')
    queues = ('pending_packets', 'pending_bytes', 'received_packets', 'received_bytes', 'caller_pending', 'coordinator_pending')
    identity = ('room', 'room_id', 'session_id', 'uuid', 'slot', 'game_lifetime')
    for original, final in ((before, before), (prediction, fresh)):
        roster = {peer['uuid'].replace('-', ''): peer for peer in final}
        if sorted(peer['slot'] for peer in final) != list(range(count)) or len(roster) != count:
            raise ValueError('relay roster did not resolve to distinct slots')
        for index, peer in enumerate(final):
            recipient = peer['uuid'].replace('-', '')
            if (any(peer[key] != original[index][key] for key in identity)
                    or peer['room_id'] != final[0]['room_id'] or peer['session_id'] != final[0]['session_id']
                    or peer['state'] != 'playing' or peer['relay_route'] not in ('relay', 'relay_required') or not peer['deliveries']):
                raise ValueError('relay room changed match identity or did not play over relay')
            if set(peer['wires']) != roster.keys() - {recipient} or peer['wire'] not in peer['wires'].values():
                raise ValueError('relay proof is missing an original sender')
            for source, wire in peer['wires'].items():
                sender, envelope, epoch, seq, start, size = relay_input_carrier(wire['carrier'], peer, roster, count)
                if (sender, envelope, epoch, seq) != (source, wire['envelope'], wire['epoch'], wire['seq']) or wire['from'] != source:
                    raise ValueError('captured relay delivery does not match the original carrier')
                if start + size > 24:
                    raise ValueError('relay receipt sampled outside its verified input prefix')
        by_slot = sorted(final, key=lambda peer: peer['slot'])
        states = expected_states([peer['inputs'] for peer in by_slot], 24)
        if any(peer['confirmed'] < 24 or any(peer['snapshots'].get(str(frame)) != state for frame, state in states.items()) for peer in final):
            raise ValueError('relay confirmed prefix differs from original inputs')
    reconnect = result['reconnect']
    cut_seat = before[0]['uuid'].replace('-', '')
    old_epochs = {peer['wires'][cut_seat]['epoch'] for peer in before[1:]}
    if (any(reconnect[key] != before[0][key] for key in ('room_id', 'uuid'))
            or len(old_epochs) != 1 or not old_epochs.pop() < reconnect['epoch'] <= 0xffffffff):
        raise ValueError('reconnect did not reclaim the original SignalFish seat with a new epoch')
    if before[0]['relay_boundary']['pending_packets'] <= 0:
        raise ValueError('interrupted relay never owned a pending send')
    for index, (live, stopped, after) in enumerate(zip(before, terminal, retired, strict=True)):
        snapshot = stopped['relay_boundary']
        retained_identity = ('session_id', 'uuid', 'slot', 'game_lifetime')
        if (any(peer['state'] != 'failed' or peer['room'] or peer['room_id'] or peer['ready_enabled'] or peer['start_enabled']
                or any(peer[key] != live[key] for key in retained_identity) for peer in (stopped, after))
                or after['reconnect_observer_active'] or stopped['confirmed'] < live['confirmed']
                or any(stopped['snapshots'].get(key) != canonical for key, canonical in live['snapshots'].items())
                or stopped['snapshots'] != after['snapshots'] or any(snapshot[key] for key in queues) or snapshot != after['relay_boundary']
                or (index == 0 and (stopped['frame'], stopped['confirmed']) != (live['frame'], live['confirmed']))):
            raise ValueError('old relay match advanced or retained state across retirement')
    stale = result['stale']
    # A retained sender identity reaches the match check. An absent sender is refused first.
    old_sender = before[0]['wire']['from']
    fresh_senders = {peer['uuid'].replace('-', '') for peer in fresh[1:]}
    stale_code = RELAY_WRONG_SESSION if old_sender in fresh_senders else RELAY_WRONG_SOURCE
    expected = stale['before'] | {'rejected': stale['before']['rejected'] + 1, 'last_receive_code': stale_code}
    if (stale['carrier'] != before[0]['wire']['carrier'] or stale['after'] != expected
            or any(stale['before'][key] != prediction[0]['relay_boundary'][key] for key in ('frame', 'confirmed', 'canonical'))):
        raise ValueError('fresh adapter did not reject exactly one old delivery without queue or state changes')
    histories = [peer['inputs'] for peer in sorted(fresh, key=lambda peer: peer['slot'])]
    states = expected_states(histories, 24)
    fresh_roster = {peer['uuid'].replace('-', ''): peer for peer in fresh}
    for old, predicted, repaired, released, current in zip(before, prediction, corrected, result['released'], fresh, strict=True):
        if (any(old[key] == current[key] for key in ('room_id', 'session_id'))
                or current['game_lifetime'] <= old['game_lifetime'] or any(repaired[key] != current[key] for key in identity)
                or predicted['predicted_frame'] < 2 or not predicted['prediction_save'] or repaired['restores'] <= predicted['restores']
                or repaired['prediction_save'] != states.get(predicted['predicted_frame'] + 1)
                or repaired['prediction_save'] == predicted['prediction_save']
                or not 1 <= len(released) <= 128 or predicted['wire']['carrier'] not in released):
            raise ValueError('explicit restart did not create a freshly corrected match')
        frame = predicted['predicted_frame']
        covering_sources = set()
        for carrier in released:
            sender, _, _, _, start, size = relay_input_carrier(carrier, current, fresh_roster, count)
            if start <= frame < start + size:
                covering_sources.add(sender)
        if covering_sources != fresh_roster.keys() - {current['uuid'].replace('-', '')}:
            raise ValueError('released relay inputs do not cover the corrected frame')
    for name, ordinary_sockets in (('oldResources', 1), ('teardown', 2)):
        if len(result[name]) != count:
            raise ValueError('relay close evidence is incomplete')
        for index, resources in enumerate(result[name]):
            expected_sockets = ordinary_sockets + int(index == 0)
            if resources['websockets'] != expected_sockets or resources['websockets_closed'] != expected_sockets or any(
                    resources[key] for key in ('channels', 'channels_closed', 'connections', 'connections_closed', 'ice_closed')):
                raise ValueError('relay restart left an open signaling socket or created an RTC route')
    return result


def validate_relay_reconnect_controls(result, count):
    cut_seat = result['before'][0]['uuid'].replace('-', '')
    controls = (
        ('unpaused_stale_sample', ('prediction', 0, 'physics_paused'), False, 'unpaused cut or stale delivery'),
        ('missing_sender', ('fresh', 0, 'wires'), {}, 'missing an original sender'),
        ('reused_epoch', ('reconnect', 'epoch'), result['before'][1]['wires'][cut_seat]['epoch'], 'new epoch'),
        ('retained_output', ('retired', 0, 'relay_boundary', 'pending_bytes'), 1, 'retained state'),
        ('retained_sdk_room', ('terminal', 0, 'room_id'), result['before'][0]['room_id'], 'retained state'),
        ('missing_old_delivery', ('stale', 'after'), result['stale']['before'], 'exactly one old delivery'),
        ('missing_correction', ('corrected', 0, 'restores'), result['prediction'][0]['restores'], 'freshly corrected'),
        ('wrong_corrected_bytes', ('corrected', 0, 'prediction_save'), '00', 'freshly corrected'),
        ('open_socket', ('teardown', 0, 'websockets_closed'), 2, 'open signaling socket'),
    )
    if count > 2:
        controls += (('unreleased_sources', ('released', 0), [result['prediction'][0]['wire']['carrier']], 'cover the corrected frame'),)
    outcomes = {}
    for name, path, replacement, message in controls:
        changed = deepcopy(result)
        row = changed
        for key in path[:-1]:
            row = row[key]
        row[path[-1]] = replacement
        try:
            validate_relay_reconnect(changed, count)
        except ValueError as error:
            if message not in str(error):
                raise
            outcomes[name] = str(error)
        else:
            raise ValueError(f'relay reconnect accepted its {name} control')
    return outcomes


def validate_server_restart(record):
    restart = record.get('server_restart')
    if not isinstance(restart, dict) or restart.get('before_user_leave') is not True:
        raise ValueError('online example owned server restart missing')
    stopped, started = restart.get('stopped', {}), restart.get('started', {})
    if (not isinstance(stopped, dict) or not isinstance(started, dict) or stopped.get('kind') != 'stop' or stopped.get('method') != 'sigkill'
            or started.get('kind') != 'start' or type(stopped.get('pid')) is not int or stopped['pid'] <= 0
            or type(stopped.get('exit_code')) is not int or stopped['exit_code'] != -9 or stopped.get('terminal') is not True
            or type(started.get('pid')) is not int or started['pid'] <= 0 or started['pid'] == stopped['pid']
            or type(started.get('previous_pid')) is not int or started['previous_pid'] != stopped['pid']
            or started.get('live') is not True or started.get('ready') is not True
            or type(started.get('port')) is not int or not 1 <= started['port'] <= 65535
            or any(not isinstance(started.get(key), str) or not re.fullmatch('[a-f0-9]{64}', started[key])
                   for key in ('binary_sha256', 'config_sha256'))):
        raise ValueError('online example owned process termination or ready restart invalid')
    for key, minimum in [('held_elapsed_us', 750000), ('restarted_elapsed_us', 250000)]:
        if type(restart.get(key)) is not int or not minimum <= restart[key] < 30000000:
            raise ValueError('online example server restart observation gap invalid')
    boundary, terminal = restart.get('boundary'), restart.get('terminal')
    if any(not isinstance(values, list) or len(values) != 2 for values in (boundary, terminal)):
        raise ValueError('online example restart peer observations missing')
    peers = {peer['page_index']: peer for peer in record['peers']}
    for index, (before, after) in enumerate(zip(boundary, terminal)):
        if not isinstance(before, dict) or not isinstance(after, dict):
            raise ValueError('online example restart peer observations invalid')
        fault = before.get('fault', {})
        held = fault.get('held', [])
        if (type(before.get('pending')) is not int or not 0 <= before['pending'] <= 128
                or type(before.get('relay_pending')) is not int or not 1 <= before['relay_pending'] <= 128
                or type(before.get('frame')) is not int or not peers[index]['frame'] <= before['frame'] <= 256
                or before.get('session_id') != peers[index]['session_id'] or fault.get('armed') is not True or fault.get('pressure') is not True
                or type(fault.get('pending')) is not int or fault['pending'] != 1
                or type(fault.get('reads')) is not int or fault['reads'] < 1 or not isinstance(held, list) or len(held) != 1
                or not isinstance(held[0], str) or not re.fullmatch('[a-f0-9]{2,2048}', held[0]) or len(held[0]) % 2
                or bytes.fromhex(held[0])[:8] != INPUT_HEADER
                or bytes.fromhex(held[0])[8:24].hex() != before['session_id']):
            raise ValueError('online example restart did not retain pressure and original old-room input')
        validate_held_input(held[0], before, peers[index])
        if (after.get('state') != 'failed' or not isinstance(after.get('message'), str) or 'fresh room' not in after['message']
                or after.get('first_message') != after['message']
                or any(type(after.get(key)) is not int for key in ('frame_before', 'frame_after'))
                or not before['frame'] <= after['frame_before'] <= 256 or after['frame_after'] != after['frame_before']
                or after.get('session_before') != before['session_id'] or after.get('session_after') != before['session_id']
                or any(type(after.get(key)) is not int or after[key] != expected for key, expected in
                       [('pending', 0), ('relay_pending', 0), ('delayed_pending', 0), ('delayed_dropped', 1)])):
            raise ValueError('online example server restart advanced, revived or retained failed gameplay')
    validate_resources(restart.get('resources'), 3)


def validate_stale_callbacks(peer):
    evidence = peer.get('stale_callbacks')
    if (not isinstance(evidence, dict) or type(evidence.get('calls')) is not int or evidence['calls'] != 4
            or evidence.get('kinds') != ['protocol_info', 'room_joined', 'lobby_state_changed', 'protocol_error']
            or not isinstance(evidence.get('before'), dict) or not isinstance(evidence.get('after'), dict)):
        raise ValueError('online example old SDK callback delivery missing')
    before = evidence['before']
    if (before.get('state') != 'playing' or before.get('failure') != '' or before.get('has_readied') is not True
            or before.get('all_ready') is not True or before.get('session_id') != peer['session_id'] or before.get('room_id') != peer['room_id']
            or type(before.get('frame')) is not int or not 45 <= before['frame'] <= peer['frame']
            or not isinstance(before.get('message'), str) or not before['message']
            or not isinstance(before.get('info_id'), str) or not re.fullmatch('-?[1-9][0-9]{0,18}', before['info_id'])
            or not -(1 << 63) <= int(before['info_id']) < (1 << 63)
            or not isinstance(before.get('canonical'), str) or not re.fullmatch('[a-f0-9]{272}', before['canonical'])
            or struct.unpack('<17q', bytes.fromhex(before['canonical']))[1] != before['frame']
            or evidence['after'] != before or any(type(evidence['after'].get(key)) is not type(value) for key, value in before.items())):
        raise ValueError('online example old SDK callbacks mutated the fresh match')



def cleanly_stopped_peer(peer):
    """Room cleanup retires the session without inventing a game failure."""
    return (type(peer.get('terminal_reason')) is int and peer['terminal_reason'] == TERMINATED_REASON
            and peer.get('failure') == '' and peer.get('state') in ('failed', 'offline'))


def validate_corrupt_control(record, peers):
    """The corrupt control must reach a restore on every peer and the desync must be caught.

    The corruption is applied while a peer restores a snapshot, so a peer that never rolled back
    never corrupted anything. The witness therefore waits for the restore it needs and records the
    restore counts it waited for. The corrupted peer must terminate with the desync reason and the
    healthy peer must keep its confirmed history.
    """
    control = record.get('corrupt_control')
    if (not isinstance(control, dict) or set(control) != {'restores', 'corrupt_page', 'desync_page', 'desync_reason'}
            or type(control.get('corrupt_page')) is not int or type(control.get('desync_page')) is not int
            or type(control.get('desync_reason')) is not int or control['desync_reason'] != DESYNC_REASON):
        raise ValueError('online example corrupt control evidence missing')
    pages = {peer['page_index']: peer for peer in peers}
    if set(pages) != {0, 1} or control['corrupt_page'] not in pages or control['desync_page'] not in pages:
        raise ValueError('online example corrupt control evidence missing')
    ordered = sorted(peers, key=lambda peer: peer['page_index'])
    corrupt = pages[control['corrupt_page']]
    healthy = [peer for peer in ordered if peer['page_index'] != control['corrupt_page']]
    if (corrupt.get('corrupt') is not True or any(peer.get('corrupt') is not False for peer in healthy)
            or not isinstance(control['restores'], list) or control['restores'] != [peer['restores'] for peer in ordered]
            or any(type(value) is not int or value < 1 for value in control['restores'])):
        raise ValueError('online example corrupt control evidence missing')
    desynced = pages[control['desync_page']]
    if desynced.get('state') != 'failed' or desynced.get('terminal_reason') != DESYNC_REASON:
        raise ValueError('online example corrupt control observed no desync')
    if any(peer.get('terminal_reason') not in (0, DESYNC_REASON) and not cleanly_stopped_peer(peer) for peer in healthy):
        raise ValueError('online example corrupt control lost the healthy peer')


def validate_prediction_gate(record, peers):
    """Both actual predicted callbacks precede release of every staged original input."""
    evidence = record.get('prediction')
    if (not isinstance(evidence, list) or len(evidence) != 2 or any(not isinstance(item, dict) for item in evidence)
            or any(type(item.get('page_index')) is not int for item in evidence)
            or sorted(item['page_index'] for item in evidence) != [0, 1]):
        raise ValueError('online example prediction barrier evidence missing')
    pages = {peer['page_index']: peer for peer in peers}
    retained = {identity['page_index']: identity for identity in record['identity']}
    for item in evidence:
        peer = pages[item['page_index']]
        before, after = item.get('before'), item.get('after')
        identity = {key: peer.get(key) or retained[item['page_index']].get(key) for key in ('room', 'room_id')}
        if (type(item.get('frame')) is not int or type(peer.get('frame')) is not int or not 2 <= item['frame'] < peer['frame']
                or type(peer.get('predicted_frame')) is not int or peer['predicted_frame'] != item['frame']
                or peer['inputs'][2] != (2 if item['page_index'] == 0 else 4)
                or not isinstance(before, dict) or not isinstance(after, dict)
                or any(type(boundary.get(key)) is not int for boundary in (before, after)
                       for key in ('pending', 'bytes', 'released', 'releases'))
                or type(peer.get('game_lifetime')) is not int or peer['game_lifetime'] <= 0
                or type(peer.get('predicted_lifetime')) is not int or peer['predicted_lifetime'] != peer['game_lifetime']
                or any(boundary.get(key) != identity[key] for boundary in (before, after) for key in ('room', 'room_id'))
                or any(boundary.get(key) != peer.get(key) for boundary in (before, after) for key in ('session_id', 'game_lifetime'))
                or any(type(boundary.get('game_lifetime')) is not int for boundary in (before, after))
                or before.get('active') is not True or before.get('failure') != ''
                or not 1 <= before['pending'] <= 256 or not 8 * before['pending'] <= before['bytes'] <= 262144
                or before['released'] != 0 or before['releases'] != 0
                or after.get('active') is not False or after.get('failure') != ''
                or after['pending'] != 0 or after['bytes'] != 0 or after['released'] != before['pending'] or after['releases'] != 1):
            raise ValueError('online example prediction barrier did not precede original delivery')


def validate_result(value, corrupt=False, expected_engine=None):
    if (not isinstance(value, dict) or value.get('passed') is not True or type(value.get('browser_instances')) is not int
            or value['browser_instances'] != 2 or value.get('errors') != [] or value.get('corrupt') is not corrupt):
        raise ValueError('online example browser flow failed')
    rounds = value.get('rounds')
    if not isinstance(rounds, list) or len(rounds) != (1 if corrupt else 5):
        raise ValueError('online example did not restart in a fresh room')
    if any(not isinstance(record, dict) for record in rounds):
        raise ValueError('online example round evidence malformed')
    if not corrupt:
        terminal = rounds[0].get('terminal', {})
        if (not isinstance(terminal, dict) or terminal.get('state') != 'failed' or not isinstance(terminal.get('message'), str)
                or 'fresh room' not in terminal['message'] or type(terminal.get('frame_before')) is not int
                or type(terminal.get('frame_after')) is not int or not 100 <= terminal['frame_before'] <= 256
                or terminal['frame_after'] != terminal['frame_before']):
            raise ValueError('online example peer departure did not stop simulation with actionable recovery')
    rooms, room_ids, identities, comparisons = [], [], [], []
    for round_index, record in enumerate(rounds):
        downloads = record.get('diagnostics')
        if not isinstance(downloads, list) or len(downloads) != 2:
            raise ValueError('online example missing real diagnostic downloads')
        for page_index, download in enumerate(downloads):
            validate_download(download, trace_enabled=not corrupt and round_index == 0 and page_index == 0)
            before, after = download['before'], download['after']
            if (before.get('state') != 'offline' or after.get('state') != 'offline'
                    or before['frame'] != after['frame'] or before['restores'] != after['restores']):
                raise ValueError('online example diagnostic export crossed offline boundary')
        peers = record.get('peers', [])
        if (not isinstance(peers, list) or len(peers) != 2 or any(not isinstance(peer, dict) for peer in peers)
                or any(type(peer.get('slot')) is not int or type(peer.get('page_index')) is not int for peer in peers)
                or sorted(peer['slot'] for peer in peers) != [0, 1] or sorted(peer.get('page_index') for peer in peers) != [0, 1]
                or not isinstance(record.get('room'), str) or not re.fullmatch('[A-Z0-9]{6}', record['room'])):
            raise ValueError('online example frozen player slots invalid')
        peers.sort(key=lambda peer: peer['slot'])
        rooms.append(record['room'])
        identity = record.get('identity')
        if (not isinstance(identity, list) or len(identity) != 2
                or any(not isinstance(value, dict) or type(value.get('page_index')) is not int for value in identity)):
            raise ValueError('online example room identity missing')
        identified = {value['page_index']: value for value in identity}
        if set(identified) != {0, 1}:
            raise ValueError('online example room identity missing')
        identity_rooms = [identified[index].get('room_id') for index in (0, 1)]
        if (any(not isinstance(value, str) or not re.fullmatch(r'[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}', value)
                for value in identity_rooms) or identity_rooms[0] != identity_rooms[1]):
            raise ValueError('online example actual room UUID evidence invalid')
        uuids = [peer.get('room_id') or identified[peer['page_index']].get('room_id') for peer in peers]
        if (any(not isinstance(value, str) or not re.fullmatch(r'[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}', value) for value in uuids)
                or uuids[0] != uuids[1]):
            raise ValueError('online example actual room UUID evidence invalid')
        room_ids.append(uuids[0])
        session_ids = [peer.get('session_id') for peer in peers]
        if (any(not isinstance(identity, str) or not re.fullmatch('[a-f0-9]{32}', identity) for identity in session_ids)
                or session_ids[0] != session_ids[1]):
            raise ValueError('online example peers disagree on the frozen rollback identity')
        identities.append(session_ids[0])
        uuids = [peer.get('uuid') for peer in peers]
        if (any(not isinstance(value, str) or not re.fullmatch(r'[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}', value) for value in uuids)
                or uuids != sorted(uuids) or len(set(uuids)) != 2):
            raise ValueError('online example actual player UUID slots invalid')
        validate_resources(record.get('teardown'), round_index)
        histories = [peer.get('inputs') for peer in peers]
        for history in histories:
            if (not isinstance(history, list) or len(history) < (20 if corrupt else 100) or len(history) > 256
                    or any(type(buttons) is not int or not 0 <= buttons <= 15 for buttons in history)
                    or not any(history) or history[:2] != [0, 0]):
                raise ValueError('actual physical keyboard submission evidence incomplete')
        validate_prediction_gate(record, peers)
        expected = expected_states(histories, min(map(len, histories)))
        for peer in peers:
            intended_desync = (corrupt and peer.get('state') == 'failed' and type(peer.get('terminal_reason')) is int
                               and peer['terminal_reason'] == DESYNC_REASON and isinstance(peer.get('failure'), str) and bool(peer['failure']))
            # Inputs are indexed by scheduled frame, so a complete capture covers every confirmed frame.
            # A desynced peer stops capturing at termination; the session still bounds its confirmation.
            confirmed_limit = (peer['frame'] + INPUT_DELAY if intended_desync and type(peer.get('frame')) is int
                               else len(peer['inputs']) - 1)
            # Cleanup can retire the other peer after the control's actual desync has been observed.
            session_intact = peer.get('failure') == '' and type(peer.get('terminal_reason')) is int and peer['terminal_reason'] == 0
            intentional_cleanup = corrupt and cleanly_stopped_peer(peer)
            if (type(peer.get('restores')) is not int or peer['restores'] < 1 or (peer.get('failure') != '' and not intended_desync)
                    or type(peer.get('confirmed')) is not int or not (20 if corrupt else 90) <= peer['confirmed'] <= confirmed_limit
                    or type(peer.get('frame')) is not int or not 20 <= peer['frame'] <= len(peer['inputs'])
                    or not (intended_desync or session_intact or intentional_cleanup)
                    or (peer.get('room') or identified[peer['page_index']].get('room')) != record['room']):
                raise ValueError('online example rollback or confirmation missing')
            validate_scheduling(peer.get('scheduling'), peer.get('confirmed'))
            page_index = peer['page_index']
            first, second = (2, 8) if page_index == 0 else (4, 1)
            if first not in peer['inputs'] or second not in peer['inputs']:
                raise ValueError('online example actual movement direction changes missing')
            channels = peer.get('rtc', {}).get('channels', [])
            if (len(channels) != 3 or any(type(channel.get('id')) is not int or any(type(channel.get(key)) is not int
                    or channel[key] < 0 for key in ('sent', 'received')) for channel in channels)
                    or sorted(channel.get('id') for channel in channels) != [1, 2, 3]
                    or type(peer.get('delayed')) is not int or peer['delayed'] < 1):
                raise ValueError('online example physical channel or delay inventory incomplete')
            used = [channel for channel in channels if channel.get('sent', 0) or channel.get('received', 0)]
            if len(used) != 1:
                raise ValueError('online example used an unexpected data channel')
            channel = used[0]
            if (channel['id'] != 3 or channel.get('ordered') is not False or channel.get('negotiated') is not True
                    or type(channel.get('maxPacketLifeTime')) is not int or channel['maxPacketLifeTime'] != 1
                    or 'maxRetransmits' not in channel or channel['maxRetransmits'] is not None
                    or any(type(channel.get(key)) is not int or channel[key] < 1 for key in ('sent', 'received'))):
                raise ValueError('online example physical unreliable channel contract missing')
            snapshots = peer.get('snapshots', {})
            if not isinstance(snapshots, dict) or not (8 if corrupt else 60) <= len(snapshots) <= 256:
                count = len(snapshots) if isinstance(snapshots, dict) else 'invalid'
                raise ValueError(f'online example corrected prefix coverage incomplete: page {page_index}, '
                                 f'frame {peer["frame"]}, confirmed {peer["confirmed"]}, snapshots {count}')
            for key, state in snapshots.items():
                if (not isinstance(key, str) or not re.fullmatch('0|[1-9][0-9]{0,2}', key)
                        or not isinstance(state, str) or not re.fullmatch('[a-f0-9]{272}', state)):
                    raise ValueError('online example malformed snapshot inventory')
                frame = int(key)
                if frame >= peer['confirmed'] or frame >= peer['frame'] or frame >= min(map(len, histories)):
                    raise ValueError('online example snapshot exceeds completed confirmed history')
                comparisons.append((page_index, frame, expected[frame], state))
        common = set(peers[0]['snapshots']) & set(peers[1]['snapshots'])
        if len(common) < (6 if corrupt else 50):
            raise ValueError('online example common confirmed history incomplete')
        record['canonical_comparisons'] = sum(len(peer['snapshots']) for peer in peers)
        if round_index == 0 and not corrupt:
            survivor = next(peer for peer in peers if peer['page_index'] == 1)
            if record['terminal']['frame_before'] < survivor['frame']:
                raise ValueError('online example terminal report lost the completed simulation frontier')
        if not corrupt and round_index < 2:
            validate_suspension(record, expired=round_index == 1)
            if round_index == 1:
                validate_resources(record.get('failure_resources'), round_index)
        elif not corrupt and round_index == 2:
            validate_socket_loss(record)
        elif not corrupt and round_index == 3:
            validate_server_restart(record)
        elif not corrupt and round_index == 4:
            held = [value['fault']['held'][0] for value in rounds[3]['server_restart']['boundary']]
            for peer in peers:
                validate_stale_callbacks(peer)
            if (record.get('stale_sent') != held or record.get('stale_received') != [1, 1]
                    or any(type(count) is not int for count in record.get('stale_received', []))
                    or any(type(peer.get('direct_rejected')) is not int or peer['direct_rejected'] != 1 for peer in peers)):
                raise ValueError('online example omitted old-room input delivery in the fresh match')
        elif corrupt:
            validate_corrupt_control(record, peers)
    if (not corrupt and (len(set(rooms)) != 5 or len(set(room_ids)) != 5 or len(set(identities)) != 5)) or value.get('teardown') is not True:
        raise ValueError('online example reused room or retained connections')
    mismatched = {}
    for page_index, frame, expected, state in comparisons:
        if expected != state:
            mismatched.setdefault(page_index, []).append(frame)
    if corrupt:
        # Only the corrupted peer may leave the canonical history. The healthy peer keeps its own prefix.
        corrupt_page = rounds[0]['corrupt_control']['corrupt_page']
        healthy = [page for page in mismatched if page != corrupt_page]
        if healthy:
            raise ValueError('online example healthy peer lost its canonical history')
        if corrupt_page not in mismatched:
            raise ValueError('online example corruption did not reach the canonical state')
        raise ValueError(f'online example canonical prefix mismatch at frame {mismatched[corrupt_page][0]}')
    if mismatched:
        first = next(frame for page_index, frame, expected, state in comparisons if expected != state)
        raise ValueError(f'online example canonical prefix mismatch at frame {first}')
    if not corrupt:
        validate_replay_download(rounds[0].get('replay_download'), expected_engine, rounds[0])
        validate_viewer(value.get('viewer'), rounds[0]['replay_download'])
        histories = [peer['inputs'] for peer in rounds[0]['peers']]
        expected = expected_states(histories, min(map(len, histories)))
        validate_trace_history(rounds[0]['diagnostics'][0]['report'], expected, histories)
        validate_diagnostic_viewer(value.get('diagnostic_viewer'), rounds[0]['diagnostics'][0]['report']['trace'], histories)
    return value


def validate_viewer(value, download):
    if not isinstance(value, dict) or set(value) != {'initial', 'stepped', 'paused', 'restarted', 'rejected', 'completed', 'forward', 'backward'}:
        raise ValueError('online replay viewer controls missing')
    frames = download['playback']['frames']
    for label, row in value.items():
        if (not isinstance(row, dict) or set(row) != {'frame', 'frames', 'playing', 'message', 'state'}
                or type(row['frame']) is not int or type(row['frames']) is not int or row['frames'] != frames
                or row['playing'] is not False or not isinstance(row['message'], str)
                or not isinstance(row['state'], str) or not re.fullmatch(r'[0-9a-f]{272}', row['state'])):
            raise ValueError('online replay viewer control evidence malformed: ' + label)
    histories = [peer['inputs'] for peer in sorted(download['peers'], key=lambda peer: peer['slot'])]
    expected = expected_states(histories, 13)
    initial = value['initial']
    if (value['forward']['frame'] != 12 or value['forward']['state'] != expected[12]
            or value['backward']['frame'] != 6 or value['backward']['state'] != expected[6]
            or initial['frame'] != 0 or value['stepped']['frame'] != 1 or not 4 <= value['paused']['frame'] < frames
            or any(value[label]['frame'] != 0 or value[label]['state'] != initial['state'] for label in ('restarted', 'rejected'))
            or not value['rejected']['message'].startswith('Could not open replay')
            or value['completed']['frame'] != frames or value['completed']['state'] != download['playback']['canonical']
            or not value['completed']['message'].startswith('Replay complete.')):
        raise ValueError('online replay viewer did not reproduce downloaded gameplay and controls')


def validate_diagnostic_viewer(value, trace, histories):
    labels = {'initial', 'stepped', 'restarted', 'rejected', 'completed', 'diverged'}
    if not isinstance(value, dict) or value.keys() != labels:
        raise ValueError('diagnostic viewer control inventory missing')
    rows = trace['frames']
    final_frame = rows[-1]['frame'] + bool(rows[-1]['inputs'])
    if rows[0]['frame'] > min(map(len, histories)):
        raise ValueError('diagnostic viewer initial boundary exceeds original inputs')
    # The captured window can end with speculative inputs after the remote sender stopped.
    # Check its original prefix independently, then reproduce the inputs actually applied by this peer.
    applied = [history[:final_frame + 1] + [0] * max(0, final_frame + 1 - len(history)) for history in histories]
    for row in rows:
        for sample in row['inputs']:
            applied[sample['player']][row['frame']] = int(sample['bytes'], 16)
    states = expected_states(applied, final_frame + 1)
    for label, row in value.items():
        if (not isinstance(row, dict) or row.keys() != {'status', 'state', 'message'} or not isinstance(row['status'], dict)
                or not isinstance(row['message'], str) or not isinstance(row['state'], str) or not re.fullmatch(r'[0-9a-f]{272}', row['state'])):
            raise ValueError('diagnostic viewer observation malformed')
        status = row['status']
        integers = ('code', 'first_boundary', 'last_boundary', 'next_boundary', 'rows_consumed', 'row_count',
                    'game_frame', 'validated_states', 'advanced_frames')
        if (any(type(status.get(field)) is not int for field in integers) or status.get('loaded') is not True
                or status.get('playing') is not False or type(status.get('complete')) is not bool
                or status.get('application_version') != trace['application_version'] or status.get('seed') != trace['seed']
                or status.get('capture_failure') != trace['first_divergence'] or status['row_count'] != len(rows)
                or status['first_boundary'] != rows[0]['frame'] or status['last_boundary'] != rows[-1]['frame']):
            raise ValueError('diagnostic viewer lost captured metadata or boundaries')
    initial = {'loaded': True, 'playing': False, 'code': 0, 'first_boundary': rows[0]['frame'], 'last_boundary': rows[-1]['frame'],
               'next_boundary': rows[0]['frame'], 'rows_consumed': 0, 'row_count': len(rows), 'game_frame': 0,
               'seed': trace['seed'], 'application_version': trace['application_version'], 'capture_failure': trace['first_divergence'], 'session_failure': {},
               'complete': False, 'validated_states': 0, 'advanced_frames': 0, 'failure': {}}
    stepped = dict(initial, rows_consumed=1, validated_states=1, advanced_frames=1,
                   next_boundary=rows[1]['frame'], game_frame=rows[0]['frame'] + 1)
    complete = dict(initial, complete=True, rows_consumed=len(rows), next_boundary=-1, game_frame=final_frame,
                    validated_states=sum(row['state_available'] for row in rows), advanced_frames=sum(bool(row['inputs']) for row in rows))
    changed_index = next(index for index, row in enumerate(rows) if index > 0 and row['state_available'])
    changed = rows[changed_index]
    failed = dict(initial, code=DESYNC_REASON, rows_consumed=changed_index, next_boundary=changed['frame'], game_frame=changed['frame'],
                  validated_states=sum(row['state_available'] for row in rows[:changed_index]),
                  advanced_frames=sum(bool(row['inputs']) for row in rows[:changed_index]),
                  failure={'frame': changed['frame'], 'kind': 'state', 'byte': 24, 'expected_bytes': 136, 'actual_bytes': 136})
    failure = value['diverged']['status'].get('failure')
    if not isinstance(failure, dict) or any(type(failure.get(field)) is not int for field in ('frame', 'byte', 'expected_bytes', 'actual_bytes')):
        raise ValueError('diagnostic viewer failure positions must be integers')
    expected_status = {'initial': initial, 'restarted': initial, 'rejected': initial, 'stepped': stepped, 'completed': complete, 'diverged': failed}
    expected_frame = {'initial': 0, 'restarted': 0, 'rejected': 0, 'stepped': rows[0]['frame'] + 1,
                      'completed': final_frame, 'diverged': changed['frame']}
    if (any(row['status'] != expected_status[label] or row['state'] != states[expected_frame[label]] for label, row in value.items())
            or not value['rejected']['message'].startswith('This viewer needs')):
        raise ValueError('diagnostic viewer controls differ from downloaded canonical history')


def validate_diagnostic_playback(output, trace):
    prefix = 'FORTRESS_DIAGNOSTIC_RESULT '
    records = [line[len(prefix):] for line in output.splitlines() if line.startswith(prefix)]
    if len(records) != 1:
        raise ValueError('online diagnostic reproduction result missing or duplicated')
    report = json.loads(records[0])
    expected = {'code': 16, 'complete': True, 'failure': {},
                'validated_states': sum(row['state_available'] for row in trace['frames']),
                'advanced_frames': sum(bool(row['inputs']) for row in trace['frames'])}
    if (not isinstance(report, dict) or any(type(report.get(key)) is not int for key in ('code', 'validated_states', 'advanced_frames'))
            or report.get('complete') is not True or report != expected or expected['validated_states'] < 2 or expected['advanced_frames'] < 1):
        raise ValueError('downloaded diagnostic did not reproduce all captured canonical boundaries')
    return report


def run_clean_install(command, environment, log):
    """Bound startup and require its completed native witness before accepting installation."""
    command = command + ['--quit-after', '60']
    no_sdk = run(command, environment, log, timeout=30)
    markers = [line.removeprefix('FORTRESS_CLEAN_INSTALL:') for line in no_sdk.splitlines() if line.startswith('FORTRESS_CLEAN_INSTALL:')]
    if len(markers) != 1:
        raise ValueError('clean install did not complete missing-SDK and offline checks')
    no_sdk = json.loads(markers[0])
    if (no_sdk.get('offline_frame') != 24 or type(no_sdk.get('offline_frame')) is not int
            or no_sdk.get('offline_state') != expected_states([[0] * 25, [0] * 25], 25)[24]
            or not isinstance(no_sdk.get('missing_sdk_message'), str)
            or 'SignalFish SDK is missing' not in no_sdk['missing_sdk_message']):
        raise ValueError('clean install local game differs from the independent canonical replay')
    return command, no_sdk


def validate_wide_replay(result, expected_engine):
    recording = result['recording']
    if recording['filename'] != 'fortress-online.frrp' or not re.fullmatch(r'(?:[0-9a-f]{2}){24,16384}', recording['hex']):
        raise ValueError('eight-seat relay download missing or unbounded')
    raw = bytes.fromhex(recording['hex'])
    version, players, width, frames, skipped, delay, prediction, sync = struct.unpack_from('<HBIIIHBB', raw, 4)
    if (raw[:4] != b'FRRP' or (version, players, width, skipped, delay, prediction, sync) != (6, 8, 1, 0, 2, 8, 0)
            or not 24 <= frames <= 256 or raw[23:24] != b'\0'):
        raise ValueError('eight-seat relay replay has the wrong finalized configuration')
    peers = recording['peers']
    original = result['fresh']
    if (len(peers) != 8 or sorted(peer['slot'] for peer in peers) != list(range(8)) or peers[0]['frame'] != frames
            or peers[0]['replay_captured'] is not True
            or any(peer['session_id'] != fresh['session_id'] or peer['slot'] != fresh['slot']
                   or peer['inputs'][:len(fresh['inputs'])] != fresh['inputs'] for peer, fresh in zip(peers, original, strict=True))):
        raise ValueError('wide replay does not belong to the finalized fresh match')
    histories = [peer['inputs'] for peer in sorted(peers, key=lambda peer: peer['slot'])]
    if any(not frames <= len(history) <= 256 or any(type(value) is not int or not 0 <= value <= 15 for value in history) for history in histories):
        raise ValueError('wide replay original input histories incomplete')
    states = validate_online_replay_rows(raw, validate_online_replay_metadata(raw, expected_engine), version, histories, frames)
    opened, completed = recording['opened'], recording['completed']
    if (opened['frame'] != 0 or completed['frame'] != frames
            or any(view['frames'] != frames or view['playing'] is not False or view['state'] != states[frame]
                   for view, frame in ((opened, 0), (completed, frames)))
            or 'including the final state' not in completed['message']):
        raise ValueError('wide browser replay did not reach its validated canonical final state')
    palette = [[255, 127, 80, 255], [100, 149, 237, 255], [255, 215, 0, 255], [60, 179, 113, 255]]
    if recording['pixels'] != palette * 2:
        raise ValueError(f'wide replay viewer did not draw all seats: {recording["pixels"]}')
    return frames


def run_relay_reconnect(browser, environment, output, version, timings, expected_engine):
    rooms = []
    for count in (2, 4, 8):
        stem = f'{version}-relay-{count}'
        command = browser + ['relay-reconnect', str(output / f'{stem}-events.log'), str(count)]
        with timings.measure(f'relay_reconnect_{count}'):
            result = validate_relay_reconnect(json.loads(run_browser(command, environment, output / f'{stem}.log', rooms=2)), count)
            result['negative_controls'] = validate_relay_reconnect_controls(result, count)
            if count == 8:
                result['verified_replay_frames'] = validate_wide_replay(result, expected_engine)
        rooms.append({'players': count, 'command': command, 'result': result})
    return rooms


def validate_online_replans(result):
    phases = ('initial', 'warmup', 'mesh', 'retirement', 'final')
    if result.get('passed') is not True or any(len(result[key]) != 2 for key in (*phases, 'teardown')):
        raise ValueError('online replan witness incomplete')
    validate_resources(result['teardown'], 0)
    initial, warmup, mesh, retirement, final = (sorted(result[key], key=lambda peer: peer['slot']) for key in phases)
    histories = [peer['inputs'] for peer in final]
    common_inputs = min(map(len, histories))
    expected = expected_states(histories, common_inputs)
    if [peer['slot'] for peer in final] != [0, 1] or final[0]['session_id'] != final[1]['session_id']:
        raise ValueError('original rollback roster does not agree')
    comparisons = 0
    for slot, stages in enumerate(zip(initial, warmup, mesh, retirement, final, strict=True)):
        start, warming, direct, cut, end = stages
        if any(type(peer['confirmed']) is not int or not 0 <= peer['confirmed'] < len(peer['inputs']) for peer in stages):
            raise ValueError('online replan confirmation exceeds submitted inputs')
        if any(peer['confirmed'] >= common_inputs for peer in stages):
            raise ValueError('online replan confirmation exceeds the remote input history')
        identity_keys = ('room', 'room_id', 'slot', 'uuid', 'session_id', 'game_lifetime', 'epoch_us', 'server_generation')
        if (any(not start[key] or any(peer[key] != start[key] for peer in stages) for key in identity_keys if key != 'slot')
                or any(peer['slot'] != slot or peer['state'] != 'playing' or peer['failure'] or peer['terminal_reason'] != 0
                       or not peer['resources']['socket_open'] for peer in stages)
                or not 24 <= start['confirmed'] < warming['confirmed'] < direct['confirmed'] <= cut['confirmed']
                or warming['confirmed'] < start['confirmed'] + 12 or warming['signals_held'] is not True or warming['direct_wire']
                or direct['confirmed'] < 100 or cut['physics_paused'] is not True or end['physics_paused'] is not True
                or start['restores'] < 1):
            raise ValueError('online replan restarted, stopped, or lost the original confirmed frontier')
        if end['confirmed'] < max(peer['confirmed'] for peer in retirement) + 16:
            raise ValueError('relay confirmations did not advance beyond retirement')
        plans = [peer['replan'] for peer in (start, direct, end)]
        if ([plan['route'] for plan in plans] != ['relay', 'mesh', 'relay']
                or warming['replan'] != plans[1] or cut['replan'] != plans[1]
                or len({plan['generation'] for plan in plans}) != 3 or plans[1]['generation'] != start['server_generation']
                or not plans[0]['revision'] < plans[1]['revision'] < plans[2]['revision']
                or [peer['resources']['channels'] for peer in (start, direct, end)] != [0, 3, 3]
                or [peer['resources']['closed'] for peer in (start, direct, end)] != [0, 0, 3]
                or start['resources']['connections'] != 0 or direct['resources']['connections'] not in (1, 2)
                or end['resources']['connections'] != direct['resources']['connections']):
            raise ValueError('online replan did not retire and recreate the expected physical routes')
        donor = final[1 - slot]
        direct_start, direct_count = validate_held_input(direct['direct_wire'], donor, donor, minimum_inputs=24)
        if direct_start + direct_count <= warming['confirmed'] + 1:
            raise ValueError('new mesh did not receive original input beyond the earlier relay frontiers')
        for peer, minimum in ((start, 0), (warming, start['confirmed'] + 1), (end, cut['confirmed'] + 1)):
            sender, envelope, _, _ = decode_relay_carrier(bytes.fromhex(peer['relay_wire']))
            header = '4653523101' + peer['session_id'] + donor['uuid'].replace('-', '') + peer['uuid'].replace('-', '')
            if sender != donor['uuid'].replace('-', '') or envelope[:106] != header:
                raise ValueError('replan relay bytes do not belong to the original sender and recipient')
            first, count = validate_held_input(envelope[114:], donor, donor, minimum_inputs=24)
            if first + count <= minimum:
                raise ValueError('replan relay did not receive new original inputs')
        stale = end['late']
        stale_start, stale_count = validate_held_input(stale['wire'], donor, donor, minimum_inputs=100)
        if (stale_start + stale_count <= direct['confirmed'] + 1 or stale['queued'] != [stale['wire']]
                or stale['fenced'] is not True or stale['after'] != []):
            raise ValueError('retired direct receiver accepted its captured original input')
        previous_frontier = -1
        for peer in stages:
            history = {int(frame): state for frame, state in peer['snapshots'].items()}
            required = 0 if peer is cut else 8
            if (sum(previous_frontier < frame < peer['confirmed'] for frame in history) < required
                    or any(frame >= peer['confirmed'] or expected.get(frame) != state for frame, state in history.items())):
                raise ValueError('online replan canonical history differs from original local inputs')
            comparisons += len(history)
            previous_frontier = peer['confirmed']
    return comparisons


def run_online_replans(browser, environment, output, version, timings):
    launch = browser + ['replans', str(output / f'{version}-online-replans-events.log')]
    with timings.measure('browser_replans'):
        result = json.loads(run_browser(launch, environment, output / f'{version}-online-replans.log', rooms=1))
        comparisons = validate_online_replans(result)
        controls = validate_online_replan_controls(result)
    return {'canonical_comparisons': comparisons, 'rejected_controls': controls, 'result': result, 'command': launch}


def validate_online_replan_controls(result):
    def exceed_remote_history(sample):
        local, remote = sample['final']
        local['confirmed'] = len(remote['inputs'])
        missing = max(0, local['confirmed'] + 1 - len(local['inputs']))
        local['inputs'].extend([0] * missing)

    controls = (
        ('released_signaling', 'lost the original confirmed frontier', lambda sample: sample['warmup'][0].update(signals_held=False)),
        ('overconfirmed', 'confirmation exceeds submitted inputs', lambda sample: sample['final'][0].update(confirmed=len(sample['final'][0]['inputs']))),
        ('missing_remote_input', 'confirmation exceeds the remote input history', exceed_remote_history),
        ('stale_frontier', 'beyond retirement', lambda sample: sample['final'][0].update(confirmed=sample['retirement'][0]['confirmed'])),
        ('old_relay_input', 'did not receive new original inputs', lambda sample: sample['final'][0].update(relay_wire=sample['initial'][0]['relay_wire'])),
        ('retired_handler', 'retired direct receiver accepted', lambda sample: sample['final'][0]['late'].update(after=['called'])),
        ('changed_state', 'canonical history differs', lambda sample: sample['mesh'][0]['snapshots'].update({'0': '00' * 136})),
    )
    rejected = []
    for name, message, mutate in controls:
        sample = deepcopy(result)
        mutate(sample)
        try:
            validate_online_replans(sample)
        except ValueError as error:
            if message not in str(error):
                raise ValueError(f'online replan control failed at the wrong boundary: {name}') from error
            rejected.append(name)
        else:
            raise ValueError(f'online replan control escaped detection: {name}')
    return rejected


def wide_mesh_route_checks(stage, *, start, restored, fallback, role, expected_relay):
    """The route acceptance checks for one stage of a wide-mesh receipt.

    `relay_peers` samples one instant. `relay_peers_seen` accumulates every peer
    that reached relay up to that sample within one room; a new room connection
    starts a new capture.
    """
    active_relay = expected_relay if fallback else []
    allowed_carriers = [] if start else expected_relay
    carrier_ids = {uuid.replace('-', '') for uuid in allowed_carriers}
    checks = [('relay_peers', stage['mesh_observation']['relay_peers'], active_relay)]
    if restored:
        checks.append(('relay_peers_seen', stage['mesh_observation']['relay_peers_seen'], expected_relay))
    elif start:
        # The baseline sample has no legitimate relay history. Because the
        # producer's list only grows, a warmup transition that restored before
        # the sample is still visible here; the live list cannot show it.
        checks.append(('relay_peers_seen', stage['mesh_observation']['relay_peers_seen'], []))
    if not start or role:
        checks.append(('relay', set(stage['relay']), carrier_ids))
    return checks


def validate_wide_mesh_reuse(result, count):
    """A page reused for a second room must start the new room with an empty capture."""
    reuse = result.get('reuse')
    if not isinstance(reuse, dict):
        raise ValueError('wide mesh reuse control is missing')
    room_id = reuse.get('room_id')
    if not isinstance(room_id, str) or not room_id:
        raise ValueError('wide mesh reuse control is missing')
    baseline, playing, teardown = reuse.get('baseline'), reuse.get('playing'), reuse.get('teardown')
    if not all(isinstance(rows, list) and len(rows) == count for rows in (baseline, playing, teardown)):
        raise ValueError('wide mesh reuse control is incomplete')
    if any(not isinstance(peer, dict) for peer in (*baseline, *playing)):
        raise ValueError('wide mesh reuse control is incomplete')
    after = result.get('after')
    if not isinstance(after, list) or len(after) != count or any(not isinstance(peer, dict) for peer in after):
        raise ValueError('wide mesh reuse control is incomplete')
    after_room_ids = [peer.get('room_id') for peer in after]
    if any(not isinstance(value, str) or not value for value in after_room_ids):
        raise ValueError('wide mesh reuse control has a malformed room id')
    after_tokens = [peer.get('page_token') for peer in after]
    if any(not isinstance(token, str) or not token for token in after_tokens):
        raise ValueError('wide mesh reuse control has a malformed page token')
    if len(set(after_tokens)) != count:
        raise ValueError('wide mesh reuse control has duplicate first-room pages')
    if len(set(after_room_ids)) != 1:
        raise ValueError('wide mesh reuse control first room ids disagree')
    if room_id in after_room_ids:
        raise ValueError('wide mesh reuse control did not join a fresh room')
    if any(peer.get('room_id') != room_id for peer in (*baseline, *playing)):
        raise ValueError('wide mesh reuse control pages disagree on the second room')
    reuse_tokens = [peer.get('page_token') for peer in (*baseline, *playing)]
    if any(not isinstance(token, str) or not token for token in reuse_tokens):
        raise ValueError('wide mesh reuse control has a malformed page token')
    if (set(peer.get('page_token') for peer in baseline) != set(after_tokens)
            or set(peer.get('page_token') for peer in playing) != set(after_tokens)):
        raise ValueError('wide mesh reuse control did not reuse the same pages')

    def route(peer):
        value = peer.get('mesh_observation')
        return value if isinstance(value, dict) else { }

    def peak(peer, field):
        peaks = route(peer).get('sampled_queue_peaks')
        return peaks.get(field) if isinstance(peaks, dict) else None

    if not any(route(peer).get('relay_peers_seen') for peer in after):
        raise ValueError('wide mesh reuse control has no relay history to clear')
    if not any(type(peak(peer, 'relay_received')) is int and peak(peer, 'relay_received') > 0 for peer in after):
        raise ValueError('wide mesh reuse control has no queue peak to clear')
    # The pre-start sample is before the second room can produce its own transition.
    # A later route change is real gameplay, not evidence that the capture was reused.
    for peer in baseline:
        observed = route(peer)
        if peer.get('state') != 'lobby':
            raise ValueError('wide mesh reuse control did not sample the pre-start baseline')
        if observed.get('relay_peers') != [] or observed.get('relay_peers_seen') != []:
            raise ValueError('wide mesh reuse control inherited relay history')
        direct = peer.get('direct_channels')
        if not isinstance(direct, (dict, list)) or len(direct) != 0:
            raise ValueError('wide mesh reuse control inherited direct channels')
        peaks = observed.get('sampled_queue_peaks')
        if (not isinstance(peaks, dict)
                or any(type(peaks.get(field)) is not int or peaks[field] != 0 for field in WIDE_MESH_QUEUE_FIELDS)):
            raise ValueError('wide mesh reuse control inherited queue peaks')
    for peer in playing:
        observed = route(peer)
        slot = peer.get('slot')
        if type(slot) is not int or not 0 <= slot < count:
            raise ValueError('wide mesh reuse control has a malformed page slot')
        if peer.get('state') != 'playing' or type(peer.get('confirmed')) is not int or peer['confirmed'] < 4:
            raise ValueError('wide mesh reuse control did not reach gameplay')
        if observed.get('route') != 'mesh' or not isinstance(observed.get('generation'), str) or not observed['generation']:
            raise ValueError('wide mesh reuse control did not reach a mesh room')
        direct = peer.get('direct_channels')
        expected_slots = {str(index) for index in range(count) if index != slot}
        if not isinstance(direct, dict):
            raise ValueError('wide mesh reuse control did not reach a direct mesh room')
        direct_slots = set(direct)
        direct_values = list(direct.values())
        if (len(direct_values) != count - 1
                or any(type(value) is not int or value < 0 for value in direct_values)
                or direct_slots != expected_slots
                or len(set(direct_values)) != count - 1):
            raise ValueError('wide mesh reuse control did not reach a direct mesh room')
        if observed.get('relay_peers') != []:
            raise ValueError('wide mesh reuse control left the second room on relay')
        peaks = observed.get('sampled_queue_peaks')
        if (not isinstance(peaks, dict)
                or any(type(peaks.get(field)) is not int or not 0 <= peaks[field] <= 128 for field in WIDE_MESH_QUEUE_FIELDS)):
            raise ValueError('wide mesh reuse control exceeded its packet bound')
    for closed in teardown:
        if (not isinstance(closed, dict)
                or any(type(closed.get(field)) is not int or closed[field] < 0 for field in WIDE_MESH_TEARDOWN_FIELDS)):
            raise ValueError('wide mesh reuse control has malformed teardown fields')
        if (closed['channels'] < 3 * (count - 1) or closed['channels_closed'] != closed['channels']
                or closed['connections'] < count - 1 or closed['connections_closed'] != closed['connections']
                or closed['ice_closed'] != closed['connections'] or closed['websockets'] < 1
                or closed['websockets_closed'] != closed['websockets']):
            raise ValueError('wide mesh reuse control retained a physical resource')


def validate_wide_mesh(result, count, *, silent=False, role=None, require_reuse=False):
    receiver = {'healthy': None, 'firefox': 1}.get(role, 0)
    phases = ('before', 'after') if receiver is None else ('before', 'during', 'after')
    if result.get('passed') is not True or any(len(result[key]) != count for key in (*phases, 'teardown')):
        raise ValueError('wide mesh receipt is incomplete')
    before, after = result['before'], result['after']
    during = result.get('during')
    correction = result.get('correction')
    if receiver is None:
        if correction is not None or during is not None:
            raise ValueError('healthy mesh contains a channel fault')
    elif not isinstance(correction, dict) or type(correction.get('index')) is not int or correction['index'] != receiver:
        raise ValueError('wide mesh correction lacks the selected receiver')
    slots = {peer['slot']: peer for peer in after}
    if set(slots) != set(range(count)) or len({peer['uuid'] for peer in after}) != count or len({peer['session_id'] for peer in after}) != 1:
        raise ValueError('wide mesh peers disagree on the original roster')
    if role:
        for key in ('room', 'room_id'):
            values = [peer.get(key) for peer in after]
            if any(not isinstance(value, str) or not value for value in values):
                raise ValueError('wide mesh peers have a malformed room identity')
            if len(set(values)) != 1:
                raise ValueError('wide mesh peers disagree on the original room')
    histories = [slots[slot].get('inputs') for slot in range(count)]
    if any(not isinstance(rows, list) or not 1 <= len(rows) <= MAX_OBSERVED_FRAMES
           or any(type(value) is not int or not 0 <= value <= 15 for value in rows) for rows in histories):
        raise ValueError('wide mesh input history is invalid')
    stage_peers = {}
    for phase in phases:
        mapping = {peer.get('slot'): peer for peer in result[phase]}
        if set(mapping) != set(slots) or any(mapping[slot].get('uuid') != slots[slot]['uuid'] for slot in slots):
            raise ValueError('wide mesh stage roster differs')
        for slot, peer in mapping.items():
            inputs = peer.get('inputs')
            tail = slots[slot]['inputs']
            confirmed = peer.get('confirmed')
            if (not isinstance(inputs, list) or len(inputs) > MAX_OBSERVED_FRAMES or inputs != tail[:len(inputs)]
                    or type(confirmed) is not int or not -1 <= confirmed < len(inputs)):
                raise ValueError('wide mesh stage history does not cover its frontier')
        stage_peers[phase] = mapping
    for earlier, later in zip(phases, phases[1:]):
        if any(len(stage_peers[earlier][slot]['inputs']) > len(stage_peers[later][slot]['inputs']) for slot in slots):
            raise ValueError('wide mesh stage history does not cover its frontier')
    common = min(map(len, histories))
    expected = expected_states(histories, common)
    comparisons = 0
    for index, (*stages, closed) in enumerate(zip(*(result[key] for key in phases), result['teardown'], strict=True)):
        start, restored = stages[0], stages[-1]
        fallback = stages[1] if during else None
        target = after[1 - index] if fallback and index < 2 else None
        if count == 2 or role:
            # Snapshot N is the state after applying rows [0, N).
            boundary = MIXED_BROWSER_INPUT_BOUNDARY
            if (type(restored.get('confirmed')) is not int or restored['confirmed'] <= boundary
                    or (target and restored.get('replacement') is not True)):
                raise ValueError('mesh did not confirm the input boundary on the expected channel')
            required = (boundary,) if count == 2 else range(1, boundary + 1)
            if any(str(frame) not in restored['snapshots'] for frame in required):
                raise ValueError('mesh omitted the final canonical boundary or an earlier required row')
        poll_packets = 64 if count == 2 else 256
        setup = {'game_slots': count, 'configured_poll_packets': poll_packets, 'socket_poll_packets': poll_packets}
        if any(stage.get('mesh_setup') != setup for stage in stages):
            raise ValueError('wide mesh production setup has the wrong simulation size or poll budget')
        slot = restored['slot']
        mesh_slots = set(slots) - {slot}
        for stage in stages:
            route = stage['mesh_observation']
            original_route = start['mesh_observation']
            minimum_confirmed = -1 if stage is start else 24
            if (stage['state'] != 'playing' or stage['failure'] or stage['terminal_reason'] != 0
                    or any(not stage[key] or stage[key] != start[key] for key in ('room', 'room_id', 'session_id', 'uuid', 'game_lifetime', 'epoch_us'))
                    or stage['slot'] != slot or route['route'] != 'mesh' or not route['generation']
                    or any(route[key] != original_route[key] for key in ('generation', 'revision'))
                    or type(stage['confirmed']) is not int or not minimum_confirmed <= stage['confirmed'] < common):
                raise ValueError('wide mesh gameplay changed identity or lost a confirmed frontier')
            for key in ('direct_pending', 'relay_pending', 'relay_received', 'coordinator_pending'):
                amount = route['sampled_queue_peaks'].get(key)
                if type(amount) is not int or not 0 <= amount <= 128:
                    raise ValueError('wide mesh queue exceeded its packet bound')
        expected_relay = [target['uuid']] if target else []
        target_slots = {target['slot']} if target else set()
        previous = None
        for phase, stage in zip(phases, stages, strict=True):
            is_fallback = stage is fallback
            if previous is not None and stage['confirmed'] <= previous['confirmed']:
                raise ValueError('wide mesh did not extend the confirmed prefix through each route')
            checks = wide_mesh_route_checks(stage, start=stage is start, restored=stage is restored,
                                            fallback=is_fallback, role=role, expected_relay=expected_relay)
            mismatches = [(name, actual, wanted) for name, actual, wanted in checks if actual != wanted]
            if mismatches:
                slot_by_uuid = {peer['uuid'].replace('-', ''): peer_slot for peer_slot, peer in slots.items()}

                def peer_slots(identities):
                    if not isinstance(identities, (list, set)):
                        return identities
                    values = [slot_by_uuid.get(uuid.replace('-', ''), uuid) if isinstance(uuid, str) else uuid for uuid in identities]
                    return sorted(values, key=str) if isinstance(identities, set) else values

                detail = '; '.join(f'{name}={peer_slots(actual)} expected={peer_slots(wanted)}' for name, actual, wanted in mismatches)
                raise ValueError(f'wide mesh fallback changed an unaffected route: {phase} slot {slot}: {detail}')

            peers = mesh_slots - target_slots if is_fallback else mesh_slots
            direct_fence = stage.get('direct_fence') if role and is_fallback else None
            if role and is_fallback and (type(direct_fence) is not int or not start['confirmed'] < direct_fence < stage['confirmed']):
                raise ValueError('wide mesh is missing its post-repair direct observation fence')
            observed = {int(sender): wire for sender, wire in stage['direct'].items()}
            if not peers <= observed.keys():
                raise ValueError('wide mesh is missing a direct input from a healthy link')
            stage_map = stage_peers[phase]
            stage_histories = {sender_slot: stage_peer['inputs'] for sender_slot, stage_peer in stage_map.items()}
            for sender in peers:
                sender_peer = stage_map[sender]
                first, length = validate_held_input(
                    observed[sender], sender_peer, sender_peer, minimum_inputs=1, players=count,
                    max_frames=MAX_OBSERVED_FRAMES, peer_histories=stage_histories, receiver=slot,
                )
                if previous is not None and first + length <= previous['confirmed'] + 1:
                    raise ValueError('wide mesh direct link carried only old inputs')
                if direct_fence is not None and first + length <= direct_fence + 1:
                    raise ValueError('healthy link carried no new original input during fallback')
                if role:
                    channel = stage['direct_channels'][str(sender)]
                    original = start['direct_channels'][str(sender)]
                    replacement = target is not None and stage is restored and sender in target_slots
                    if type(channel) is not int or channel < 1 or (channel != original) != replacement:
                        raise ValueError('wide mesh changed the wrong physical channel')
            previous = stage
        if target:
            if silent:
                if (fallback.get('original_open') is not True or fallback.get('original_closed') is not False
                        or restored.get('original_closed') is not True or restored.get('replacement') is not True):
                    raise ValueError('silent mesh did not use relay on an open channel and restore its replacement')
                drops = fallback.get('silent_drops')
                if type(drops) is not int or (drops <= 0 if index == receiver else drops != 0):
                    raise ValueError('silent mesh lacks one-way loss on the original open channel')
            elif fallback['original_closed'] is not True:
                raise ValueError('wide mesh did not close the original link')
            if index == receiver:
                missing = correction.get('missing')
                predicted = correction.get('predicted')
                confirmed_at_cut = correction.get('confirmed')
                restores_at_cut = correction.get('restores')
                if (any(type(value) is not int for value in (missing, predicted, confirmed_at_cut, restores_at_cut))
                        or not start['restores'] <= restores_at_cut < fallback['restores']
                        or not start['confirmed'] <= confirmed_at_cut < missing <= predicted < fallback['confirmed']
                        or missing < INPUT_DELAY
                        or missing != fallback['missing_frame'] or target['inputs'][missing] == target['inputs'][missing - 1]):
                    raise ValueError('wide mesh did not repair the held input')
                before_map = stage_peers['before']
                before_peer = before_map[target['slot']]
                before_histories = {sender_slot: peer['inputs'] for sender_slot, peer in before_map.items()}
                held_first, held_length = validate_held_input(
                    correction['wire'], before_peer, before_peer, minimum_inputs=1, players=count,
                    max_frames=MAX_OBSERVED_FRAMES, peer_histories=before_histories, receiver=start['slot'],
                )
                if not held_first <= missing < held_first + held_length:
                    raise ValueError('wide mesh held packet does not contain the missing frame')
                if (silent or count == 2 or role) and any(peer['snapshots'].get(str(missing + 1)) != expected[missing + 1] for peer in during):
                    raise ValueError('mesh lacks the corrected boundary on every seat')
            from_id = target['uuid'].replace('-', '')
            carrier = bytes.fromhex(fallback['relay'][from_id]['carrier'])
            if carrier[:1] != b'\x01':
                raise ValueError('wide mesh fallback did not use private relay delivery')
            sender, envelope, _, _ = decode_relay_carrier(carrier)
            header = '4653523101' + start['session_id'] + from_id + start['uuid'].replace('-', '')
            if sender != from_id or envelope[:106] != header:
                raise ValueError('wide mesh relay input belongs to a different endpoint')
            during_map = stage_peers['during']
            during_peer = during_map[target['slot']]
            during_histories = {sender_slot: peer['inputs'] for sender_slot, peer in during_map.items()}
            first, length = validate_held_input(
                envelope[114:], during_peer, during_peer, minimum_inputs=1, players=count,
                max_frames=MAX_OBSERVED_FRAMES, peer_histories=during_histories, receiver=start['slot'],
            )
            if first + length <= start['confirmed'] + 1:
                raise ValueError('wide mesh relay carried only old inputs')
            if (silent or count == 2 or role) and index == receiver:
                repair = fallback.get('repair_relay', {})
                repair_wire = bytes.fromhex(repair.get('carrier', ''))
                if repair_wire[:1] != b'\x01':
                    raise ValueError('mesh lacks a private relay carrier at the correction')
                repair_sender, repair_envelope, _, _ = decode_relay_carrier(repair_wire)
                if repair_sender != from_id or repair_envelope[:106] != header:
                    raise ValueError('mesh correction relay came from a different endpoint')
                repair_first, repair_length = validate_held_input(
                    repair_envelope[114:], during_peer, during_peer, minimum_inputs=1, players=count,
                    max_frames=MAX_OBSERVED_FRAMES, peer_histories=during_histories, receiver=start['slot'],
                )
                if not repair_first <= missing < repair_first + repair_length:
                    raise ValueError('mesh relay packet omits the predicted input')
                if count == 2 or role:
                    arrival, load = repair.get('arrival'), fallback.get('repair_load')
                    if (not isinstance(arrival, dict) or not isinstance(load, dict)
                            or any(type(event.get(key)) is not int for event, key in
                                   ((arrival, 'order'), (arrival, 'restores'), (load, 'order'), (load, 'restores'), (load, 'frame')))
                            or arrival.get('original_channel') != 'closed' or load['frame'] != missing or arrival['order'] >= load['order']
                            or not restores_at_cut <= arrival['restores'] < load['restores'] <= fallback['restores']):
                        raise ValueError('mesh repair carrier did not precede its load on the closed channel')
                    if role:
                        accepted = repair.get('accepted', {})
                        adapter = fallback.get('mesh_repair_acceptance', {})
                        _, _, epoch, seq = decode_relay_carrier(repair_wire)
                        if (type(accepted.get('order')) is not int or not 0 < arrival['order'] < accepted['order'] < load['order']
                                or repair.get('epoch') != epoch or repair.get('seq') != str(seq) or repair.get('envelope') != repair_envelope
                                or accepted.get('wire') != repair_envelope[114:] or accepted.get('input') != f"{target['inputs'][missing]:02x}"
                                or accepted.get('was_absent') is not True or adapter.get('was_absent') is not True
                                or adapter.get('accepted') is not True or adapter.get('carrier_observed') is not True
                                or adapter.get('frame') != missing or adapter.get('slot') != target['slot']
                                or adapter.get('wire') != accepted['wire'] or adapter.get('input') != accepted['input']):
                            raise ValueError('mesh repair carrier does not match the accepted original input')
                    elif (arrival['order'], load['order']) != (1, 2):
                        raise ValueError('mesh repair carrier did not precede its load on the closed channel')
        for stage in stages:
            comparisons += len(validate_observed_snapshots(
                stage, expected,
                omitted='wide mesh omitted canonical checkpoints',
                diverged='wide mesh canonical state diverged from original inputs',
            ))
        if (not isinstance(closed, dict)
                or any(type(closed.get(field)) is not int or closed[field] < 0 for field in WIDE_MESH_TEARDOWN_FIELDS)):
            raise ValueError('wide mesh teardown fields are malformed')
        if (closed['channels'] < 3 * (count - 1) or closed['channels_closed'] != closed['channels']
                or closed['connections'] < count - 1 or closed['connections_closed'] != closed['connections']
                or closed['ice_closed'] != closed['connections'] or closed['websockets'] != 1 or closed['websockets_closed'] != 1):
            raise ValueError('wide mesh retained a physical resource')
    if require_reuse and not isinstance(result.get('reuse'), dict):
        raise ValueError('wide mesh reuse control is missing')
    if result.get('reuse') is not None:
        validate_wide_mesh_reuse(result, count)
    return comparisons


def validate_online_mesh(result, count, *, silent=False, mixed_identity=None, role=None, require_reuse=False):
    if require_reuse and role in MESH_SUSPENSION_ROLES:
        raise ValueError('wide mesh reuse control is not supported for suspension roles')
    if role in MESH_SUSPENSION_ROLES:
        from browser.online_mesh_suspension import validate_suspended_mesh
        comparisons = validate_suspended_mesh(result, silent=role == 'suspended-silent')
    else:
        comparisons = validate_wide_mesh(result, count, silent=silent, role=role, require_reuse=require_reuse)
    if mixed_identity:
        identity = result.get('browser_identity')
        if not isinstance(identity, dict):
            raise ValueError('mixed-browser process identities missing')
        validate_identity({**identity, 'records': [{'peers': result['after']}]}, *mixed_identity)
        pair, versions = mixed_identity
        if role and identity.get('seat_versions') != [versions[pair[index % 2]] for index in range(count)]:
            raise ValueError('wide mesh seat process versions differ from the selected pins')
    return comparisons


def verify_wide_mesh_controls(result, count, *, silent=False, mixed_identity=None, role=None):
    def relay_on_healthy_link(sample):
        sample['after'][2]['relay'].update(sample['after'][sample['correction']['index']]['relay'])

    def missing_direct_input(sample):
        sample['during'][2]['direct'].pop(str(sample['after'][0]['slot']))

    def absent_correction(sample):
        corrected = sample['correction']['index']
        sample['during'][corrected]['restores'] = sample['correction']['restores']

    def broadcast_relay(sample):
        receiver = sample['correction']['index']
        sender = sample['before'][1 - receiver]['uuid'].replace('-', '')
        delivery = sample['during'][receiver]['relay'][sender]
        delivery['carrier'] = delivery['carrier'][2:]

    def fresh_pages(sample):
        for rows, prefix in ((sample['reuse']['baseline'], 'fresh-baseline-'),
                             (sample['reuse']['playing'], 'fresh-playing-')):
            for index, peer in enumerate(rows):
                peer['page_token'] = prefix + str(index)

    def zero_first_peak(sample):
        for peer in sample['after']:
            peer['mesh_observation']['sampled_queue_peaks']['relay_received'] = 0

    def first_room_ids_disagree(sample):
        for stage in ('before', 'during', 'after'):
            if stage in sample:
                sample[stage][1]['room_id'] = 'other-id'

    misplaced_seat_count = 4 if count == 2 else 2
    wrong_poll_budget = 256 if count == 2 else 64
    controls = (
        ('wide_production_seat_count' if count == 2 else 'two_seat_production_game', 'wrong simulation size or poll budget',
         lambda sample: sample['before'][0]['mesh_setup'].update(game_slots=misplaced_seat_count)),
        ('wide_poll_budget' if count == 2 else 'default_poll_budget', 'wrong simulation size or poll budget',
         lambda sample: sample['before'][0]['mesh_setup'].update(configured_poll_packets=wrong_poll_budget, socket_poll_packets=wrong_poll_budget)),
        ('over_capacity_sample', 'exceeded its packet bound',
         lambda sample: sample['after'][0]['mesh_observation']['sampled_queue_peaks'].update(relay_received=129)),
        ('changed_canonical_state', 'canonical state diverged',
         lambda sample: sample['after'][0]['snapshots'].update({'0': '00'})),
    )
    if role == 'healthy':
        controls += (
            ('unexpected_channel_fault', 'contains a channel fault', lambda sample: sample.update(correction={'index': 0})),
            ('healthy_link_replaced', 'changed the wrong physical channel',
             lambda sample: sample['after'][2]['direct_channels'].update({str(sample['after'][0]['slot']): 99})),
        )
    else:
        receiver = result['correction']['index']
        controls += (
            ('broadcast_relay', 'did not use private relay delivery', broadcast_relay),
            ('unchanged_correction_count', 'did not repair the held input', absent_correction),
            ('already_confirmed_at_cut', 'did not repair the held input',
             lambda sample: sample['correction'].update(confirmed=sample['correction']['missing'])),
        )
    if count > 2 and role != 'healthy':
        controls += (
            ('unaffected_relay_after_release', 'changed an unaffected route', relay_on_healthy_link),
            ('missing_healthy_link_input', 'missing a direct input', missing_direct_input),
        )
    if count == 2 or (role and role != 'healthy'):
        controls += (
            ('no_fresh_channel', 'on the expected channel', lambda sample: sample['after'][1].update(replacement=False)),
            ('truncated_confirmed_prefix', 'did not confirm the input boundary',
             lambda sample: sample['after'][1].update(confirmed=MIXED_BROWSER_INPUT_BOUNDARY)),
            ('missing_final_state', 'omitted the final canonical boundary',
             lambda sample: sample['after'][1]['snapshots'].pop(str(MIXED_BROWSER_INPUT_BOUNDARY))),
            ('stale_repair_carrier', 'repair carrier did not precede its load',
             lambda sample: sample['during'][receiver]['repair_relay']['arrival'].update(order=sample['during'][receiver]['repair_load']['order'])),
            ('preclose_repair_carrier', 'repair carrier did not precede its load',
             lambda sample: sample['during'][receiver]['repair_relay']['arrival'].update(original_channel='open')),
        )
    if role and role != 'healthy':
        controls += (
            ('removed_exact_repair_carrier', 'lacks a private relay carrier at the correction',
             lambda sample: sample['during'][receiver]['repair_relay'].pop('carrier')),
            ('wrong_accepted_repair', 'does not match the accepted original input',
             lambda sample: sample['during'][receiver]['repair_relay']['accepted'].update(wire='00')),
            ('previously_received_repair', 'does not match the accepted original input',
             lambda sample: sample['during'][receiver]['mesh_repair_acceptance'].update(was_absent=False)),
            ('unattributed_first_repair', 'does not match the accepted original input',
             lambda sample: sample['during'][receiver]['mesh_repair_acceptance'].update(carrier_observed=False)),
            ('missing_post_repair_fence', 'missing its post-repair direct observation fence',
             lambda sample: sample['during'][2].pop('direct_fence')),
            ('changed_corrected_state', 'lacks the corrected boundary',
             lambda sample: sample['during'][receiver]['snapshots'].update({str(sample['correction']['missing'] + 1): '00'})),
        )
    if silent:
        controls += (
            ('closed_channel', 'relay on an open channel', lambda sample: sample['during'][0].update(original_open=False)),
            ('no_actual_loss', 'lacks one-way loss', lambda sample: sample['during'][0].update(silent_drops=0)),
            ('no_fresh_channel', 'restore its replacement', lambda sample: sample['after'][1].update(replacement=False)),
        )
    if silent or count == 2:
        controls += (
            ('missing_repaired_boundary', 'lacks the corrected boundary',
             lambda sample: sample['during'][1]['snapshots'].pop(str(sample['correction']['missing'] + 1))),
        )
    if silent:
        controls += (
            ('later_relay_carrier', 'relay packet omits the predicted input',
             lambda sample: sample['during'][0].update(repair_relay=sample['during'][0]['later_relay'])),
        )
    if result.get('reuse') is not None:
        controls += (
            ('missing_reuse_control', 'reuse control is missing', lambda sample: sample.pop('reuse')),
            ('baseline_after_start', 'did not sample the pre-start baseline',
             lambda sample: sample['reuse']['baseline'][0].update(state='playing')),
            ('inherited_direct_channel', 'inherited direct channels',
             lambda sample: sample['reuse']['baseline'][0]['direct_channels'].update({'0': 41})),
            ('reused_page_relay_history', 'inherited relay history',
             lambda sample: sample['reuse']['baseline'][0]['mesh_observation'].update(
                 relay_peers=[sample['after'][0]['uuid']], relay_peers_seen=[sample['after'][0]['uuid']])),
            ('inherited_queue_peak', 'inherited queue peaks',
             lambda sample: sample['reuse']['baseline'][0]['mesh_observation']['sampled_queue_peaks'].update(relay_received=9)),
            ('first_room_without_peak', 'no queue peak to clear', zero_first_peak),
            ('first_room_ids_disagree', 'first room ids disagree', first_room_ids_disagree),
            ('fresh_pages', 'did not reuse the same pages', fresh_pages),
            ('reused_page_not_mesh', 'did not reach a mesh room',
             lambda sample: sample['reuse']['playing'][0]['mesh_observation'].update(route='relay')),
            ('missing_direct_link', 'did not reach a direct mesh room',
             lambda sample: sample['reuse']['playing'][0].update(direct_channels={})),
            ('invalid_direct_channel', 'did not reach a direct mesh room',
             lambda sample: sample['reuse']['playing'][0]['direct_channels'].update({'0': None})),
            ('wrong_direct_slot', 'did not reach a direct mesh room',
             lambda sample: sample['reuse']['playing'][0].update(direct_channels={'99': 1, '98': 2, '97': 3})),
            ('missing_gameplay_frontier', 'did not reach gameplay',
             lambda sample: sample['reuse']['playing'][0].update(confirmed=-1)),
            ('unbounded_queue_peak', 'exceeded its packet bound',
             lambda sample: sample['reuse']['playing'][0]['mesh_observation']['sampled_queue_peaks'].update(relay_received=999)),
            ('left_on_relay', 'left the second room on relay',
             lambda sample: sample['reuse']['playing'][0]['mesh_observation'].update(relay_peers=[sample['after'][0]['uuid']])),
            ('malformed_teardown', 'malformed teardown fields',
             lambda sample: sample['reuse']['teardown'][0].update(channels='nine')),
        )
    if mixed_identity:
        controls += (
            ('wrong_browser_seat', 'peer browser allocation differs', lambda sample: sample['after'][1].update(browser='chromium')),
            ('missing_foreground_window', 'Firefox window visibility evidence invalid', lambda sample: sample['after'][1].update(display=None)),
        )
    rejected = []
    for name, message, mutate in controls:
        sample = deepcopy(result)
        mutate(sample)
        try:
            validate_online_mesh(sample, count, silent=silent, mixed_identity=mixed_identity, role=role,
                                 require_reuse=result.get('reuse') is not None)
        except ValueError as error:
            if message not in str(error):
                raise ValueError(f'wide mesh control failed at the wrong boundary: {name}') from error
            rejected.append(name)
        else:
            raise ValueError(f'wide mesh control escaped detection: {name}')
    return rejected


def mesh_room_label(count, *, silent=False, mixed=False, role=None):
    suffix = '-mixed-browser' if mixed else '-silent' if silent else ''
    return f'online-mesh-{count}{suffix}' + (f'-{role}' if role else '')


def run_mesh_room(browser, environment, output, version, timings, count, *, silent=False, mixed_identity=None, role=None):
    label = mesh_room_label(count, silent=silent, mixed=bool(mixed_identity), role=role)
    stem = f'{version}-{label}'
    mode = 'mixed-browser' if mixed_identity else 'wide-mesh-silent' if silent else 'wide-mesh'
    launch = browser + [mode, str(output / f'{stem}-events.log'), str(count)]
    if mixed_identity:
        launch.append(str(MIXED_BROWSER_INPUT_BOUNDARY))
    if role:
        launch.append(role)
    with timings.measure(f'browser_{label.removeprefix("online-").replace("mesh-", "mesh_", 1)}'):
        result = json.loads(run_browser(launch, environment, output / f'{stem}.log', rooms=1))
        comparisons = validate_online_mesh(result, count, silent=silent, mixed_identity=mixed_identity, role=role, require_reuse=silent)
        if role in MESH_SUSPENSION_ROLES:
            from browser.online_mesh_suspension import check_suspension_controls
            controls = check_suspension_controls(result, silent=role == 'suspended-silent')
        else:
            controls = verify_wide_mesh_controls(result, count, silent=silent, mixed_identity=mixed_identity, role=role)
    return {'players': count, 'silent': silent, **({'role': role} if role else {}), 'canonical_comparisons': comparisons,
            'rejected_controls': controls, 'result': result, 'command': launch}


def validate_promotion_room(phases, teardown, original, *, refusal=None, release=None, fences=None):
    if any(len(peers) != 2 for peers in (*phases, teardown, original)):
        raise ValueError('promotion evidence is missing a browser seat')
    promoted = release is not None
    phases = [sorted(peers, key=lambda peer: peer['slot']) for peers in phases]
    final = phases[-1]
    original = sorted(original, key=lambda peer: peer['slot'])
    histories = [peer['inputs'] for peer in original]
    if [peer['slot'] for peer in original] != [0, 1]:
        raise ValueError('promotion original input owners do not match both seats')
    if promoted:
        if len(release) != 2 or fences is None or len(fences) != 2:
            raise ValueError('promotion evidence is missing a release frontier')
        release = sorted(release, key=lambda peer: peer['slot'])
        fences = sorted(fences, key=lambda peer: peer['slot'])
        if any([peer['slot'] for peer in rows] != [0, 1] for rows in (release, fences)):
            raise ValueError('promotion release frontiers do not match both seats')
        for slot, fence in enumerate(fences):
            submitted = release[1 - slot]['submitted']
            admitted = fence['admitted']
            if (type(submitted) is not int or type(admitted) is not int or admitted < -1
                    or not len(phases[1][1 - slot]['inputs']) - 1 <= submitted < len(final[1 - slot]['inputs']) - 1
                    or fence['frame'] != max(submitted, admitted)):
                raise ValueError('promotion relay fence omitted inputs admitted before signaling release')
        boundary = [peer['mesh_boundary'] for peer in phases[1]]
    else:
        if refusal is None or len(refusal) != 2:
            raise ValueError('promotion evidence is missing the refusal frontier')
        boundary = sorted(refusal, key=lambda peer: peer['slot'])
        if [peer['slot'] for peer in boundary] != [0, 1]:
            raise ValueError('promotion refusal frontiers do not match both seats')
    for slot, observed in enumerate(boundary):
        confirmed, submitted = observed['confirmed'], observed['submitted']
        if (type(confirmed) is not int or type(submitted) is not int or not phases[0][slot]['confirmed'] <= confirmed <= submitted
                or not len(phases[0][slot]['inputs']) - 1 <= submitted < len(histories[slot])):
            raise ValueError('promotion event frontier does not fit the original input history')
    expected = expected_states(histories, min(map(len, histories)))
    owners = [dict(peer, inputs=history) for peer, history in zip(final, histories, strict=True)]
    roster = {peer['uuid'].replace('-', ''): peer for peer in owners}
    if ([peer['slot'] for peer in final] != [0, 1] or len(roster) != 2
            or len({peer['session_id'] for peer in final}) != 1):
        raise ValueError('promotion did not retain the original rollback roster')
    initiators = []
    comparisons = 0
    initial_shared = phases[0][0]['snapshots'].keys() & phases[0][1]['snapshots'].keys()
    if any(str(peer['predicted_frame'] + 1) not in initial_shared for peer in phases[0]):
        raise ValueError('promotion did not recapture the corrected prediction boundary on both seats')
    shared_frontier = -1
    for peers in phases:
        frontier = min(peer['confirmed'] for peer in peers)
        shared = peers[0]['snapshots'].keys() & peers[1]['snapshots'].keys()
        if peers is phases[1]:
            shared_frontier = max(shared_frontier, *(peer['confirmed'] for peer in boundary))
        if promoted and peers is final:
            shared_frontier = max(shared_frontier, *(fence['frame'] for fence in fences))
        if sum(shared_frontier < int(frame) < frontier for frame in shared) < 8:
            raise ValueError('promotion lacks common confirmed frames on both seats')
        shared_frontier = frontier
    for slot, (stages, closed) in enumerate(zip(zip(*phases, strict=True), teardown, strict=True)):
        first, last = stages[0], stages[-1]
        prior_length = 0
        for peer in stages:
            prefix = peer['inputs']
            if len(prefix) < prior_length or not peer['confirmed'] < len(prefix) or prefix != histories[slot][:len(prefix)]:
                raise ValueError('promotion changed or truncated a previously submitted input prefix')
            prior_length = len(prefix)
        identity = ('room', 'room_id', 'slot', 'uuid', 'session_id', 'game_lifetime', 'epoch_us', 'socket_index')
        if (any(any(peer[key] != first[key] for key in identity)
                or peer['state'] != 'playing' or peer['failure'] or peer['terminal_reason'] != 0 or peer['socket_open'] is not True
                for peer in stages)
                or not all(first[key] for key in ('room', 'room_id', 'uuid', 'session_id', 'game_lifetime'))
                or first['socket_index'] != int(promoted) or first['restores'] < 1):
            raise ValueError('promotion replaced the original match or missed its correction')
        prediction, restore = first['predicted_frame'], first['first_restore_frame']
        predicted_bytes = first['predicted_boundary']
        if (not 0 <= restore <= prediction < first['confirmed'] - 1 or prediction < 2
                or not re.fullmatch(r'[0-9a-f]{272}', predicted_bytes) or predicted_bytes == expected.get(prediction + 1)):
            raise ValueError('promotion did not recapture the corrected prediction boundary on both seats')
        floor = first['floor']
        if (not isinstance(floor, dict) or floor['topology'] != 'relay' or floor['transport'] != 'relay' or floor['peers'] != []
                or first['replan']['generation'] != floor['generation'] or first['replan']['route'] != 'relay'):
            raise ValueError('promotion room did not start on the server relay floor')
        donor = owners[1 - slot]
        if promoted:
            warming = stages[1]
            plan = last['mesh']
            if (not isinstance(plan, dict) or plan['topology'] != 'mesh' or plan['transport'] != 'webrtc' or plan['fallback'] != 'relay'
                    or len(plan['peers']) != 1 or plan['peers'][0]['player_id'] != donor['uuid']
                    or type(plan['peers'][0]['initiate']) is not bool or warming['mesh'] != plan
                    or plan['generation'] == floor['generation'] or plan['generation'] != last['replan']['generation']
                    or last['replan']['route'] != 'mesh' or warming['replan'] != last['replan']
                    or last['replan']['revision'] <= first['replan']['revision']
                    or warming['signals_held'] is not True or warming['direct_wire'] or last['signals_held'] is not False
                    or first['channels'] != 0 or last['channels'] != 3):
                raise ValueError('promotion did not apply a fresh server mesh plan')
            initiators.append(plan['peers'][0]['initiate'])
            fenced = fences[slot]['frame']
            if last['relay_block_after'] != fenced or any(peer['relay_block_after'] is not None for peer in stages[:-1]):
                raise ValueError('promotion did not confirm new inputs with relay fenced at release')
            start, count = validate_held_input(last['direct_wire'], donor, donor, minimum_inputs=24)
            if start > last['confirmed'] or start + count <= fenced + 1:
                raise ValueError('mesh did not carry new original input beyond the release frontier')
            relay_stage = warming
            donor_boundary = phases[1][1 - slot]['mesh_boundary']
            if donor_boundary['generation'] != plan['generation'] or not 0 <= donor_boundary['submitted'] < len(donor['inputs']):
                raise ValueError('promotion is missing the sender frontier at mesh-plan application')
            relay_minimum = donor_boundary['submitted'] + 1
        else:
            if any(peer['mesh'] is not None or peer['channels'] != 0 or peer['direct_wire'] or peer['replan'] != first['replan'] for peer in stages):
                raise ValueError('refused promotion altered the relay plan')
            relay_stage = last
            relay_minimum = boundary[1 - slot]['submitted'] + 1
        for peer, minimum in ((first, 0), (relay_stage, relay_minimum)):
            _, _, _, _, start, count = relay_input_carrier(peer['relay_wire'], peer, roster, 2)
            if start + count <= minimum:
                raise ValueError('promotion did not carry new original relay input')
        frontier = -1
        for peer in stages:
            confirmed = peer['confirmed']
            snapshots = {int(frame): value for frame, value in peer['snapshots'].items()}
            if (type(confirmed) is not int or not frontier < confirmed < len(expected)
                    or sum(frontier < frame < confirmed for frame in snapshots) < 8
                    or any(frame >= confirmed or expected.get(frame) != value for frame, value in snapshots.items())):
                raise ValueError('promotion canonical history differs from the original inputs')
            comparisons += len(snapshots)
            frontier = confirmed
        if (closed['websockets'] != 1 + int(promoted) or closed['websockets_closed'] != closed['websockets']
                or closed['channels'] != 3 * int(promoted) or closed['channels_closed'] != closed['channels']
                or closed['connections'] < int(promoted) or closed['connections_closed'] != closed['connections']
                or closed['ice_closed'] != closed['connections']):
            raise ValueError('promotion leaked a signaling socket, channel, or connection')
    requester, = [peer for peer in final if peer['request'] is not None]
    response, sdk = requester['response'], requester['promotion']
    outcome = 'SessionPromoted' if promoted else 'OperationFailed'
    if (not isinstance(response, dict) or response['operation_id'] != requester['request'] or sdk.get('code') != 0
            or sdk.get('operation_id') != requester['request'] or sdk.get('result_type') != outcome
            or response['result']['type'] != outcome):
        raise ValueError('SDK did not receive the correlated server promotion outcome')
    if promoted:
        generation = requester['mesh']['generation']
        if (generation != sdk['generation'] or generation != response['result']['data']['generation']
                or any(peer['mesh']['generation'] != generation for peer in final)
                or sorted(initiators) != [False, True] or not any(peer['signal_count'] > 0 for peer in phases[1])):
            raise ValueError('promotion did not confirm the shared generation and reciprocal offerers')
    elif sdk['error_code'] != 'ROOM_SESSION_INCOMPATIBLE' or response['result']['data']['error_code'] != sdk['error_code']:
        raise ValueError('the server did not reject the incompatible seat')
    return comparisons


def validate_online_promotion(result):
    if result.get('passed') is not True or result.get('errors') != []:
        raise ValueError('online promotion browser flow failed')
    return (validate_promotion_room([result['beforeRefusal'], result['refused']], result['refusedTeardown'], result['refusedInputs'],
                                    refusal=result['refusal'])
            + validate_promotion_room([result['initial'], result['warming'], result['direct']], result['teardown'], result['directInputs'],
                                      release=result['release'], fences=result['fences']))


def run_online_promotion(browser, environment, output, version, timings):
    launch = browser + ['promotion', str(output / f'{version}-online-promotion-events.log')]
    with timings.measure('browser_promotion'):
        result = json.loads(run_browser(launch, environment, output / f'{version}-online-promotion.log', rooms=2))
        comparisons = validate_online_promotion(result)

        def remove_shared_frames(sample):
            for seat, peer in enumerate(sample['warming']):
                peer['snapshots'] = {frame: value for frame, value in peer['snapshots'].items() if int(frame) % 2 == seat}

        def omit_corrected_frame(sample):
            peer = sample['initial'][0]
            del peer['snapshots'][str(peer['predicted_frame'] + 1)]

        def relay_from_before_plan(sample):
            donor = sample['warming'][0]
            donor['mesh_boundary']['submitted'] = len(sample['direct'][0]['inputs']) - 1

        def rewrite_original_prefix(sample):
            sample['initial'][0]['inputs'][2] ^= 1

        def direct_before_release(sample):
            receiver = sample['direct'][0]
            packet = bytearray.fromhex(receiver['direct_wire'])
            donor = next(peer for peer in sample['directInputs'] if peer['slot'] != receiver['slot'])
            fence = receiver['relay_block_after']
            count = struct.unpack_from('<H', packet, 52)[0]
            del packet[-count:]
            packet.append(donor['inputs'][fence])
            struct.pack_into('<Ii', packet, 40, len(packet) - 44, fence)
            struct.pack_into('<H', packet, 52, 1)
            struct.pack_into('<I', packet, len(packet) - 5, 1)
            receiver['direct_wire'] = packet.hex()

        def exhaust_event_progress(observed, phase):
            observed['confirmed'] = phase['confirmed'] - 1
            observed['submitted'] = max(observed['submitted'], observed['confirmed'])

        def exhaust_refusal_progress(sample):
            phase = sample['refused'][0]
            observed = next(peer for peer in sample['refusal'] if peer['slot'] == phase['slot'])
            exhaust_event_progress(observed, phase)

        controls = (
            ('unrelated_reply', 'correlated server promotion outcome',
             lambda sample: next(peer for peer in sample['direct'] if peer['response'])['response'].update(operation_id='foreign')),
            ('replacement_match', 'replaced the original match', lambda sample: sample['direct'][0].update(game_lifetime=-1)),
            ('duplicate_offerer', 'reciprocal offerers',
             lambda sample: [peer['mesh']['peers'][0].update(initiate=True) for stage in ('warming', 'direct') for peer in sample[stage]]),
            ('disjoint_history', 'common confirmed frames on both seats', remove_shared_frames),
            ('missing_correction', 'recapture the corrected prediction boundary', omit_corrected_frame),
            ('pre_plan_relay', 'did not carry new original relay input', relay_from_before_plan),
            ('rewritten_original_prefix', 'changed or truncated a previously submitted input prefix', rewrite_original_prefix),
            ('pre_release_direct', 'beyond the release frontier', direct_before_release),
            ('unfenced_post_release_relay', 'with relay fenced at release',
             lambda sample: sample['direct'][0].update(relay_block_after=None)),
            ('relay_admitted_before_fence', 'omitted inputs admitted before signaling release',
             lambda sample: sample['fences'][0].update(admitted=sample['fences'][0]['frame'] + 1)),
            ('refusal_without_new_confirmation', 'common confirmed frames on both seats',
             exhaust_refusal_progress),
            ('plan_without_new_confirmation', 'common confirmed frames on both seats',
             lambda sample: exhaust_event_progress(sample['warming'][0]['mesh_boundary'], sample['warming'][0])),
        )
        rejected = []
        for name, reason, mutate in controls:
            sample = deepcopy(result)
            mutate(sample)
            try:
                validate_online_promotion(sample)
            except ValueError as error:
                if reason not in str(error):
                    raise ValueError(f'online promotion control failed at the wrong boundary: {name}') from error
                rejected.append(name)
            else:
                raise ValueError(f'online promotion control escaped detection: {name}')
    return {'canonical_comparisons': comparisons, 'rejected_controls': rejected, 'result': result, 'command': launch}


def run_online(root, version, engine, sdk, sources, environment, output, certificate, private_key, port, server, *,
               relay_reconnect=False, online_replans=False, wide_mesh=False, online_promotion=False, turn_mesh=False, replay_interruption=False,
               mixed_identity=None, wide_mixed_cases=()):
    project, export = root / version, root / ('export-' + version)
    export.mkdir()
    timings = StepTimings()
    install_command = [sys.executable, str(sources['online_installer']), '--project', str(project)]
    with timings.measure('install'):
        run(install_command, environment, output / f'{version}-install.log')
    installed = {'addon': project / 'addons/fortress_rollback', 'examples': project / 'examples', 'license': project / 'LICENSE',
                 'project': project / 'project.godot', 'preset': project / 'export_presets.cfg'}
    installed_inventory = inventory(installed)
    if (project / '.godot').exists() or (project / 'addons/signal_fish').exists():
        raise ValueError('clean installation contains development cache or optional SDK')
    environment = environment.copy()
    for kind in ('CONFIG', 'CACHE', 'DATA'):
        location = root / f'{version}-user-{kind.lower()}'
        location.mkdir()
        environment['XDG_' + kind + '_HOME'] = str(location)
    command = [str(engine), '--headless', '--path', str(project)]
    with timings.measure('engine_version'):
        actual = run([str(engine), '--version'], environment, output / f'{version}-version.log').strip()
    if not actual.startswith(version + '.stable.'):
        raise ValueError('unexpected online example engine version')
    with timings.measure('no_sdk_import'):
        run(command + ['--editor', '--quit'], environment, output / f'{version}-no-sdk-import.log')
    installed_frozen = freeze_after_import(installed, installed_inventory)
    with timings.measure('no_sdk_check'):
        no_sdk_command, no_sdk = run_clean_install(command + ['--script', str(sources['online_install_check'])],
                                                environment, output / f'{version}-no-sdk.log')
    if inventory(installed) != installed_frozen:
        raise ValueError('clean install runtime sources changed during missing-SDK checks')
    sdk_command = install_command + ['--sdk', str(sdk)]
    with timings.measure('install_sdk'):
        run(sdk_command, environment, output / f'{version}-install-sdk.log')
    # Templates are verified tools, copied into a fresh user directory rather than a cached editor profile.
    template_target = Path(environment['XDG_DATA_HOME']) / 'godot/export_templates' / (version + '.stable')
    template_target.mkdir(parents=True)
    with zipfile.ZipFile(sources['templates_' + version]) as package:
        for member in package.namelist():
            if Path(member).name.startswith('web_'):
                (template_target / Path(member).name).write_bytes(package.read(member))
    documented_export = root / ('documented-export-' + version)
    documented_export.mkdir()
    installed['sdk'] = project / 'addons/signal_fish'
    installed['web_templates'] = template_target
    before_sdk_import = inventory(installed)
    with timings.measure('sdk_import'):
        run(command + ['--editor', '--quit'], environment, output / f'{version}-sdk-import.log')
    installed_frozen = freeze_after_import(installed, before_sdk_import)
    documented_command = command + ['--export-release', 'Web', str(documented_export / 'index.html')]
    with timings.measure('documented_export'):
        run(documented_command, environment, output / f'{version}-documented-export.log')
    if inventory(installed) != installed_frozen:
        raise ValueError('documented export changed installed runtime sources')
    documented_inventory = inventory({'export': documented_export})
    shutil.copyfile(sources['online_bridge'], project / 'bridge.gd')
    shutil.copyfile(sources['diagnostic_cli'], project / 'diagnose_trace.gd')
    project_text = (project / 'project.godot').read_text()
    (project / 'project.godot').write_text(project_text.replace('res://examples/online/online.tscn', 'res://main.tscn'))
    (project / 'main.tscn').write_text('[gd_scene load_steps=2 format=3]\n[ext_resource type="Script" path="res://bridge.gd" id="1"]\n'
        '[node name="ExampleWitness" type="Node"]\nscript = ExtResource("1")\n')
    executed = {'addon': project / 'addons/fortress_rollback', 'sdk': project / 'addons/signal_fish', 'examples': project / 'examples',
                'bridge': project / 'bridge.gd', 'diagnostic_cli': project / 'diagnose_trace.gd', 'project': project / 'project.godot', 'scene': project / 'main.tscn',
                'preset': project / 'export_presets.cfg', 'license': project / 'LICENSE', 'certificate': certificate, 'private_key': private_key}
    executed['web_templates'] = template_target
    frozen = inventory(executed)
    with timings.measure('import'):
        run(command + ['--editor', '--quit'], environment, output / f'{version}-import.log')
    frozen = freeze_after_import(executed, frozen)
    with timings.measure('export'):
        run(command + ['--export-release', 'Web', str(export / 'index.html')], environment, output / f'{version}-export.log')
    exported = inventory({'export': export})
    browser = [str(sources['node']), str(sources['online_browser']), str(export), f'ws://127.0.0.1:{port}/v3/ws']
    from browser.online_replay_interruption import run_replay_interruption
    if relay_reconnect or online_replans or wide_mesh or online_promotion or turn_mesh or replay_interruption or mixed_identity:
        if relay_reconnect:
            evidence = {'rooms': run_relay_reconnect(browser, environment, output, version, timings, no_sdk['engine_identity'])}
        elif mixed_identity:
            cases = wide_mixed_cases or ((2, None),)
            rooms = [run_mesh_room(browser, environment, output, version, timings, count, mixed_identity=mixed_identity, role=role)
                     for count, role in cases]
            if wide_mixed_cases and len({room['result']['after'][0]['room_id'] for room in rooms}) != len(rooms):
                raise ValueError('wide mixed-browser cases did not use fresh rooms')
            evidence = {'rooms': rooms}
        elif wide_mesh:
            evidence = {'rooms': [run_mesh_room(browser, environment, output, version, timings, count, silent=silent)
                                  for count, silent in ((4, False), (8, False), (4, True))]}
        elif turn_mesh:
            from browser.online_turn_mesh import run_turn_mesh
            evidence = run_turn_mesh(browser, environment, output, version, timings, server)
        elif replay_interruption:
            evidence = run_replay_interruption(browser, environment, output, version, timings, no_sdk['engine_identity'])
        elif online_promotion:
            evidence = run_online_promotion(browser, environment, output, version, timings)
        else:
            evidence = run_online_replans(browser, environment, output, version, timings)
        server.verify_live()
        if inventory(executed) != frozen or inventory({'export': export}) != exported or inventory({'export': documented_export}) != documented_inventory:
            raise ValueError('online example executed sources changed')
        return ({'engine': actual, **evidence, 'steps': timings.summary()},
                {'engine': actual, 'source_inventory': frozen, 'export_inventory': exported})
    clean_command = browser + ['clean', str(output / f'{version}-online-events.log')]
    offset = len(server.events)
    with timings.measure('browser_flow'):
        result = validate_result(json.loads(run_browser(clean_command, environment, output / f'{version}-online.log', rooms=5)),
                                 expected_engine=no_sdk['engine_identity'])
        durations = browser_step_durations(result)
    for name, elapsed_us in durations:
        timings.record(name, elapsed_us)
    if (output / f'{version}-online-replay.frrp').read_bytes().hex() != result['rounds'][0]['replay_download']['hex']:
        raise ValueError('saved replay artifact differs from the downloaded bytes')
    diagnostic_path = (output / f'{version}-diagnostic.json').resolve()
    diagnostic_path.write_text(json.dumps(result['rounds'][0]['diagnostics'][0]['report']), encoding='utf-8')
    diagnostic_command = command + ['--script', 'res://diagnose_trace.gd', '--', str(diagnostic_path)]
    with timings.measure('diagnostic_reproduction'):
        diagnostic_output = run(diagnostic_command, environment, output / f'{version}-diagnostic-reproduction.log')
    diagnostic_result = validate_diagnostic_playback(diagnostic_output, result['rounds'][0]['diagnostics'][0]['report']['trace'])
    restart = result['rounds'][3]['server_restart']
    if server.events[offset:] != [restart['stopped'], restart['started']]:
        raise ValueError('browser process evidence disagrees with owned handles')
    server.verify_live()
    control_command = browser + ['corrupt', str(output / f'{version}-online-corrupt-events.log')]
    with timings.measure('corrupt_control'):
        control = json.loads(run_browser(control_command, environment, output / f'{version}-online-corrupt.log', rooms=1))
        try:
            validate_result(control, corrupt=True, expected_engine=no_sdk['engine_identity'])
        except ValueError as error:
            if not str(error).startswith('online example canonical prefix mismatch at frame '):
                raise
            result['restore_mutation'] = {'rejected': True, 'reason': str(error), 'teardown': control['teardown'], 'command': control_command,
                                          'corrupt_control': control['rounds'][0].get('corrupt_control')}
        else:
            raise ValueError('online example accepted altered restored game state')
    interruption = run_replay_interruption(browser, environment, output, version, timings, no_sdk['engine_identity'])
    replan = run_online_replans(browser, environment, output, version, timings)
    promotion = run_online_promotion(browser, environment, output, version, timings)
    silent_mesh = run_mesh_room(browser, environment, output, version, timings, 4, silent=True)
    server.verify_live()
    if (inventory(executed) != frozen or inventory({'export': export}) != exported
            or inventory({'export': documented_export}) != documented_inventory):
        raise ValueError('online example executed sources changed')
    print(f'online {version} steps: ' + ', '.join(f'{step["step"]}={step["elapsed_us"]}us' for step in timings.steps),
          file=sys.stderr, flush=True)
    return ({'engine': actual, 'command': clean_command, 'result': result, 'steps': timings.summary(), 'replans': replan, 'promotion': promotion,
             'silent_mesh': silent_mesh, 'replay_interruption': interruption,
             'diagnostic_reproduction': {'command': diagnostic_command, 'result': diagnostic_result},
             'clean_install': {'install_command': install_command, 'sdk_command': sdk_command, 'no_sdk_command': no_sdk_command,
                               'import_commands': [command + ['--editor', '--quit']],
                               'engine_user_directories': {key: environment[key] for key in ('XDG_CONFIG_HOME', 'XDG_CACHE_HOME', 'XDG_DATA_HOME')},
                               'no_sdk': no_sdk, 'documented_export_command': documented_command, 'fresh_user_directories': True,
                               'installed_inventory': installed_inventory, 'documented_inventory': installed_frozen,
                               'documented_export_inventory': documented_inventory}},
            {'engine': actual, 'source_inventory': frozen, 'export_inventory': exported})
