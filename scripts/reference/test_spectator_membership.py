import json
from pathlib import Path
import tempfile
import unittest

from spectator_membership import JOIN_MESSAGE, MEMBERSHIP_LOG, verify


class SpectatorMembershipTests(unittest.TestCase):
    # Value: protects=healthy cross-layer identity evidence; fails_when=wrong or missing events pass; why_new=observer verdict does not join server records; seam=artifact files.
    def test_verify_requires_matching_server_and_browser_events(self):
        room = {'room_id': 'room', 'room_code': 'ABCDEF'}
        host = {**room, 'role': 'host', 'seat_id': 'seat-a', 'roster': ['seat-a'], 'roster_count': 1,
                'poll_starts': 3, 'max_poll_gap_us': 40, 'unix_us': 1_000_155, 'elapsed_us': 100, 'event': 'room_joined'}
        full_roster = {'roster': ['seat-a', 'seat-b'], 'roster_count': 2}
        remote = {**host, **full_roster, 'role': 'remote', 'seat_id': 'seat-b'}
        update = {**host, **full_roster, 'event': 'player_joined', 'detail': 'seat-b', 'elapsed_us': 120}
        completion = {**update, 'event': 'roster_complete', 'elapsed_us': 130}
        trace = [host, remote, update, completion, {**remote, 'event': 'roster_complete'}]
        server_fields = {**room, 'message': JOIN_MESSAGE, 'game_name': 'fortress-spectator-browser'}
        joins = [{'timestamp': '1970-01-01T00:00:01.000150Z', 'fields': {**server_fields, 'player_id': seat}}
                 for seat in ('seat-a', 'seat-b')]
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory)

            def write(name, rows):
                (output / name).write_text(''.join(json.dumps(row) + '\n' for row in rows))

            write(MEMBERSHIP_LOG, trace)
            write('server.log', joins)
            evidence = verify(output)
            self.assertEqual(evidence['host_room_to_roster_us'], 30)
            self.assertEqual(evidence['host_update_to_roster_us'], 10)
            self.assertEqual(evidence['server_remote_join_to_host_update_us'], 5)
            self.assertEqual(evidence['max_host_poll_gap_us'], 40)
            write('server.log', [joins[0], {**joins[1], 'fields': {**joins[1]['fields'], 'room_id': 'different'}}])
            with self.assertRaisesRegex(ValueError, 'server accepted seats differ'):
                verify(output)
            write('server.log', joins)
            write(MEMBERSHIP_LOG, [row for row in trace if row['event'] != 'player_joined'])
            with self.assertRaisesRegex(ValueError, 'host player_joined'):
                verify(output)
            (output / MEMBERSHIP_LOG).unlink()
            with self.assertRaises(FileNotFoundError):
                verify(output)


if __name__ == '__main__':
    unittest.main()
