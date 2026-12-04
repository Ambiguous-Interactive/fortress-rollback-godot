"""Reconcile the shipped Finish replay control with original inputs and downloaded bytes."""
from copy import deepcopy
import json
import re
import struct

from browser.webrtc_runner import run_browser
from online_diagnostics import game_checksum
from online_example_probe import validate_held_input, validate_online_replay_metadata, validate_online_replay_rows


def validate_rounds(result, expected_engine, output, stem):
    rounds = result['rounds']
    if (result.get('passed') is not True or result.get('errors') != [] or [round_['mode'] for round_ in rounds] != ['delivery', 'interruption']
            or rounds[0]['pending']['session_id'] == rounds[1]['pending']['session_id']):
        raise ValueError('online replay requires independent delivery and interruption rooms')
    frames = {}
    for round_ in rounds:
        mode = round_['mode']
        pending, settled = round_['pending'], round_['settled']
        held, after = round_['held'], round_['after']
        originals = round_['originals']
        cutoff = pending['frame']
        prefix = pending['recording']['frames']
        if (pending['state'] != 'playing' or pending['code'] not in (3, 22) or pending['finishing'] is not True
                or pending['captured'] is not False or pending['finish_enabled'] is not False or pending['resume_enabled'] is not True
                or pending['download_enabled'] is not True
                or 'Finishing replay: waiting for confirmed inputs and correction.' not in pending['status_text']
                or not 100 <= prefix == pending['confirmed'] + 1 < cutoff <= 256 or cutoff - pending['confirmed'] != 8
                or pending['recording']['terminal_checksum'] != ''):
            raise ValueError('Finish replay did not wait for a confirmed tail after a nonempty prefix')
        if (len(originals) != 2 or sorted(peer['slot'] for peer in originals) != [0, 1]
                or any(peer['session_id'] != pending['session_id'] or peer['room_id'] != pending['room_id'] for peer in originals)
                or not re.fullmatch('[a-f0-9]{32}', pending['session_id'])
                or not pending['room_id'] or held['session'] != after['session'] or held['session'] != pending['session_id']):
            raise ValueError('held replay packets did not belong to the original room and seats')
        histories = [peer['inputs'] for peer in sorted(originals, key=lambda peer: peer['slot'])]
        if (any(not cutoff <= len(history) <= 256 or any(type(button) is not int or not 0 <= button <= 15 for button in history) for history in histories)
                or not 1 <= len(held['packets']) <= len(after['packets']) <= 256 or held['released'] != 0
                or after['packets'][:len(held['packets'])] != held['packets']):
            raise ValueError('original held input inventory is incomplete')
        covered = set()
        for packet in held['packets']:
            start, count = validate_held_input(packet, originals[0], originals[0])
            covered.update(range(start, start + count))
        if not covered.issuperset(range(prefix, cutoff)) or not any(originals[0]['inputs'][prefix:cutoff]):
            raise ValueError('gate did not hold the original moving input through the requested final frame')
        final_sender = round_['final_sender']
        if (any(final_sender[key] != originals[0][key] for key in ('slot', 'uuid', 'session_id'))
                or final_sender['inputs'][:len(originals[0]['inputs'])] != originals[0]['inputs']):
            raise ValueError('the held input sender changed identity or submitted history')
        for packet in after['packets'][len(held['packets']):]:
            validate_held_input(packet, final_sender, originals[0])

        resources = [round_[phase] for phase in ('live', 'before_leave', 'teardown')]
        if any(len(phase) != 2 for phase in resources):
            raise ValueError('replay room resource evidence must cover both seats')
        for live, stopped, closed in zip(*resources, strict=True):
            if (live['channels'] - live['channels_closed'] != 3 or live['connections'] - live['connections_closed'] != 1
                    or live['connections'] - live['ice_closed'] != 1 or live['websockets'] - live['websockets_closed'] != 1):
                raise ValueError('replay room had no live RTC and signaling resources')
            for total, done in (('channels', 'channels_closed'), ('connections', 'connections_closed'), ('connections', 'ice_closed'),
                                ('websockets', 'websockets_closed')):
                if live[total] != stopped[total] or stopped[total] != closed[total] or closed[total] != closed[done]:
                    raise ValueError('replay room replaced or leaked a signaling or RTC resource')
        if (settled['frame'] != cutoff or settled['session_id'] != pending['session_id']
                or settled['finishing'] is not True or settled['resume_enabled'] is not False or settled['download_enabled'] is not True
                or settled['command_id'] != pending['command_id'] + (2 if mode == 'delivery' else 1)):
            raise ValueError('Finish replay did not settle at its requested boundary before Leave')
        download = round_['download']
        if (download['filename'] != 'fortress-online.frrp' or download['hex'] != settled['recording']['bytes']
                or (output / f'{stem}-{mode}.frrp').read_bytes().hex() != download['hex']):
            raise ValueError('downloaded replay differs from the settled recording or saved artifact')
        raw = bytes.fromhex(download['hex'])
        if not 24 <= len(raw) <= 16384 or raw[:4] != b'FRRP' or raw[23] != 0:
            raise ValueError('downloaded replay header is invalid')
        version, players, width, count, skipped, delay, prediction, sync = struct.unpack_from('<HBIIIHBB', raw, 4)
        if (players, width, skipped, delay, prediction, sync) != (2, 1, 0, 2, 8, 0) or count != settled['recording']['frames']:
            raise ValueError('downloaded replay configuration differs from the played match')
        if mode == 'interruption':
            if (round_['resumed'] is not None
                    or round_['cut'] != {'path': '/v3/ws?replay=interruption-1', 'downstream_destroyed': True, 'upstream_destroyed': True}
                    or round_['before_leave'][1]['websockets'] != round_['before_leave'][1]['websockets_closed']
                    or after['released'] != 0 or settled['state'] != 'failed' or settled['code'] != 23 or settled['captured'] is not False
                    or settled['room_id'] != '' or settled['confirmed'] != pending['confirmed']
                    or 'Final-state evidence unavailable:' not in settled['status_text']):
                raise ValueError('socket interruption did not settle the pending capture before Leave with inputs withheld')
            if version != 5 or count != prefix or settled['recording'] != pending['recording']:
                raise ValueError('socket interruption changed the confirmed bytes or added terminal evidence')
        elif (round_['cut'] is not None or after['released'] != len(after['packets'])
              or settled['state'] != 'playing' or settled['code'] != 0 or settled['captured'] is not True
              or settled['room_id'] != pending['room_id'] or settled['confirmed'] < cutoff - 1
              or 'Replay final state captured.' not in settled['status_text'] or version != 6 or count != cutoff):
            raise ValueError('original input delivery did not finalize the requested replay boundary')
        if mode == 'delivery':
            resumed = round_['resumed']
            retained = ('state', 'frame', 'confirmed', 'session_id', 'room_id', 'recording')
            if (not isinstance(resumed, dict) or any(resumed[key] != pending[key] for key in retained)
                    or resumed['command_id'] != pending['command_id'] + 1
                    or resumed['finishing'] is not False or resumed['captured'] is not False or resumed['finish_enabled'] is not True
                    or resumed['resume_enabled'] is not False or resumed['download_enabled'] is not True):
                raise ValueError('Resume match did not release the held boundary without changing its confirmed recording')

        states = validate_online_replay_rows(raw, validate_online_replay_metadata(raw, expected_engine), version, histories, count)
        if mode == 'delivery' and settled['recording']['terminal_checksum'] != game_checksum(states[count]):
            raise ValueError('successful capture checksum differs from the independent canonical final state')
        if download['playback'] != {'decode_code': 0, 'code': 16, 'frames': count, 'failure_frame': -1, 'canonical': states[count]}:
            raise ValueError('downloaded replay did not play back to its independent canonical state')
        frames[mode] = count
    return frames


def run_replay_interruption(browser, environment, output, version, timings, expected_engine):
    stem = f'{version}-online-replay-interruption'
    launch = browser + ['replay-interruption', str(output / f'{stem}-events.log')]
    with timings.measure('replay_interruption'):
        result = json.loads(run_browser(launch, environment, output / f'{stem}.log', rooms=2))
        frames = validate_rounds(result, expected_engine, output, stem)
        def change_prefix(round_):
            original = round_['pending']['recording']['bytes']
            round_['pending']['recording']['bytes'] = original[:-1] + ('0' if original[-1] != '0' else '1')

        def remove_resources(round_):
            for phase in ('live', 'before_leave', 'teardown'):
                round_[phase].clear()

        def close_live_resources(round_):
            for live in round_['live']:
                live['channels_closed'] = live['channels']
                live['connections_closed'] = live['connections']
                live['ice_closed'] = live['connections']

        def remove_resume(round_):
            round_['resumed'] = None

        def append_changed_packet(round_):
            after = round_['after']
            packet = after['packets'][-1]
            after['packets'].append(packet[:-1] + ('0' if packet[-1] != '0' else '1'))
            after['released'] += 1

        controls = (
            ('changed_confirmed_bytes', 1, change_prefix, 'socket interruption changed the confirmed bytes or added terminal evidence'),
            ('missing_resource_evidence', 0, remove_resources, 'replay room resource evidence must cover both seats'),
            ('historical_rtc_only', 1, close_live_resources, 'replay room had no live RTC and signaling resources'),
            ('missing_resume', 0, remove_resume, 'Resume match did not release the held boundary without changing its confirmed recording'),
            ('changed_last_packet', 0, append_changed_packet, 'online example delayed packet differs from original submitted inputs'),
        )
        rejected = {}
        for name, room, mutate, expected in controls:
            control = deepcopy(result)
            mutate(control['rounds'][room])
            try:
                validate_rounds(control, expected_engine, output, stem)
            except ValueError as error:
                if str(error) != expected:
                    raise
                rejected[name] = str(error)
            else:
                raise ValueError('replay interruption validator accepted mutation: ' + name)
    return {'command': launch, 'frames': frames, 'rejected_controls': rejected, 'result': result}
