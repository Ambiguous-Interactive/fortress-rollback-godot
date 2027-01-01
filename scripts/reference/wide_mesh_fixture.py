"""Build one synthetic wide-mesh receipt, small enough to keep beside its test.

The real receipt is a 120 KB browser artifact. `validate_wide_mesh` reads a
fixed set of fields, so this module produces exactly those fields from the same
independent integer game the validator itself uses. A case can then state a
route observation directly, which is what the route acceptance rules are about.
"""
import hashlib
import struct

from online_example_probe import (DENSE_SNAPSHOT_FRAMES, MAX_OBSERVED_FRAMES, MIXED_BROWSER_INPUT_BOUNDARY,
                                  SPARSE_SNAPSHOT_INTERVAL, expected_states)
from wire import INPUT_HEADER

COUNT = 4
GENERATION = 'f0e1d2c3-b4a5-9687-8796-a5b4c3d2e1f0'
REVISION = 2
BEFORE_CONFIRMED = 2
AFTER_CONFIRMED = 48


def uuid(slot):
    return f'00000000-0000-0000-0000-{slot + 1:012x}'


def _history(slot, frames):
    """Sender-owned button rows, varied per seat and frame."""
    return [(frame * 17 + slot * 31 + 1) & 15 for frame in range(frames)]


def _held_input(slot, history, start, count, players=COUNT, *, ack=-1, received=None):
    """One direct input packet in the shipped v3 layout `validate_held_input` reads."""
    if received is None:
        received = min(250, len(history) - 1)
    raw = bytearray(INPUT_HEADER)
    raw += bytes.fromhex('a1' * 16)
    raw += hashlib.sha256(uuid(slot).encode('ascii')).digest()[:8]
    raw += (1).to_bytes(8, 'little')
    raw += bytes(4)  # length, filled after the payload is complete
    raw += struct.pack('<iiH', start, ack, count) + bytes([1, slot, players])
    for _ in range(players):
        raw += struct.pack('<BiH', 0, received, 0)
    raw += struct.pack('<I', count) + bytes(history[start:start + count])
    raw[40:44] = struct.pack('<I', len(raw) - 44)
    return raw.hex()


def _sampled(states, confirmed):
    """Canonical rows the producer retains: dense below 256, then every 16 frames."""
    return {
        str(frame): states[frame] for frame in range(max(confirmed, 0))
        if frame < DENSE_SNAPSHOT_FRAMES or frame % SPARSE_SNAPSHOT_INTERVAL == 0
    }


def _activation(local_slot, remote_slot, order, trigger):
    return {
        'local_slot': local_slot,
        'remote_slot': remote_slot,
        'trigger': trigger,
        'order': order,
        'transport_us': 1000 + order,
        'direct_since_us': 10,
        'last_direct_us': 5,
        'last_relay_us': -1,
        'silence_limit_us': 1200000,
        'revision': REVISION,
        'page_us': 2000 + order,
        'last_gameplay_channel': {'id': 1, 'state': 'open'},
    }


def _stage(slot, *, confirmed, sampled, direct, channels, inputs,
           relay_peers=(), relay_peers_seen=(), activations=()):
    return {
        'slot': slot,
        'uuid': uuid(slot),
        'inputs': inputs,
        'session_id': 'a1' * 16,
        'room': 'room',
        'room_id': 'room-id',
        'game_lifetime': 1,
        'epoch_us': 1000,
        'state': 'playing',
        'failure': '',
        'terminal_reason': 0,
        'frame': max(confirmed + 1, 0),
        'confirmed': confirmed,
        'pending_rollback_frame': -1,
        'snapshots': sampled,
        'snapshot_ceiling': max(-1, confirmed - 1),
        'mesh_setup': {'game_slots': COUNT, 'configured_poll_packets': 256, 'socket_poll_packets': 256},
        'mesh_observation': {
            'route': 'mesh',
            'generation': GENERATION,
            'revision': REVISION,
            'relay_peers': list(relay_peers),
            'relay_peers_seen': list(relay_peers_seen),
            'sampled_queue_peaks': {'direct_pending': 0, 'relay_pending': 0, 'relay_received': 0, 'coordinator_pending': 0},
        },
        'route_trace': {'first_activations': list(activations), 'first_after_direct': []},
        'relay': {},
        'direct': direct,
        'direct_channels': channels,
    }


def receipt(*, warmup_relay=None, warmup_trigger='receive_silence', before_confirmed=BEFORE_CONFIRMED,
            after_confirmed=AFTER_CONFIRMED):
    """A passing healthy room, optionally recording a warmup relay transition.

    `warmup_relay` is `(watcher_slot, remote_slot)`: that page saw the remote
    reach relay and restore to direct before the baseline sample. The producer's
    `relay_peers_seen` only grows, so the transition stays in every later
    sample, exactly as `online_bridge.gd` accumulates it. `warmup_trigger`
    labels the activation with the coordinator trigger that caused it; a
    `plan_revision` transition has the same cumulative shape.
    """
    if warmup_trigger not in ('receive_silence', 'plan_revision'):
        raise ValueError('a warmup relay trigger is receive_silence or plan_revision')
    if not MIXED_BROWSER_INPUT_BOUNDARY < after_confirmed < MAX_OBSERVED_FRAMES:
        raise ValueError('a wide-mesh fixture confirmation must exceed its input boundary and fit the observed frame window')
    if not -1 <= before_confirmed < after_confirmed:
        raise ValueError('a wide-mesh fixture start confirmation must precede its final confirmation')
    history_frames = min(MAX_OBSERVED_FRAMES, max(AFTER_CONFIRMED + 2, after_confirmed + 2))
    histories = [_history(slot, history_frames) for slot in range(COUNT)]
    before_frames = min(history_frames, max(12, before_confirmed + 3))
    before_histories = [rows[:before_frames] for rows in histories]
    states = expected_states(histories, after_confirmed)
    watcher, remote = warmup_relay if warmup_relay is not None else (None, None)
    if watcher is not None:
        if not 0 <= watcher < COUNT or not 0 <= remote < COUNT or watcher == remote:
            raise ValueError('a warmup relay transition names two distinct seats')
    before_direct = {str(peer): _held_input(peer, before_histories[peer], 0, 12) for peer in range(COUNT)}
    long = after_confirmed >= DENSE_SNAPSHOT_FRAMES
    ack = after_confirmed - 1 if long else -1
    received = after_confirmed - 2 if long else None
    after_start = after_confirmed - 12
    if after_start + 12 <= before_confirmed + 1:
        after_start = before_confirmed - 10
    after_direct = {
        str(peer): _held_input(peer, histories[peer], after_start, 12, ack=ack, received=received)
        for peer in range(COUNT)
    }
    # One physical channel per peer, stable across every stage of the room.
    channels = {str(peer): peer + 1 for peer in range(COUNT)}

    def seen_for(slot):
        return [uuid(remote)] if watcher == slot else []

    def activations_for(slot):
        return [_activation(slot, remote, 1, warmup_trigger)] if watcher == slot else []

    before = [
        _stage(slot, confirmed=before_confirmed, sampled=_sampled(states, before_confirmed), direct=before_direct,
               channels=channels, inputs=before_histories[slot], relay_peers_seen=seen_for(slot),
               activations=activations_for(slot))
        for slot in range(COUNT)
    ]
    after = [
        _stage(slot, confirmed=after_confirmed, sampled=_sampled(states, after_confirmed),
               direct=after_direct, channels=channels, inputs=histories[slot], relay_peers_seen=seen_for(slot))
        for slot in range(COUNT)
    ]
    return {
        'passed': True,
        'before': before,
        'after': after,
        'teardown': [
            {'channels': 3 * (COUNT - 1), 'channels_closed': 3 * (COUNT - 1),
             'connections': COUNT - 1, 'connections_closed': COUNT - 1, 'ice_closed': COUNT - 1,
             'websockets': 1, 'websockets_closed': 1}
            for _ in range(COUNT)
        ],
    }
