"""Value: physical channel closure must prove relay continuation, healthy links and exact ownership."""
import copy
import hashlib
import struct
import unittest

import signalfish_webrtc_probe as probe
from test_signalfish_webrtc_probe import mixed_evidence
from wire import INPUT_HEADER, original_sample


def close_evidence():
    result = mixed_evidence()
    result['physicalClose'] = True
    for record in result['records']:
        for index, peer in enumerate(record['peers']):
            affected = index in (0, 1)
            state = peer['result']['records'][0]['mixed']
            state.update(switched=affected, restored=False, relay_peers=int(affected))
            peer['rtc']['binarySent'] = 5 if affected else 0
            peer['result']['binary_receives'] = 5 if affected else 0
            state['accepted_binary'] = 5 if affected else 0
            for slot, channel in enumerate(channel for channel in peer['rtc']['channels'] if channel['id'] == 3):
                closed = affected and slot == 0
                channel.update(blockedReads=0, closeInitiatedFrame=4 if index == 0 and closed else None,
                               physicalCloseFrame=4 if closed else None, restoredSent=0 if closed else 5)
    return result


def restoration_input(count, sender, index, frame):
    body = struct.pack('<iiHBBB', frame, frame - 1, 1, 1, index, count) + struct.pack('<BiH', 0, frame - 1, 0) * count
    body += struct.pack('<IB', 1, original_sample(frame, index))
    return (INPUT_HEADER + bytes([count]) * 16 + hashlib.sha256(sender.encode()).digest()[:8]
            + bytes([index + 1]) + bytes(7) + struct.pack('<I', len(body)) + body)


def restored_evidence(relay_frame=16):
    result = close_evidence()
    result['restorePair'] = True
    for record in result['records']:
        count = record['players']
        states = [peer['result']['records'][0]['mixed'] for peer in record['peers']]
        identities = [state['uuid'] for state in states]
        room = {'generation': 'generation', 'room_id': 'room', 'session': bytes([count] * 16).hex(), 'roster': identities, 'revision': 2}
        packets = [restoration_input(count, sender, index, 16).hex() for index, sender in enumerate(identities)]
        for index, (peer, state) in enumerate(zip(record['peers'], states)):
            state.update(restoration_room=room, restored_room=room.copy())
            rtc = peer['rtc']
            rtc['restorationRelay'] = []
            channels = rtc['channels']
            healthy_links = [channel for channel in channels if channel['id'] == 3][int(index < 2):]
            healthy_peers = [remote for remote in range(count) if remote != index and (index >= 2 or remote != 1 - index)]
            for channel, remote in zip(healthy_links, healthy_peers):
                channel['input'] = dict(local=f'healthy-{index}-{remote}', remote=f'healthy-{remote}-{index}',
                                        sent=[[20, packets[index]]], received=[[21, packets[remote]]])
            if index >= 2:
                continue
            rtc['teardown'].update(channels=count * 3, connections=count, connections_created=count)
            remote = 1 - index
            raw_sender = bytes.fromhex(identities[remote].replace('-', ''))
            raw_recipient = bytes.fromhex(identities[index].replace('-', ''))
            payload = restoration_input(count, identities[remote], remote, relay_frame)
            envelope = b'FSR1\x01' + bytes([count] * 16) + raw_sender + raw_recipient + struct.pack('<I', len(payload)) + payload
            carrier = (b'\x85\xabfrom_player\xc4\x10' + raw_sender + b'\xa8encoding\xacmessage_pack\xa7payload\xc5'
                       + len(envelope).to_bytes(2, 'big') + envelope + b'\xa5epoch\x01\xa3seq\x01')
            rtc['restorationRelay'] = [[25, carrier.hex()]]
            state.update(restored=True, relay_peers=0)
            replacement = copy.deepcopy(channels[:3])
            replacement[-1].update(blockedLink=False, closeInitiatedFrame=None, physicalCloseFrame=None, restoredSent=5,
                                   input=dict(local=f'new{index}', remote=f'new{remote}', open=40,
                                              sent=[[50, packets[index]]], received=[[51, packets[remote]]]))
            channels[2]['input'] = dict(local=f'old{index}', remote=f'old{remote}', close=10)
            channels.extend(replacement)
    return result


class PhysicalCloseEvidenceControls(unittest.TestCase):
    def test_restoration_requires_fresh_reciprocal_gameplay_and_addressed_relay(self):
        original = restored_evidence()

        def validate(value):
            return probe.validate_browser(value, False, mixed=True, physical_close=True, restore_pair=True)

        self.assertEqual(validate(original), original)
        mutations = (
            lambda peer: peer['rtc']['channels'][-1]['input'].update(local='old0'),
            lambda peer: peer['rtc']['channels'][-1]['input'].update(remote='not-remote'),
            lambda peer: peer['rtc']['channels'][-1]['input'].update(received=[]),
            lambda peer: peer['rtc']['channels'][-1]['input'].update(received=[[51, '00']]),
            lambda peer: peer['rtc']['channels'][5]['input'].update(sent=[[7, '00']]),
            lambda peer: peer['rtc']['channels'][5]['input'].update(received=[[21, '00']]),
            lambda peer: peer['rtc']['channels'][5]['input'].update(received=[[21, peer['rtc']['channels'][-1]['input']['received'][0][1]]]),
            lambda peer: peer['rtc'].update(restorationRelay=[]),
            lambda peer: peer['rtc']['restorationRelay'][0].__setitem__(0, 45),
            lambda peer: peer['result']['records'][0]['mixed'].update(restoration_room={}),
            lambda peer: peer['result']['records'][0]['mixed']['restored_room'].update(revision=3),
        )
        for index, change in enumerate(mutations):
            changed = copy.deepcopy(original)
            change(changed['records'][1]['peers'][0])
            with self.subTest(control=index), self.assertRaises(ValueError):
                validate(changed)

    def test_restoration_requires_new_relay_input_during_the_physical_outage(self):
        before_close_only = restored_evidence(relay_frame=3)
        with self.assertRaisesRegex(ValueError, 'new addressed relay gameplay'):
            probe.validate_browser(before_close_only, False, mixed=True, physical_close=True, restore_pair=True)

    def test_restoration_accepts_a_matching_direct_send_after_earlier_losses(self):
        original = restored_evidence()
        channel = original['records'][0]['peers'][0]['rtc']['channels'][-1]
        channel['input']['sent'] = [[41 + order, f'{order:02x}'] for order in range(9)] + channel['input']['sent']
        self.assertEqual(probe.validate_browser(original, False, mixed=True, physical_close=True, restore_pair=True), original)

    def test_physical_close_requires_exact_link_and_continued_gameplay(self):
        original = close_evidence()
        self.assertEqual(probe.validate_browser(original, False, mixed=True, physical_close=True), original)
        changes = [
            (0, ('rtc', 'channels', 2, 'closeInitiatedFrame'), None),
            (0, ('rtc', 'channels', 2, 'closeInitiatedFrame'), True),
            (0, ('rtc', 'channels', 2, 'physicalCloseFrame'), 39),
            (0, ('rtc', 'channels', 2, 'physicalCloseFrame'), 3),
            (0, ('rtc', 'channels', 2, 'physicalCloseFrame'), None),
            (1, ('rtc', 'channels', 2, 'physicalCloseFrame'), None),
            (1, ('rtc', 'channels', 2, 'closeInitiatedFrame'), 4),
            (2, ('rtc', 'channels', 2, 'physicalCloseFrame'), 4),
            (0, ('rtc', 'channels', 2, 'restoredSent'), 1),
            (0, ('rtc', 'channels', 5, 'restoredSent'), 0),
            (0, ('rtc', 'channels', 2, 'earlySent'), []),
            (1, ('rtc', 'channels', 2, 'earlyReceived'), []),
            (0, ('rtc', 'binarySent'), 0),
            (1, ('rtc', 'binarySent'), 0),
            (0, ('result', 'records', 0, 'mixed', 'relay_peers'), 0),
            (1, ('result', 'records', 0, 'mixed', 'switched'), False),
            (0, ('result', 'records', 0, 'mixed', 'restored'), True),
            (1, ('result', 'records', 0, 'mixed', 'accepted_binary'), 0),
            (0, ('result', 'records', 0, 'minimum_confirmed'), 37),
        ]
        for index, fields, value in changes:
            changed = copy.deepcopy(original)
            target = changed['records'][1]['peers'][index]
            for field in fields[:-1]: target = target[field]
            target[fields[-1]] = value
            with self.subTest(index=index, fields=fields), self.assertRaises(ValueError):
                probe.validate_browser(changed, False, mixed=True, physical_close=True)

    def test_pressure_and_close_cannot_substitute_for_each_other(self):
        for result, close in [(mixed_evidence(), True), (close_evidence(), False)]:
            with self.subTest(close=close), self.assertRaises(ValueError):
                probe.validate_browser(result, False, mixed=True, physical_close=close)


if __name__ == '__main__':
    unittest.main()
