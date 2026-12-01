"""Verify the server and browser membership observations in one healthy spectator cell."""
import argparse
from datetime import datetime
import json
from pathlib import Path

MEMBERSHIP_LOG = 'browser-membership.jsonl'
JOIN_MESSAGE = 'Player joined room with process-local coordination'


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
                or len(actual) != len(expected) or any(seat not in actual for seat in expected) or row.get('roster_count') != len(expected)):
            raise ValueError('spectator membership roster differs from its room and seats')
    joins = {}
    for row in server:
        fields = row.get('fields')
        if (isinstance(fields, dict) and fields.get('message') == JOIN_MESSAGE and fields.get('game_name') == 'fortress-spectator-browser'
                and identity(fields) == (room_id, room_code) and isinstance(fields.get('player_id'), str)):
            joins[fields['player_id']] = row.get('timestamp')
    if sorted(joins) != expected_roster:
        raise ValueError('server accepted seats differ from the browser membership roster')
    observed, completed = observations[2:4]
    host_times = [row.get('elapsed_us') for row in (host, observed, completed)]
    gaps = [row.get('max_poll_gap_us') for row in trace if row['role'] == 'host']
    if (any(type(value) is not int or value < 0 for value in [*host_times, *gaps])
            or host_times != sorted(host_times) or not any(row.get('poll_starts') for row in (host, observed, completed))):
        raise ValueError('invalid host membership poll evidence')
    server_timestamp = joins[remote_id]
    if type(server_timestamp) is not str or type(observed.get('unix_us')) is not int:
        raise ValueError('missing server or browser membership timestamp')
    server_join_us = round(datetime.fromisoformat(server_timestamp).timestamp() * 1_000_000)
    return {'room_id': room_id, 'room_code': room_code, 'host_seat': host_id, 'remote_seat': remote_id, 'trace_rows': len(trace),
            'host_room_to_roster_us': host_times[2] - host_times[0], 'host_update_to_roster_us': host_times[2] - host_times[1],
            'server_remote_join_to_host_update_us': observed['unix_us'] - server_join_us, 'max_host_poll_gap_us': max(gaps)}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    print(json.dumps(verify(args.output), indent=2))
