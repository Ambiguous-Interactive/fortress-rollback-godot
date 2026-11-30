"""Verify the exported spectator gap, strict expiry and explicit fresh room."""
import re
from struct import pack


LIFECYCLE = 'lifecycle'
HOST_TIMEOUT_US = 10_000_000
HELD_ROW, PAUSED_FRAME, END_FRAME = 44, 42, 48
# The GDScript session and transport codes live in separate enums.
STALL, PROTOCOL_FAILED = 3, 23
INVALID_ENVELOPE, WRONG_SOURCE, PEER_FAILURE = 4, 5, 12


def require(row, expected, label):
    if not isinstance(row, dict) or any(type(row.get(k)) is not type(v) or row[k] != v for k, v in expected.items()):
        raise ValueError('incomplete spectator lifecycle evidence: ' + label)


def require_room_pair(original, restarted, control, fresh_control, expired_remote, fresh_remote):
    identities = []
    for record, inspection, remote in [(original, control, expired_remote), (restarted, fresh_control, fresh_remote)]:
        admission = getattr(inspection, 'admission', None)
        if not isinstance(admission, dict) or inspection.received != 1:
            raise ValueError('missing spectator lifecycle admission')
        require(record, {name: admission.get(name) for name in ('room', 'viewer')}, 'admitted room and viewer')
        identities.extend([admission.get('room'), admission.get('host'), admission.get('viewer'), remote])
        if any(type(admission.get(key)) is not str or re.fullmatch(r'[0-9a-f]{64}', admission[key]) is None for key in ('identity', 'key')):
            raise ValueError('missing authenticated stream identity')
    if (any(type(value) is not str or re.fullmatch(r'[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}', value) is None
            for value in identities) or len(set(identities)) != len(identities)
            or control.admission['identity'] == fresh_control.admission['identity']
            or control.admission['key'] == fresh_control.admission['key']
            or control.done is not None or fresh_control.done != {'complete': True}):
        raise ValueError('spectator restart did not establish an independently authorized lifetime')


def canonical(frame):
    return pack('<qqq', frame, *(sum(((tick * stride) % 8 + 1) * (tick + 1) for tick in range(frame)) for stride in (3, 7))).hex()


def validate_boundaries(expired, restarted, expired_seats, fresh_seats, control, fresh_control):
    original = expired.get('result')
    fresh = restarted.get('result')
    old_host, old_remote = (expired_seats[role] for role in ('host', 'remote'))
    require(expired, {'donePostCount': 0, 'viewerSocketClosed': True}, 'no completion before expiry and closed viewer')
    require(restarted, {'viewerSocketClosed': True}, 'closed restarted viewer')
    require(original, {
        'passed': True, 'frames': PAUSED_FRAME, 'compared': PAUSED_FRAME, 'viewer_seated': False,
        'stalled': STALL, 'tail_pending': 5, 'simulations': PAUSED_FRAME, 'state': canonical(PAUSED_FRAME),
        'before_timeout_us': 1, 'expiry_code': PEER_FAILURE, 'expiry_peer_code': PROTOCOL_FAILED, 'accepted_at_expiry': 0,
    }, 'exact expiry and stalled canonical state')
    require_room_pair(original, fresh, control, fresh_control, old_remote.get('player_uuid'), fresh_seats['remote'].get('player_uuid'))
    require(original, {'selected_host': control.admission['host']}, 'original selected host')
    require(old_host, {'tail_frame': HELD_ROW}, 'held tail frame')
    require(fresh, {'state': canonical(END_FRAME)}, 'fresh final canonical state')
    rollbacks = old_host.get('host_rollbacks')
    if type(rollbacks) is not int or rollbacks < 1:
        raise ValueError('missing host rollback before the tail fault')
    row_digest = old_host.get('tail_sha256')
    if type(row_digest) is not str or re.fullmatch(r'[0-9a-f]{64}', row_digest) is None:
        raise ValueError('missing authenticated held row digest')
    first = original.get('tail_gap')
    require(first, {'end_frame': END_FRAME, 'missing_frame': HELD_ROW, 'input_closed': False}, 'authenticated END and gap')
    last = first.get('liveness_time_us')
    expiry = original.get('deadline_us')
    if type(last) is not int or last < 0 or type(expiry) is not int or expiry != last + HOST_TIMEOUT_US:
        raise ValueError('expiry timestamp is not the original host deadline')
    require(original.get('foreign'), {
        'sender': old_remote['player_uuid'], 'sha256': row_digest, 'receive_code': WRONG_SOURCE, 'queued': 0, 'liveness_us': last,
    }, 'foreign bytes and unchanged liveness')
    require(original.get('late'), {
        'sender': control.admission['host'], 'sha256': row_digest, 'receive_code': 0, 'queued': 1, 'liveness_us': last,
    }, 'authenticated row queued at expiry')
    stale = fresh.get('stale_wire')
    require(stale, {
        'sender': fresh_control.admission['host'], 'sha256': row_digest, 'receive_code': INVALID_ENVELOPE,
        'queued': 0, 'frame': 0, 'state': canonical(0), 'before_playback': True,
    }, 'retired bytes rejected by the new lifetime')
    before = stale.get('liveness_before_us')
    if type(before) is not int or before < 0 or type(stale.get('liveness_us')) is not int or stale['liveness_us'] != before:
        raise ValueError('retired row refreshed the fresh lifetime')
