"""Verify the exported spectator gap, strict expiry and explicit fresh room."""
import hashlib
import hmac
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


def original_inputs(frame):
    return bytes(frame * stride % 8 + 1 for stride in (3, 7))


def signed_packet(admission, kind, frame, body=b''):
    header = (b'FRGS' + pack('<BBBBI', 3, kind, 2, 0, 1) + bytes.fromhex(admission['identity'])
              + bytes.fromhex(admission['digest']) + pack('<I', frame))
    tag = hmac.digest(bytes.fromhex(admission['key']), header + body, 'sha256')[:16]
    return (header + tag + body).hex()


def validate_keepalives(original, host, admission, tail_digest, last):
    if type(admission.get('digest')) is not str or re.fullmatch(r'[0-9a-f]{32}', admission['digest']) is None:
        raise ValueError('missing keepalive configuration digest')
    sent, played = host.get('keepalive_sends'), original.get('keepalive_probes')
    if type(sent) is not list or len(sent) != 3 or type(played) is not list or len(played) != 2:
        raise ValueError('missing keepalive send or playback probes')
    keepalive = signed_packet(admission, 3, 0)
    prior_release = None
    for index, (frame, repeats) in enumerate(((0, 1), (1, 4), (HELD_ROW, 4))):
        expiry = frame == HELD_ROW
        phase = ('single keepalive', 'keepalive burst', 'keepalive burst at expiry')[index]
        inputs = original_inputs(frame)
        row = signed_packet(admission, 1, frame, inputs + b'\x01\x01')
        carriers = [row, *([keepalive] * repeats)]
        fence = f'spectator keepalive batch end {frame}'.encode('ascii').hex()
        require(sent[index], {'carriers': carriers, 'fence': fence}, phase + ' host carriers')
        confirmed = sent[index].get('confirmed_frame')
        if type(confirmed) is not int or not frame <= confirmed < END_FRAME or (expiry and confirmed != END_FRAME - 1):
            raise ValueError(phase + ' lacks hosted confirmation')
        held = original.get('expiry_queue') if expiry else played[index]
        require(held, {
            'sender': admission['host'], 'carriers': carriers, 'frame': PAUSED_FRAME if expiry else 0,
            'state': canonical(PAUSED_FRAME if expiry else 0), 'frontier': HELD_ROW - 1 if expiry else frame - 1,
        }, phase + ' received carriers')
        require(held, {'retained': [keepalive, row], 'queued': 2, 'queued_bytes': 164}, phase + ' retained FIFO')
        require(held.get('fence'), {
            'sender': admission['host'], 'wire': fence, 'receive_code': INVALID_ENVELOPE, 'carriers_before_fence': len(carriers),
        }, phase + ' ingress fence')
        if expiry:
            require(held, {'liveness_us': last}, phase + ' original liveness')
            require(original, {'queued_after_expiry': 0, 'bytes_after_expiry': 0}, phase + ' discarded ingress')
            if hashlib.sha256(bytes.fromhex(row)).hexdigest() != tail_digest:
                raise ValueError(phase + ' does not carry the original late row')
            continue
        before, release = held.get('liveness_before_us'), held.get('release_us')
        if (type(before) is not int or type(release) is not int or not 0 <= before <= release < before + HOST_TIMEOUT_US
                or (prior_release is not None and before != prior_release)):
            raise ValueError(phase + ' release was outside the original deadline')
        prior_release = release
        require(held, {'liveness_us': before, 'released': 2, 'release_code': 0, 'release_peer_code': 0}, phase + ' bounded service')
        require(held.get('after'), {
            'retained': [], 'queued': 0, 'queued_bytes': 0, 'frontier': frame, 'frame': 0,
            'liveness_us': release, 'state': canonical(0),
        }, phase + ' confirmed frontier')
        require(held.get('playback'), {'frame': frame + 1, 'state': canonical(frame + 1)}, phase + ' canonical playback')
        samples = held['playback'].get('samples')
        if type(samples) is not list or len(samples) != len(inputs):
            raise ValueError(phase + ' missing original confirmed inputs')
        for observed, value in zip(samples, inputs):
            require(observed, {'code': 0, 'bytes': f'{value:02x}', 'status': 1}, phase + ' original confirmed inputs')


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
    validate_keepalives(original, old_host, control.admission, row_digest, last)
