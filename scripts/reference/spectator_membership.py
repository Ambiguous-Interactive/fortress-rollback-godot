"""Verify the server and browser membership observations in one healthy spectator cell."""
import argparse
from datetime import datetime, timedelta
import json
from pathlib import Path

MEMBERSHIP_LOG = 'browser-membership.jsonl'
JOIN_MESSAGE = 'Player joined room with process-local coordination'
MAX_BROWSER_INTEGER = (1 << 53) - 1


def read_rows(path, *, limit):
    with path.open('rb') as stream:
        data = stream.read(limit + 1)
    if not data or len(data) > limit:
        raise ValueError(f'empty or oversized spectator membership log: {path.name}')
    rows = [json.loads(line) for line in data.splitlines()]
    if any(type(row) is not dict for row in rows):
        raise ValueError(f'malformed spectator membership log: {path.name}')
    return rows


def require_event(rows, role, event, **fields):
    row = next((row for row in rows if row.get('role') == role and row.get('event') == event
                and all(row.get(key) == value for key, value in fields.items())), None)
    if row is None:
        raise ValueError(f'missing spectator membership event: {role} {event}')
    return row


def identity(row):
    return row.get('room_id'), row.get('room_code')


def poll_window(row):
    keys = ('elapsed_us', 'poll_window_start_us', 'last_poll_start_us', 'poll_starts', 'max_poll_gap_us')
    values = [row.get(key) for key in keys]
    if any(type(value) is not int or not 0 <= value <= MAX_BROWSER_INTEGER for value in values):
        raise ValueError('invalid spectator poll counter')
    elapsed, beginning, last, count, gap = values
    if (not 0 <= beginning <= last <= elapsed or gap > last - beginning or count > last - beginning + 1
            or (count == 0 and last != beginning)):
        raise ValueError('invalid spectator poll window')
    return elapsed, last, gap


def utc_us(timestamp):
    if type(timestamp) is str:
        observed = datetime.fromisoformat(timestamp)
        if observed.utcoffset() == timedelta(0):
            return round(observed.timestamp() * 1_000_000)
    raise ValueError('spectator server join timestamp must be UTC')


def verify(output):
    trace = read_rows(output / MEMBERSHIP_LOG, limit=128 * 1048)
    server = read_rows(output / 'server.log', limit=256 * 1024)
    if len(trace) > 128 or any(row.get('role') not in ('host', 'remote') for row in trace):
        raise ValueError('unexpected spectator membership observations')
    host = require_event(trace, 'host', 'room_joined')
    remote = require_event(trace, 'remote', 'room_joined')
    host_id, remote_id = host.get('seat_id'), remote.get('seat_id')
    room_id, room_code = identity(host)
    if any(not isinstance(value, str) or not value for value in (host_id, remote_id, room_id, room_code)) or host_id == remote_id:
        raise ValueError('missing spectator room or seat identity')
    expected_roster = sorted([host_id, remote_id])
    observations = [host, remote, require_event(trace, 'host', 'player_joined', detail=remote_id),
                    require_event(trace, 'host', 'roster_complete'), require_event(trace, 'remote', 'roster_complete')]
    for row, expected in zip(observations, ([host_id], expected_roster, expected_roster, expected_roster, expected_roster), strict=True):
        actual = row.get('roster')
        expected_id = host_id if row['role'] == 'host' else remote_id
        if (identity(row) != (room_id, room_code) or row.get('seat_id') != expected_id or not isinstance(actual, list)
                or len(actual) != len(expected) or any(seat not in actual for seat in expected)
                or type(row.get('roster_count')) is not int or row['roster_count'] != len(expected)):
            raise ValueError('spectator membership roster differs from its room and seats')
    joins = {}
    for row in server:
        fields = row.get('fields')
        if (isinstance(fields, dict) and fields.get('message') == JOIN_MESSAGE and fields.get('game_name') == 'fortress-spectator-browser'
                and fields.get('room_id') == room_id):
            seat = fields.get('player_id')
            if not isinstance(seat, str) or fields.get('room_code') != room_code or seat in joins:
                raise ValueError('invalid or duplicate server admission in the spectator room')
            joins[seat] = utc_us(row.get('timestamp'))
    if sorted(joins) != expected_roster:
        raise ValueError('server accepted seats differ from the browser membership roster')
    observed, completed = observations[2:4]
    host_windows = [poll_window(row) for row in trace if row['role'] == 'host']
    joined_us, joined_poll_us, _ = poll_window(host)
    updated_us, updated_poll_us, _ = poll_window(observed)
    completed_us, completed_poll_us, _ = poll_window(completed)
    if not joined_poll_us <= joined_us <= updated_poll_us <= updated_us <= completed_us or updated_poll_us > completed_poll_us:
        raise ValueError('host membership events are outside their poll intervals')
    for row in trace:
        if row['role'] == 'remote':
            poll_window(row)
    browser_wall_us = observed.get('unix_us')
    if type(browser_wall_us) is not int or not 0 < browser_wall_us <= MAX_BROWSER_INTEGER:
        raise ValueError('invalid browser membership timestamp')
    return {'room_id': room_id, 'room_code': room_code, 'host_seat': host_id, 'remote_seat': remote_id, 'trace_rows': len(trace),
            'host_room_to_roster_us': completed_us - joined_us, 'host_update_to_roster_us': completed_us - updated_us,
            'server_remote_join_to_host_update_us': browser_wall_us - joins[remote_id],
            'max_host_poll_gap_us': max(window[2] for window in host_windows)}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    print(json.dumps(verify(args.output), indent=2))
