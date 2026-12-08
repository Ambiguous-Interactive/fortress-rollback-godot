"""Build one synthetic wide-mesh receipt, small enough to keep beside its test.

The real receipt is a 120 KB browser artifact. `validate_wide_mesh` reads a
fixed set of fields, so this module produces exactly those fields from the same
independent integer game the validator itself uses. A case can then state a
route observation directly, which is what the route acceptance rules are about.
"""
import hashlib
import struct

from online_example_probe import MIXED_BROWSER_INPUT_BOUNDARY, expected_states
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


def _held_input(slot, history, start, count, players=COUNT):
    """One direct input packet in the shipped v3 layout `validate_held_input` reads."""
    raw = bytearray(INPUT_HEADER)
    raw += bytes.fromhex('a1' * 16)
    raw += hashlib.sha256(uuid(slot).encode('ascii')).digest()[:8]
    raw += (1).to_bytes(8, 'little')
    raw += bytes(4)  # length, filled after the payload is complete
    raw += struct.pack('<iiH', start, -1, count) + bytes([1, slot, players])
    for _ in range(players):
        raw += struct.pack('<BiH', 0, 250, 0)
    raw += struct.pack('<I', count) + bytes(history[start:start + count])
    raw[40:44] = struct.pack('<I', len(raw) - 44)
    return raw.hex()


def _sampled(states, confirmed):
    """Canonical rows the validator may compare: every boundary row plus later samples."""
    rows = {str(frame): states[frame] for frame in range(MIXED_BROWSER_INPUT_BOUNDARY + 1)}
    rows.update({str(frame): states[frame] for frame in range(MIXED_BROWSER_INPUT_BOUNDARY + 1, confirmed, 4)})
    return rows


def _activation(local_slot, remote_slot, order):
    return {
        'local_slot': local_slot,
        'remote_slot': remote_slot,
        'trigger': 'receive_silence',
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


def _stage(slot, *, confirmed, sampled, direct, channels, relay_peers=(), relay_peers_seen=(), activations=()):
    return {
        'slot': slot,
        'uuid': uuid(slot),
        'inputs': _history(slot, AFTER_CONFIRMED + 2),
        'session_id': 'a1' * 16,
        'room': 'room',
        'room_id': 'room-id',
        'game_lifetime': 1,
        'epoch_us': 1000,
        'state': 'playing',
        'failure': '',
        'terminal_reason': 0,
        'confirmed': confirmed,
        'snapshots': sampled,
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


def receipt(*, warmup_relay=()):
    """A passing healthy room, optionally recording a warmup relay transition.

    `warmup_relay` names the remote slots that reached relay before the
    baseline sample was taken; the live list is empty again by then.
    """
    histories = [_history(slot, AFTER_CONFIRMED + 2) for slot in range(COUNT)]
    states = expected_states(histories, AFTER_CONFIRMED)
    activations = [_activation(0, remote, order) for order, remote in enumerate(warmup_relay, start=1)]
    seen = [uuid(remote) for remote in warmup_relay]
    before_direct = {str(remote): _held_input(remote, histories[remote], 0, 12) for remote in range(COUNT)}
    after_direct = {str(remote): _held_input(remote, histories[remote], AFTER_CONFIRMED - 12, 12)
                    for remote in range(COUNT)}
    # One physical channel per peer, stable across every stage of the room.
    channels = {str(remote): remote + 1 for remote in range(COUNT)}
    before = [
        _stage(slot, confirmed=BEFORE_CONFIRMED, sampled={}, direct=before_direct, channels=channels,
               relay_peers_seen=seen, activations=activations if slot == 0 else ())
        for slot in range(COUNT)
    ]
    after = [
        _stage(slot, confirmed=AFTER_CONFIRMED, sampled=_sampled(states, AFTER_CONFIRMED),
               direct=after_direct, channels=channels)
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
