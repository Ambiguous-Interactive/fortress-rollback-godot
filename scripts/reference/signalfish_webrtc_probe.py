#!/usr/bin/env python3
"""Verify exported Godot rollback gameplay through real browser WebRTC and SignalFish relay."""
from contextlib import ExitStack
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import zipfile

from browser.local_stun import local_port, local_stun, stun_address
from browser.phase_timings import browser_walls, elapsed_us, summarize
from browser.webrtc_import import freeze_after_import
from browser.webrtc_ice import canonical_history, qualification as ice_qualification, validate_ice_witness
from browser.webrtc_performance import summarize as summarize_performance
from browser.webrtc_drop import check_serial_controls, validate_drop_browser
from browser.webrtc_drop_donor import check_donor_history_controls, validate_donor_history
from browser.webrtc_drop_overlap import check_overlap_order_controls, validate_drop_overlap
from browser.webrtc_recording import engine_identity, validate_recording, validate_pressure
from browser.webrtc_runner import PHYSICAL_LABELS, room_count, run_browser, run_wave
from browser.webrtc_physical import validate_physical
from browser.webrtc_asymmetric import check_asymmetric_controls, validate_asymmetric
from browser.webrtc_rendered import validate_rendering, validate_stock_template
from browser.webrtc_matrix import (PAIRS, prepare_firefox, prepare_webkit, validate_identity, validate_webkit_gtk_inputs,
                                  validate_webkit_gtk_pin, webkit_gtk_inputs, webkit_runtime_version)
from browser.owned_server import OwnedServer
from devcontainer_browsers import PACKAGE_RELATIVES
from fetch import CACHE, ROOT, digest, fetch, load_manifest, prepare_zip
from godot_smoke import run
from engine_path import resolve_engine
from receipt_arguments import ReceiptParser
from signalfish_live_probe import (build_cargo, extract, native_inventory, source_inventory, validate_build_receipt, wait_ready)
from signalfish_probe import inventory
from run import capture
from web_templates import web_template_archive
from wire import decode_relay_carrier, validate_original_input

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import host_capacity  # noqa: E402

HOST_LEASE_NAME = 'webrtc-witness'
HOST_WAIT_SECONDS = 900.0
# Overlapped labels print completion lines from wave threads; one lock keeps
# each line whole on the shared stderr stream.
PRINT_LOCK = threading.Lock()
LABELS = ('clean', 'faults', 'corrupt', 'default', 'mixed', 'mixed-default', 'mixed-disabled', 'mixed-close', 'mixed-restore', 'peer-drop', 'peer-drop-corrupt', 'peer-drop-close',
          'peer-drop-answer', 'peer-drop-relay', 'peer-drop-missing', 'peer-drop-missing-lost', 'peer-drop-donor-process', 'peer-drop-commit',
          'peer-drop-second', 'peer-drop-overlap', 'peer-drop-second-after-ack', 'peer-drop-second-last-turn',
          'peer-drop-rollback', 'peer-drop-foreign',
          'peer-drop-room', 'peer-drop-room-continue', 'peer-drop-process', 'peer-drop-process-missing',
          'peer-drop-room-after-drop', 'peer-drop-room-before-drop', 'recording-pressure', 'recording-asymmetric')


def validate_engine(engine, expected):
    if digest(engine) != expected:
        raise ValueError("supplied engine differs from pinned editor archive")
def validate_browser(result, faults, mixed=False, default_budgets=False, physical_close=False, expected_engine=None, restore_pair=False, plan_replacement=''):
    if (not isinstance(result, dict) or result.get('passed') is not True or result.get('browser') not in ('chromium/chromium', 'firefox/firefox', 'chromium/firefox')
            or type(result.get('browser_instances')) is not int or result['browser_instances'] != 2
            or result.get('faults') is not faults or result.get('corrupt') is not False or result.get('errors') != []
            or result.get('physicalClose', False) is not physical_close or result.get('mixed', False) is not mixed or result.get('mixedDefault', False) is not default_budgets):
        raise ValueError('browser WebRTC witness failed or incomplete')
    if result.get('restorePair', False) is not restore_pair:
        raise ValueError('physical restoration witness label differs')
    records = result.get('records')
    if not isinstance(records, list) or len(records) != 3:
        raise ValueError('WebRTC player-count inventory incomplete')
    for record, count in zip(records, (2, 4, 8)):
        if type(record.get('players')) is not int or record['players'] != count or len(record.get('peers', [])) != count:
            raise ValueError('WebRTC peer inventory incomplete')
        for index, peer in enumerate(record['peers']):
            affected = restore_pair and any(channel.get('physicalCloseFrame') is not None for channel in peer.get('rtc', {}).get('channels', []))
            link_count = count - 1 + int(affected)
            replaced = (2 if plan_replacement == 'roundtrip' else 1) if plan_replacement and count == 2 else 0
            witness = peer.get('result', {})
            rows = witness.get('records')
            if (witness.get('passed') is not True or type(witness.get('binary_receives')) is not int
                    or witness['binary_receives'] < 0 or (not mixed and witness['binary_receives'] != 0)):
                raise ValueError('gameplay used relay or failed')
            if not isinstance(rows, list) or len(rows) != 1:
                raise ValueError('peer gameplay result missing')
            row = rows[0]
            for key, expected in [('players', count), ('frames_submitted', 40), ('canonical_comparisons', 38)]:
                if type(row.get(key)) is not int or row[key] != expected:
                    raise ValueError('original-input canonical prefixes were not compared')
            if type(row.get('minimum_confirmed')) is not int or row['minimum_confirmed'] < 38:
                raise ValueError('peer confirmation incomplete')
            for key, minimum in [('active_comparisons', 37), ('rollback_loads', 1)]:
                if type(row.get(key)) is not int or row[key] < minimum:
                    raise ValueError('active prefix comparisons or actual rollback loads missing')
            direct = row.get('direct', {})
            if any(type(direct.get(key)) is not int or direct[key] < 1 for key in ('sent', 'received')):
                raise ValueError('direct packet delivery unobserved')
            rtc = peer.get('rtc', {})
            teardown = rtc.get('teardown', {})
            if (type(teardown.get('channels')) is not int or teardown['channels'] != 3 * (link_count + replaced)
                    or type(teardown.get('connections_created')) is not int or teardown['connections_created'] < count - 1 + replaced
                    or type(teardown.get('connections')) is not int or teardown['connections'] != teardown['connections_created']):
                raise ValueError('actual browser data channels or ICE connections survived teardown')
            channels = rtc.get('channels')
            if not isinstance(channels, list) or len(channels) != 3 * (link_count + replaced):
                raise ValueError('actual browser data-channel inventory incomplete')
            for channel in channels:
                if (not isinstance(channel, dict) or type(channel.get('id')) is not int or channel['id'] not in (1, 2, 3)
                        or any(type(channel.get(key)) is not int or channel[key] < 0 for key in ('sent', 'received'))):
                    raise ValueError('browser channel identity or packet counts invalid')
            if any(sum(channel['id'] == channel_id for channel in channels) != link_count + replaced for channel_id in (1, 2, 3)):
                raise ValueError('browser default channel IDs incomplete')
            used = [channel for channel in channels if channel.get('sent', 0) > 0 or channel.get('received', 0) > 0]
            if len(used) != link_count:
                raise ValueError('a direct peer channel was not exercised')
            for channel in used:
                if (channel.get('id') != 3 or channel.get('ordered') is not False or channel.get('negotiated') is not True
                        or type(channel.get('maxPacketLifeTime')) is not int or channel['maxPacketLifeTime'] != 1
                        or 'maxRetransmits' not in channel or channel['maxRetransmits'] is not None or channel['sent'] < 1 or channel['received'] < 1):
                    raise ValueError('actual unreliable channel options differ from audited defaults')
            if any(type(rtc.get(key)) is not int or rtc[key] < 1 for key in ('sent', 'received')):
                raise ValueError('actual browser packet evidence missing')
            for key in ('dropped', 'reordered'):
                if type(rtc.get(key)) is not int or (rtc[key] < 1 if faults else rtc[key] != 0):
                    raise ValueError('data-channel fault controls unobserved')
            if mixed:
                validate_mixed_peer(row, rtc, index, count, default_budgets, physical_close, restore_pair)
                validate_recording(row.get('recording'), count, expected_engine)
                if row['mixed']['accepted_binary'] > witness['binary_receives']:
                    raise ValueError('addressed receipts exceed physical binary receipts')
                if not physical_close and index == 0 and row['mixed']['accepted_binary'] != 0:
                    raise ValueError('sender cannot receive its own broadcast relay output')
        if count == 2 and not faults and not mixed and result.get('browser') == 'chromium/chromium':
            validate_repeated_polls(record['peers'], plan_replacement)
        if mixed and sum(peer['result']['records'][0]['mixed']['accepted_binary'] for peer in record['peers']) < 2:
            raise ValueError('addressed relay packets and overlapping delivery missing')
        if mixed:
            validate_overlap(record['peers'], require_pressure=not physical_close)
        if physical_close:
            validate_physical_close(record['peers'], restore_pair)
        if restore_pair:
            validate_restored_pair(record['peers'])
    return result

def validate_repeated_polls(peers, plan_replacement=''):
    label = 'repeated WebRTC polling'
    rows = [peer['result']['records'][0].get('repeat_polls') for peer in peers]
    if any(not isinstance(row, dict) for row in rows):
        raise ValueError(f'{label} evidence missing')
    uuids = [row.get('uuid') for row in rows]
    if not all(map(is_uuid, uuids)) or len(set(uuids)) != 2:
        raise ValueError(f'{label} requires both live SDK identities')
    for index, (row, peer) in enumerate(zip(rows, peers)):
        codes = row.get('closed_codes')
        if codes != [2, 2, 2] or any(type(code) is not int for code in codes):
            raise ValueError(f'{label} must refuse closed work')
        teardown = peer['rtc']['teardown']
        sockets = 2 if index == 0 and not plan_replacement else 1
        if any(type(teardown.get(key)) is not int or teardown[key] != sockets for key in ('websockets', 'websockets_created')):
            raise ValueError(f'{label} signaling teardown missing')
        channel = next(channel for channel in peer['rtc']['channels'] if channel['id'] == 3)
        buffered = channel.get('maximumBuffered')
        if type(buffered) is not int or not 0 <= buffered <= 262144:
            raise ValueError(f'{label} physical channel backlog exceeded the queue budget')
        late = peer['rtc'].get('lateInput')
        payload = late.get('original') if isinstance(late, dict) else None
        if not isinstance(payload, str) or not re.fullmatch(r'(?:[0-9a-f]{2}){45,1024}', payload) or late.get('afterClose') != payload:
            raise ValueError(f'{label} closed-channel input missing or changed')
        source = 1 - index
        uuid = uuids[source]
        window = (0, 1) if index == 1 else (0, 40)
        validate_original_input(bytes.fromhex(payload), 2, uuid, sorted(uuids).index(uuid), source, 40, window, label)
        if index == 1:
            validate_live_repeated_polls(row, late, uuid, label)
    validate_retired_input(peers, uuids)
    if plan_replacement:
        validate_retained_plan(rows, uuids, plan_replacement)
        changes = 2 if plan_replacement == 'roundtrip' else 1
        expected_channels = list(range(3 * changes, 3 * changes + 3))
        held = peers[1]['rtc']['generationInput']['held']
        for index, peer in enumerate(peers):
            channels = peer['rtc']['generationInput'].get('replacementOpen')
            if channels != expected_channels or any(type(channel) is not int for channel in channels):
                raise ValueError('retained WebRTC plan replacement channels did not open')
            row = rows[index]['retained_plan']
            if (row.get('pending') != (held if index == 0 else '') or type(row.get('native_pending')) is not int or row['native_pending'] != 0
                    or type(row.get('staged_in_native')) is not int or row['staged_in_native'] != index):
                raise ValueError('retained WebRTC plan did not fence the owned packet')
    else:
        validate_retired_generation(rows, uuids)


def validate_retired_generation(rows, uuids):
    label = 'retired WebRTC generation'
    generations = [row.get('generation') for row in rows]
    if any(not isinstance(row, dict) for row in generations):
        raise ValueError(f'{label} evidence missing')
    first, second = generations
    shared = ('room', 'initial', 'replacement', 'joined')
    if (any(not is_uuid(first.get(key)) for key in shared)
            or any(first[key] != second.get(key) for key in shared)
            or first['initial'] == first['replacement'] or first['joined'] in uuids):
        raise ValueError(f'{label} room or plan identity invalid')
    roster = sorted([*uuids, first['joined']])
    for index, row in enumerate(generations):
        if (row.get('roster') != roster or row.get('plan_peers') != sorted(set(roster) - {uuids[index]})
                or not valid_plan_retirement(row, index)):
            raise ValueError(f'{label} retirement or state invalid')


def valid_plan_retirement(row, index):
    codes = row.get('retired_codes')
    return (codes == [2, 2, 2] and all(type(code) is int for code in codes) and row.get('signaling_open') is True
            and all(type(row.get(key)) is int for key in ('initial_revision', 'retired_revision', 'frame', 'confirmed', 'latest_remote'))
            and 0 < row['initial_revision'] < row['retired_revision']
            and row['frame'] == 41 - index and 38 <= row['confirmed'] <= row['latest_remote'] < 40
            and isinstance(row.get('state'), str) and re.fullmatch(r'(?:[0-9a-f]{2}){12}', row['state'])
            and int.from_bytes(bytes.fromhex(row['state'])[:4], 'little') == row['frame'])


def validate_retained_plan(rows, uuids, mode):
    label = 'retained WebRTC plan'
    path = [row.get('retained_plan') for row in rows]
    changes = 2 if mode == 'roundtrip' else 1
    canonical = canonical_history(38)[-1]
    for index, row in enumerate(path):
        if (not isinstance(row, dict) or not valid_plan_retirement(row, index)
                or row['retired_revision'] - row['initial_revision'] != changes or row.get('confirmed_state') != canonical):
            raise ValueError(f'{label} retirement or state invalid')
        authorities = row.get('authorities')
        if (not isinstance(authorities, list) or len(authorities) != 2 + changes
                or any(not isinstance(authority, dict) or authority.get('uuid') != uuids[1 - index]
                       or type(authority.get('initiate')) is not bool or not is_uuid(authority.get('generation')) for authority in authorities)
                or authorities[0] != authorities[1] or any(type(authority.get('revision')) is not int
                    or authority['revision'] != row['initial_revision'] + max(step - 1, 0) for step, authority in enumerate(authorities))):
            raise ValueError(f'{label} original and repeated authorities invalid')
        original, changed = authorities[0], authorities[2]
        if mode == 'roundtrip':
            if (changed['generation'] == original['generation'] or changed['initiate'] != original['initiate']
                    or authorities[3]['generation'] != original['generation'] or authorities[3]['initiate'] != original['initiate']):
                raise ValueError(f'{label} did not round trip the same generation and roles')
        elif changed['generation'] != original['generation'] or changed['initiate'] == original['initiate']:
            raise ValueError(f'{label} did not reverse the offerer at the same generation')
    if (not is_uuid(path[0].get('room')) or path[0]['room'] != path[1].get('room')
            or any(a['generation'] != b['generation'] or a['initiate'] == b['initiate']
                   for a, b in zip(path[0]['authorities'], path[1]['authorities']))):
        raise ValueError(f'{label} common room or peer agreement invalid')


def is_uuid(value):
    return isinstance(value, str) and re.fullmatch(r'[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}', value) is not None


def validate_retired_input(peers, uuids):
    label = 'retired WebRTC generation'
    sent, received = [peer['rtc'].get('generationInput') for peer in peers]
    packets = sent.get('sent') if isinstance(sent, dict) else None
    held = received.get('held') if isinstance(received, dict) else None
    if (not isinstance(packets, list) or not 1 <= len(packets) <= 8
            or any(not isinstance(packet, str) or not re.fullmatch(r'(?:[0-9a-f]{2}){45,1024}', packet) for packet in packets)
            or len(set(packets)) != len(packets) or not isinstance(held, str) or held not in packets or received.get('released') != held
            or received.get('sent') != [] or sent.get('held') is not None or sent.get('released') is not None
            or received.get('handlerFence') is not True or sent.get('handlerFence') is not False):
        raise ValueError(f'{label} physical send, hold or replay invalid')
    for packet in packets:
        payload = bytes.fromhex(packet)
        start = validate_original_input(payload, 2, uuids[0], sorted(uuids).index(uuids[0]), 0, 41, (0, 41), label)
        if start + int.from_bytes(payload[52:54], 'little') != 41:
            raise ValueError(f'{label} packet lacks the held frame')


def validate_live_repeated_polls(row, late, sender, label):
    if late.get('liveHandler') != late['original']:
        raise ValueError(f'{label} exact input must enter the live Godot handler')
    if type(row.get('frame')) is not int or row['frame'] != 1:
        raise ValueError(f'{label} must start during prediction')
    for key in ('sent', 'received', 'consumed'):
        entries = row.get(key)
        if (not isinstance(entries, list) or len(entries) != 3
                or any(type(entry) is not int or not 0 <= entry <= 32 for entry in entries)):
            raise ValueError(f'{label} work evidence outside the per-turn budget')
    if sum(row['sent']) < 1 or row['received'] != [1, 0, 0] or row['consumed'] != [1, 0, 0]:
        raise ValueError(f'{label} must consume the held input once and leave the next two polls idle on receive')
    admitted = row.get('admitted')
    if (late.get('live') != late['original'] or admitted != [{'sender': sender, 'payload': late['original'], 'code': 0}]
            or type(admitted[0]['code']) is not int):
        raise ValueError(f'{label} held input bytes or sender differ at application admission')


def validate_mixed_peer(row, rtc, index, count, default_budgets, physical_close, restore_pair):
    state = row.get('mixed', {})
    closed = [channel for channel in rtc['channels'] if channel.get('physicalCloseFrame') is not None] if physical_close else []
    work_budget = 8 if default_budgets else 32
    expected_routes = 0 if restore_pair else len(closed)
    for key, expected in [('route_budget', 8), ('send_budget', work_budget), ('receive_budget', work_budget), ('caller_pending', 0), ('relay_peers', expected_routes)]:
        if type(state.get(key)) is not int or state[key] != expected:
            raise ValueError('mixed transport budget or final ownership invalid')
    for key in ('maximum_pending', 'maximum_relay_pending', 'maximum_relay_received'):
        if type(state.get(key)) is not int or not 0 <= state[key] <= 128:
            raise ValueError('mixed owned queues exceeded their limits')
    if type(state.get('accepted_binary')) is not int or state['accepted_binary'] < 0:
        raise ValueError('addressed binary receipt count invalid')
    if type(state.get('overlap_packets')) is not int or state['overlap_packets'] != (1 if index == 0 else 0):
        raise ValueError('actual overlapping packet control missing')
    channels = [channel for channel in rtc['channels'] if channel['id'] == 3]
    if (rtc.get('captureError') is not False or type(rtc.get('maximumRelayBuffered')) is not int
            or not 0 <= rtc['maximumRelayBuffered'] <= 262144):
        raise ValueError('physical relay buffer or packet capture invalid')
    validate_payloads(state.get('relay_payloads'))
    if len(state['relay_payloads']) > state['accepted_binary']:
        raise ValueError('relay payload inventory exceeds addressed receipts')
    for channel in channels:
        validate_payloads(channel.get('earlySent'))
        validate_payloads(channel.get('earlyReceived'))
        if type(channel.get('maximumBuffered')) is not int or not 0 <= channel['maximumBuffered'] <= 262144:
            raise ValueError('physical direct buffer exceeded its limit')
    blocked = [channel for channel in channels if channel.get('blockedLink') is True]
    if len(blocked) != (1 if index == 0 else 0):
        raise ValueError('mixed fault must affect exactly one outgoing link')
    if index == 0 and not physical_close:
        if state.get('switched') is not True or state.get('restored') is not True:
            raise ValueError('fallback or direct restoration unobserved')
        if type(rtc.get('binarySent')) is not int or rtc['binarySent'] < 2:
            raise ValueError('physical binary relay sends missing')
        if (type(blocked[0].get('blockedReads')) is not int or blocked[0]['blockedReads'] < 1
                or type(blocked[0].get('mixedSent')) is not int or blocked[0]['mixedSent'] != 0):
            raise ValueError('direct send pressure did not block the selected link')
        if count > 2 and any(type(channel.get('mixedSent')) is not int or channel['mixedSent'] < 1 for channel in channels if not channel['blockedLink']):
            raise ValueError('healthy links lost direct service during fallback')
    for channel in channels:
        if physical_close and channel in closed: continue
        if type(channel.get('restoredSent')) is not int or channel['restoredSent'] < 1:
            raise ValueError('physical direct sends after restoration missing')

def validate_physical_close(peers, restore_pair=False):
    overlap = peers[0]['result']['records'][0]['mixed']['overlap']
    recipient = next(index for index, peer in enumerate(peers) if peer['result']['records'][0]['mixed']['uuid'] == overlap['recipient'])
    for index, peer in enumerate(peers):
        state, rtc = peer['result']['records'][0]['mixed'], peer['rtc']
        affected = index in (0, recipient)
        closed = [channel for channel in rtc['channels'] if channel.get('physicalCloseFrame') is not None]
        if len(closed) != int(affected) or state.get('switched') is not affected or state.get('restored') is not (affected and restore_pair):
            raise ValueError('physical outage did not have the expected relay and restoration outcome')
        for channel in rtc['channels']:
            initiated = channel.get('closeInitiatedFrame')
            if channel in closed:
                frame = channel['physicalCloseFrame']
                if channel['id'] != 3 or type(frame) is not int or not (4 if index == 0 else 3) <= frame <= 8:
                    raise ValueError('physical unreliable channel did not close during active prediction')
                expected = 4 if index == 0 else None
                if initiated != expected or (expected is not None and type(initiated) is not int):
                    raise ValueError('physical close did not originate once at source frame four')
                if type(channel.get('restoredSent')) is not int or channel['restoredSent'] != 0:
                    raise ValueError('closed channel unexpectedly carried late gameplay')
                inventory = channel['earlySent'] if index == 0 else channel['earlyReceived']
                if overlap['payload'] not in inventory:
                    raise ValueError('closed pair does not match the correlated original input')
            elif initiated is not None:
                raise ValueError('unexpected physical close initiator')
            elif channel['id'] == 3 and not (restore_pair and affected and channel is rtc['channels'][-1]):
                if type(channel.get('mixedSent')) is not int or channel['mixedSent'] < 1:
                    raise ValueError('healthy links lost physical direct service during outage')
        if affected and (type(rtc.get('binarySent')) is not int or rtc['binarySent'] < 2
                         or state['accepted_binary'] < 2):
            raise ValueError('closed pair did not continue bidirectional physical relay traffic')

def ordered_packets(events, max_bytes=1024):
    if not isinstance(events, list) or len(events) > 256:
        raise ValueError('restoration packet inventory exceeds its capture limit')
    packets = {}
    previous = 0
    for observation in events:
        if not isinstance(observation, list) or len(observation) != 2 or type(observation[0]) is not int or observation[0] <= previous:
            raise ValueError('restoration packet order invalid')
        previous, payload = observation
        validate_payloads([payload], max_bytes)
        packets[previous] = bytes.fromhex(payload)
    return packets


def reciprocal_ice(left, right):
    return bool(left.get('local') and left.get('remote') and left['local'] == right.get('remote') and left['remote'] == right.get('local'))


def validate_restored_pair(peers):
    states = [peer['result']['records'][0]['mixed'] for peer in peers]
    identities = [state['uuid'] for state in states]
    recipient = identities.index(states[0]['overlap']['recipient'])
    room = states[0]['restoration_room']
    if (not room.get('generation') or not room.get('room_id') or room.get('roster') != sorted(identities)
            or room.get('session') != bytes([len(peers)] * 16).hex()):
        raise ValueError('frozen restoration room identity differs')

    def original(payload, source, description, first_frame=3):
        sender = identities[source]
        return validate_original_input(payload, len(peers), sender, room['roster'].index(sender), source, 40, (first_frame, 40), description)

    replacements = []
    for index, (peer, state) in enumerate(zip(peers, states)):
        observed = state['restoration_room']
        if (type(observed.get('revision')) is not int or observed['revision'] < 1 or state.get('restored_room') != observed
                or any(observed.get(field) != room[field] for field in ('generation', 'session', 'room_id', 'roster'))):
            raise ValueError('peer restoration room identity differs')
        inputs = ordered_packets(peer['rtc'].get('restorationRelay'), 1200)
        if index not in (0, recipient):
            if inputs:
                raise ValueError('healthy direct peer received relay gameplay')
            continue
        remote = recipient if index == 0 else 0
        channels = peer['rtc']['channels']
        old = next(channel for channel in channels if channel.get('physicalCloseFrame') is not None)
        replacement = channels[-1]
        prior, new = old['input'], replacement['input']
        closed_at, opened_at = prior.get('close'), new.get('open')
        if (type(closed_at) is not int or type(opened_at) is not int or not 0 < closed_at < opened_at
                or not prior['local'] or not prior['remote'] or not new['local'] or not new['remote']
                or new['local'] == prior['local'] or new['remote'] == prior['remote'] or replacement.get('physicalCloseFrame') is not None):
            raise ValueError('replacement direct channel does not follow the physical close with fresh ICE credentials')
        remote_close_frame = next(channel['physicalCloseFrame'] for channel in peers[remote]['rtc']['channels']
                                  if channel.get('physicalCloseFrame') is not None)
        new_relay_input_during_outage = False
        for order, carrier in inputs.items():
            sender, payload, _, _ = decode_relay_carrier(carrier)
            envelope = bytes.fromhex(payload)
            if (sender != identities[remote].replace('-', '') or envelope[:5] != b'FSR1\x01' or envelope[5:21].hex() != room['session']
                    or envelope[21:37].hex() != sender or envelope[37:53].hex() != identities[index].replace('-', '')
                    or int.from_bytes(envelope[53:57], 'little') != len(envelope) - 57):
                raise ValueError('restoration relay packet arrived outside the affected pair')
            packet = envelope[57:]
            start = original(packet, remote, 'restoration relay')
            last = start + int.from_bytes(packet[52:54], 'little') - 1
            new_relay_input_during_outage |= closed_at < order < opened_at and last > remote_close_frame
        if not new_relay_input_during_outage:
            raise ValueError('affected pair did not receive new addressed relay gameplay during the physical outage')
        for channel in channels:
            if channel['id'] != 3 or channel is old or channel is replacement:
                continue
            healthy = channel['input']
            partners = [source for source, other in enumerate(peers) if source != index
                        for link in other['rtc']['channels'] if link['id'] == 3 and reciprocal_ice(healthy, link['input'])]
            if len(partners) != 1 or partners[0] == remote:
                raise ValueError('healthy direct channel lacks its original reciprocal peer')
            for direction, source in (('sent', index), ('received', partners[0])):
                gameplay = [payload for order, payload in ordered_packets(healthy[direction]).items() if closed_at < order < opened_at]
                if not gameplay:
                    raise ValueError('healthy channel did not carry gameplay during the physical outage')
                for payload in gameplay:
                    original(payload, source, 'healthy direct', first_frame=0)
        observations = []
        for direction in ('sent', 'received'):
            observations.append({payload for order, payload in ordered_packets(new[direction]).items() if order > opened_at})
        replacements.append((index, new, *observations))
    for (source, sender, sent, _), (_, receiver, _, received) in (replacements, list(reversed(replacements))):
        if not reciprocal_ice(sender, receiver):
            raise ValueError('replacement channels are not reciprocal')
        if not (shared := sent.intersection(received)):
            raise ValueError('replacement direct game input did not cross the physical pair')
        for payload in shared:
            original(payload, source, 'restored direct')


def validate_payloads(values, max_bytes=1024):
    if (not isinstance(values, list) or len(values) > 128 or any(not isinstance(value, str)
            or not 2 <= len(value) <= max_bytes * 2 or len(value) % 2 or not re.fullmatch('[0-9a-f]+', value) for value in values)):
        raise ValueError('bounded physical packet inventory invalid')

def validate_overlap(peers, require_pressure=False):
    identities = [peer['result']['records'][0]['mixed'].get('uuid') for peer in peers]
    if (any(not isinstance(identity, str) or not re.fullmatch(r'[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}', identity)
            for identity in identities) or len(set(identities)) != len(peers)):
        raise ValueError('mixed physical peer identities invalid')
    source = peers[0]
    state = source['result']['records'][0]['mixed']
    if require_pressure and state.get('pressured_peer') not in identities[1:]:
        raise ValueError('pressured direct channel was not attributed to a relayed peer')
    overlap = state.get('overlap', {})
    if not isinstance(overlap, dict) or overlap.get('recipient') not in identities[1:]:
        raise ValueError('overlap recipient missing from the remote roster')
    payload = overlap.get('payload')
    validate_payloads([payload])
    validate_overlap_input(bytes.fromhex(payload), len(peers), identities[0], sorted(identities).index(identities[0]))
    recipient = peers[identities.index(overlap['recipient'])]
    if (not any(payload in channel['earlySent'] for channel in source['rtc']['channels'] if channel['id'] == 3)
            or not any(payload in channel['earlyReceived'] for channel in recipient['rtc']['channels'] if channel['id'] == 3)
            or payload not in recipient['result']['records'][0]['mixed']['relay_payloads']):
        raise ValueError('the same overlap packet was not delivered by direct and relay')
    if any(peer['result']['records'][0]['mixed'].get('overlap') != {} for peer in peers[1:]):
        raise ValueError('unexpected overlap producer')

def validate_overlap_input(raw, count, sender, slot):
    validate_original_input(raw, count, sender, slot, 0, 40, (0, 3), 'overlap')


def validate_disabled_control(returncode, output):
    failures = []
    for line in output.splitlines():
        try:
            value = json.loads(line)
        except json.JSONDecodeError:
            continue
        if isinstance(value, dict) and 'failure' in value: failures.append(value)
    if type(returncode) is not int or returncode == 0 or len(failures) != 1:
        raise ValueError('disabled fallback control did not fail once')
    failure = failures[0]
    diagnostic = failure.get('failure', '')
    if (not isinstance(diagnostic, str) or not (diagnostic.startswith('Error: page evaluation exceeded active progress deadline ')
            or re.match(r'Error: peer [01] gameplay stalled ', diagnostic))
            or failure.get('errors') != [] or failure.get('records') != []):
        raise ValueError('disabled fallback failed outside the gameplay watchdog')
    rooms = failure.get('failed_rooms')
    if not isinstance(rooms, list) or len(rooms) != 1 or rooms[0].get('players') != 2 or len(rooms[0].get('peers', [])) != 2:
        raise ValueError('disabled fallback room diagnostics missing')
    for index, peer in enumerate(rooms[0]['peers']):
        if peer.get('index') != index or not isinstance(peer.get('frame'), str) or not peer['frame'].isdigit() or not 4 <= int(peer['frame']) < 16:
            raise ValueError('disabled fallback did not stall in the pressure interval')
    prefix = re.match(r'Error: (?:page evaluation exceeded active progress deadline|peer [01] gameplay stalled) ', diagnostic).group()
    expired_peer = re.match(r'Error: peer ([01]) gameplay stalled ', diagnostic)
    validate_gameplay_diagnostic(diagnostic[len(prefix):], rooms[0]['peers'], int(expired_peer[1]) if expired_peer else None)
    channels = rooms[0]['peers'][0].get('rtc', {}).get('channels', [])
    if not any(channel.get('id') == 3 and type(channel.get('blocked_reads')) is int and channel['blocked_reads'] > 0
               and channel.get('buffered_amount') == 262144 for channel in channels):
        raise ValueError('disabled fallback channel pressure was not observed')
    return failure

def validate_gameplay_diagnostic(text, captured, expired_peer=None):
    try:
        value = json.loads(text)
    except json.JSONDecodeError as error:
        raise ValueError('watchdog diagnostic is not JSON') from error
    numeric = lambda item: type(item) in (int, float) and math.isfinite(item) and item >= 0
    if (not isinstance(value, dict) or any(not numeric(value.get(field)) for field in ('elapsed_ms', 'deadline_ms', 'round_started_ms'))
            or value['elapsed_ms'] < value['deadline_ms'] or value['round_started_ms'] > value['elapsed_ms']
            or any(not isinstance(value.get(field), list) or len(value[field]) != 2
                   for field in ('peers', 'last_samples', 'evaluations', 'attempts'))):
        raise ValueError('watchdog diagnostic timing or peer inventory invalid')
    elapsed = value['elapsed_ms']
    def valid_sample(sample):
        if (not isinstance(sample, dict) or type(sample.get('frame')) is not int or not -1 <= sample['frame'] <= 39
                or type(sample.get('done')) is not bool or not numeric(sample.get('elapsed_ms')) or sample['elapsed_ms'] > elapsed
                or 'progress' not in sample):
            return False
        progress = sample['progress']
        if progress is None: return True
        return (isinstance(progress, dict) and all(isinstance(progress.get(field), list) and len(progress[field]) == 1
                for field in ('received', 'acked')) and type(progress.get('confirmed')) is int
                and all(type(item) is int and -1 <= item <= 39 for item in [progress['confirmed'], *progress['received'], *progress['acked']]))
    pending = []
    unaccepted = []
    for index, peer in enumerate(value['peers']):
        sample, current, attempt = (value[field][index] for field in ('last_samples', 'evaluations', 'attempts'))
        if (not isinstance(peer, dict) or type(peer.get('frame')) is not int or peer['frame'] != int(captured[index]['frame'])
                or peer.get('done') is not False or peer.get('final_ms', False) is not None or peer.get('frontier', False) is not None
                or not numeric(peer.get('changed_ms')) or not valid_sample(sample) or sample['frame'] != peer['frame']
                or sample['done'] is not False or not peer['changed_ms'] <= sample['elapsed_ms'] < min(240000, peer['changed_ms'] + 20000)):
            raise ValueError('watchdog diagnostic is not the captured gameplay stall')
        if (not isinstance(attempt, dict) or not numeric(attempt.get('started_ms')) or attempt['started_ms'] > elapsed
                or 'completed_ms' not in attempt):
            raise ValueError('watchdog diagnostic attempt timing invalid')
        started, completed = attempt['started_ms'], attempt['completed_ms']
        if completed is None:
            if current is not None or sample['elapsed_ms'] > started:
                raise ValueError('watchdog diagnostic pending evaluation invalid')
            pending.append(started)
        else:
            if (not numeric(completed) or not started <= completed <= elapsed or not valid_sample(current)
                    or current['elapsed_ms'] != completed or sample['elapsed_ms'] > completed
                    or current['frame'] < sample['frame']):
                raise ValueError('watchdog diagnostic completed evaluation invalid')
            if current != sample:
                if (completed < min(240000, peer['changed_ms'] + 20000) or completed != elapsed
                        or sample['elapsed_ms'] > started):
                    raise ValueError('watchdog diagnostic unaccepted evaluation timing invalid')
                unaccepted.append(index)
    if ((pending and value['round_started_ms'] != min(pending))
            or (not pending and value['round_started_ms'] != elapsed)):
        raise ValueError('watchdog diagnostic round start invalid')
    if expired_peer is None:
        if unaccepted:
            raise ValueError('watchdog diagnostic timer followed a rejected sample')
    elif unaccepted != [expired_peer] or elapsed >= 240000:
        raise ValueError('watchdog diagnostic named peer did not alone expire before the absolute deadline')
    expected_deadline = min(240000, min(peer['changed_ms'] for peer in value['peers']) + 20000)
    if abs(value['deadline_ms'] - expected_deadline) > 0.001:
        raise ValueError('watchdog diagnostic did not reach the gameplay inactivity deadline')
    return value

def validate_restore_control(result, kind="corrupt"):
    if (not isinstance(result, dict) or result.get('passed') is not True or result.get('corrupt') is not (kind == 'corrupt')
            or result.get('defaultFactory') is not (kind == 'default')
            or result.get('faults') is not False or type(result.get('browser_instances')) is not int or result['browser_instances'] != 2 or result.get('errors') != []):
        raise ValueError('snapshot corruption control did not complete')
    records = result.get('records')
    if not isinstance(records, list) or len(records) != 1 or records[0].get('players') != 2 or len(records[0].get('peers', [])) != 2:
        raise ValueError('snapshot control peer inventory incomplete')
    for peer in records[0]['peers']:
        witness = peer.get('result', {})
        failure = witness.get('failure', {})
        errors = failure.get('errors')
        expected = errors == ['direct_poll_3_peer_0'] if kind == 'default' else (
            isinstance(errors, list) and len(errors) == 1 and isinstance(errors[0], str)
            and errors[0].startswith('canonical_prefix_frame_') and errors[0][len('canonical_prefix_frame_'):].isdigit())
        if witness.get('passed') is not False or failure.get('stage') != ('handshake' if kind == 'default' else 'gameplay') or not expected:
            raise ValueError('snapshot corruption rejected outside canonical gameplay prefix comparison')
    return result


def acquire_host(leases, name):
    if not host_capacity.acquire_when_free(name, HOST_WAIT_SECONDS):
        raise ValueError('the development host stayed busy; the browser witness needs a responsive host')
    leases.callback(host_capacity.release)


def main():
    with ExitStack() as leases:
        run_probe(leases)


def run_probe(leases):
    parser = ReceiptParser(description=__doc__, receipt='signalfish-webrtc.json',
                           variants={'--relay-reconnect': 'online-relay-reconnect.json', '--online-replans': 'online-replans.json',
                                     '--online-wide-mesh': 'online-wide-mesh.json', '--online-promotion': 'online-promotion.json',
                                     '--online-mixed-browser': 'online-mixed-browser.json',
                                     '--online-wide-mixed-browser': 'online-wide-mixed-browser.json',
                                     '--online-replay-interruption': 'online-replay-interruption.json',
                                     '--online-example': 'online-example.json', '--online-turn-mesh': 'online-turn-mesh.json',
                                     '--ice-failure': 'signalfish-webrtc-ice.json'})
    parser.add_argument('--server', type=Path, required=True)
    parser.add_argument('--server-source', type=Path, required=True)
    parser.add_argument('--build-receipt', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--godot', help='engine name on PATH or a path to it; requires exactly one --version')
    parser.add_argument('--version', action='append', help='pinned engine version; defaults to minimum and current')
    parser.add_argument('--offline', action='store_true')
    parser.add_argument('--browser-pair', choices=PAIRS, default='chromium', help='two independent browser processes; default chromium')
    parser.add_argument('--render-profile', choices=('default', 'pinned'), default='default',
                        help='draw the recording fixture with the official Web template in the pinned profile')
    parser.add_argument('--online-example', action='store_true', help='export and drive the shipped two-player online example')
    parser.add_argument('--relay-reconnect', action='store_true', help='run the relay-only socket reconnect witness')
    parser.add_argument('--online-replans', action='store_true', help='exercise live routing plan changes in the shipped online example')
    parser.add_argument('--online-promotion', action='store_true', help='exercise a server-issued relay-to-mesh promotion in the shipped example')
    parser.add_argument('--online-mixed-browser', action='store_true', help='play a two-seat Chromium and Firefox match across channel replacement')
    parser.add_argument('--online-wide-mixed-browser', action='store_true', help='play four- and eight-seat mixed-browser recovery and healthy rooms')
    parser.add_argument('--wide-mixed-suspension-only', action='store_true', help='select the four-seat healthy and open-channel suspension rooms')
    parser.add_argument('--online-wide-mesh', action='store_true', help='exercise four- and eight-seat mesh rooms in the shipped scene')
    parser.add_argument('--online-replay-interruption', action='store_true', help='verify pending replay capture after signaling loss')
    parser.add_argument('--online-turn-mesh', action='store_true', help='cut the selected UDP TURN route of a playable four-seat mesh')
    parser.add_argument('--ice-failure', action='store_true', help='exercise the selected ICE route and its independent controls using local coturn')
    parser.add_argument('--ice-turn-protocol', choices=('udp', 'tcp'), help='browser connection to coturn for --ice-failure (default: udp)')
    parser.add_argument('--label', action='append', choices=LABELS + PHYSICAL_LABELS, help='transport witness label to run; the physical relay labels are opt-in')
    parser.add_argument('--physical-relay-only', action='store_true', help='use relay plans at every size in the paired physical relay labels')
    parser.add_argument('--performance', action='store_true', help='measure clean Chromium gameplay after eight warmup frames')
    parser.add_argument('--plan-replacement', choices=('roundtrip', 'offerer'), help='replace the live two-player plan while retaining its peer object')
    args = parser.parse_args()
    focused_online = (args.relay_reconnect, args.online_replans, args.online_wide_mesh, args.online_promotion, args.online_turn_mesh,
                      args.online_mixed_browser, args.online_wide_mixed_browser, args.online_replay_interruption)
    if args.wide_mixed_suspension_only and not args.online_wide_mixed_browser:
        parser.error('--wide-mixed-suspension-only requires --online-wide-mixed-browser')
    wide_mixed_cases = ()
    if args.online_wide_mixed_browser:
        from online_example_probe import WIDE_MIXED_CASES, WIDE_MIXED_SUSPENSION_CASES
        wide_mixed_cases = WIDE_MIXED_SUSPENSION_CASES if args.wide_mixed_suspension_only else WIDE_MIXED_CASES
    if sum(focused_online) > 1:
        parser.error('select one online witness')
    if any(focused_online):
        args.online_example = True
    mixed_online = args.online_mixed_browser or args.online_wide_mixed_browser
    if mixed_online:
        if args.browser_pair not in ('chromium', 'chromium-firefox'):
            parser.error('mixed-browser online witnesses require a Chromium and Firefox pair')
        args.browser_pair = 'chromium-firefox'
    elif args.online_example and args.browser_pair != 'chromium':
        parser.error('--browser-pair applies to the transport witness; use --online-mixed-browser for the playable mixed pair')
    pair = PAIRS[args.browser_pair]
    if args.online_example and args.label:
        parser.error('--label applies to the transport witness')
    if args.ice_failure and (args.online_example or args.label or args.browser_pair != 'chromium' or args.render_profile != 'default'):
        parser.error('--ice-failure requires standalone headless Chromium')
    if args.ice_turn_protocol and not args.ice_failure:
        parser.error('--ice-turn-protocol requires --ice-failure')
    ice_turn_protocol = args.ice_turn_protocol or 'udp'
    turn_tool = shutil.which('turnserver') if args.ice_failure or args.online_turn_mesh else None
    if (args.ice_failure or args.online_turn_mesh) and not turn_tool:
        parser.error('the TURN witness requires coturn on PATH')
    labels = ['ice-failure'] if args.ice_failure else [label for label in LABELS + PHYSICAL_LABELS if label in (args.label or LABELS)]
    physical = set(PHYSICAL_LABELS).intersection(labels)
    if physical:
        if len(physical) != len(PHYSICAL_LABELS):
            parser.error('physical relay qualification requires held and unthrottled labels together')
        if args.browser_pair != 'chromium':
            parser.error('physical relay qualification requires Chromium')
    if args.physical_relay_only and (not physical or len(labels) != len(PHYSICAL_LABELS)):
        parser.error('--physical-relay-only requires exactly the held and unthrottled physical relay labels')
    if args.performance and (args.online_example or args.browser_pair != 'chromium' or labels != ['clean']):
        parser.error('--performance requires --label clean with Chromium')
    if args.plan_replacement and (args.online_example or args.browser_pair != 'chromium' or labels != ['clean'] or args.performance):
        parser.error('--plan-replacement requires --label clean with Chromium and no performance measurement')
    if args.browser_pair == 'webkit' and labels != ['recording-asymmetric']:
        parser.error('--browser-pair webkit requires --label recording-asymmetric')
    if args.render_profile != 'default' and (args.online_example or labels != ['recording-asymmetric']
            or args.browser_pair not in ('chromium', 'webkit')):
        parser.error('render profiles require --label recording-asymmetric with Chromium or WebKit')
    stun_tool = None
    if args.browser_pair in ('chromium-firefox', 'webkit'):
        stun = os.environ.get('FORTRESS_STUN_EXECUTABLE') or shutil.which('turnserver')
        if not stun:
            parser.error('install Coturn or set FORTRESS_STUN_EXECUTABLE to its turnserver binary')
        stun_tool = Path(stun)
    args.output.mkdir(parents=True, exist_ok=True)
    receipt = parser.selected_receipt()
    receipt.write_text('{"passed": false, "failure": "in_progress"}\n')
    pins = load_manifest()
    arch = {'aarch64': 'arm64', 'x86_64': 'x86_64'}.get(platform.machine())
    if platform.system() != 'Linux' or arch is None:
        raise ValueError('WebRTC tool bootstrap supports Linux arm64/x86_64')
    versions = args.version or [pins['godot']['minimum'], pins['godot']['current_stable']]
    if not versions or any(version not in [pins['godot']['minimum'], pins['godot']['current_stable']] for version in versions):
        raise ValueError('only pinned engine versions are accepted')
    if args.godot and len(versions) != 1:
        raise ValueError('--godot requires exactly one --version')
    # Firefox preparation replaces a shared install. Keep the same lease
    # through preparation, both editor runs and browser cleanup.
    lease_before_preparation = not args.online_example or mixed_online
    if lease_before_preparation:
        acquire_host(leases, HOST_LEASE_NAME)

    owned_logs = ['server.log', 'stun.log', 'tls-certificate.log', 'instrument-controls.log', 'webkit-gtk-version.log'] + [f'{version}-{suffix}.log' for version in versions
        for suffix in ('version', 'import', 'clock-test', 'export', 'clean', 'faults', 'corrupt', 'clean-events',
                       'faults-events', 'corrupt-events', 'default', 'default-events', 'mixed', 'mixed-events',
                       'recording-pressure', 'recording-pressure-events', 'recording-asymmetric', 'recording-asymmetric-events',
                       'mixed-default', 'mixed-default-events', 'mixed-disabled', 'mixed-disabled-events',
                       'mixed-close', 'mixed-close-events', 'mixed-restore', 'mixed-restore-events',
                       'peer-drop', 'peer-drop-events', 'peer-drop-corrupt', 'peer-drop-corrupt-events',
                       'peer-drop-close', 'peer-drop-close-events', 'peer-drop-answer', 'peer-drop-answer-events', 'peer-drop-relay', 'peer-drop-relay-events',
                       'peer-drop-missing', 'peer-drop-missing-events', 'peer-drop-missing-lost', 'peer-drop-missing-lost-events',
                       'peer-drop-donor-process', 'peer-drop-donor-process-events',
                       'peer-drop-commit', 'peer-drop-commit-events',
                       'peer-drop-second', 'peer-drop-second-events', 'peer-drop-overlap', 'peer-drop-overlap-events',
                       'peer-drop-rollback', 'peer-drop-rollback-events', 'peer-drop-foreign', 'peer-drop-foreign-events',
                       'peer-drop-room', 'peer-drop-room-events', 'peer-drop-room-continue', 'peer-drop-room-continue-events',
                       'peer-drop-process', 'peer-drop-process-events', 'peer-drop-process-missing', 'peer-drop-process-missing-events',
                       'peer-drop-room-after-drop', 'peer-drop-room-after-drop-events',
                       'peer-drop-room-before-drop', 'peer-drop-room-before-drop-events')]
    serial_labels = {'peer-drop-second-after-ack': 'after-ack', 'peer-drop-second-last-turn': 'last-turn'}
    owned_logs += [f'{version}-{label}-{kind}' for version in versions for label in serial_labels
                   for kind in ('control.json', 'events.log')]
    owned_logs += [f'{version}-{label}{suffix}.log' for version in versions
                   for label in (*serial_labels, *PHYSICAL_LABELS) for suffix in ('', '-events')]
    owned_logs += [f'{version}-{label}-control.json' for version in versions
                   for label in ('peer-drop-overlap', 'peer-drop-donor-process', 'recording-asymmetric')]
    if args.ice_failure:
        owned_logs.extend(f'{version}-ice-failure{suffix}' for version in versions for suffix in ('.log', '-events.log', '-events.log.turn'))
    if args.online_turn_mesh:
        from browser.online_turn_mesh import MODES
        owned_logs.extend(f'{version}-online-turn-mesh-{mode}{suffix}' for version in versions
                          for mode in MODES for suffix in ('.log', '-events.log', '-events.log.turn'))
    if args.online_replay_interruption or (args.online_example and not any(focused_online)):
        owned_logs.extend(f'{version}-online-replay-interruption{suffix}' for version in versions
                          for suffix in ('.log', '-events.log', '-delivery.frrp', '-interruption.frrp'))
    for name in owned_logs:
        (args.output / name).unlink(missing_ok=True)
    sdk_pin, server_pin = pins['sources']['sdk'], pins['sources']['server']
    sdk_archive = fetch(sdk_pin['archive'], 'sdk.tar.gz', args.offline)
    server_archive = fetch(server_pin['archive'], 'server.tar.gz', args.offline)
    build = json.loads(args.build_receipt.read_text())
    cargo = build_cargo(build)
    sources = {'addon': ROOT / 'addons/fortress_rollback', 'server': args.server.resolve(), 'sdk_archive': sdk_archive,
               'server_archive': server_archive, 'build_receipt': args.build_receipt, 'build_log': args.build_receipt.parent / 'build.log',
               'builder': ROOT / 'scripts/reference/signalfish_build_server.py', 'fetch': ROOT / 'scripts/reference/fetch.py',
               'godot_helper': ROOT / 'scripts/reference/godot_smoke.py', 'pins': ROOT / 'docs/reference/pins.json', 'run': ROOT / 'scripts/reference/run.py',
               'python': Path(sys.executable).resolve(), 'host_capacity': ROOT / 'scripts/host_capacity.py',
               'engine_path': ROOT / 'scripts/reference/engine_path.py', 'wire': ROOT / 'scripts/reference/wire.py',
               'native_launcher': ROOT / 'scripts/reference/signalfish_live_probe.py', 'sdk_launcher': ROOT / 'scripts/reference/signalfish_probe.py',
               'cargo': cargo, 'rustc': cargo.with_name('rustc'), 'launcher': Path(__file__).resolve(),
               'clock_test': ROOT / 'scripts/reference/signalfish_webrtc_probe_clock_test.gd', 'clock_fixture': ROOT / 'tests/unit/test_input_endpoint.gd',
               'generation': ROOT / 'scripts/reference/browser/webrtc_generation.gd',
               'host': ROOT / 'scripts/reference/signalfish_webrtc_probe.gd', 'setup': ROOT / 'scripts/reference/browser/webrtc_setup.gd',
               'game': ROOT / 'scripts/reference/browser/webrtc_game.gd',
               'timed_game': ROOT / 'scripts/reference/browser/webrtc_performance.gd',
               'performance_report': ROOT / 'scripts/reference/browser/webrtc_performance.py', 'import_helper': ROOT / 'scripts/reference/browser/webrtc_import.py',
               'mixed': ROOT / 'scripts/reference/browser/webrtc_mixed.gd',
               'recording': ROOT / 'scripts/reference/browser/webrtc_recording.gd',
               'physical': ROOT / 'scripts/reference/browser/webrtc_physical.gd',
               'physical_validator': ROOT / 'scripts/reference/browser/webrtc_physical.py',
               'physical_controller': ROOT / 'scripts/reference/browser/webrtc_physical.cjs',
               'relay_queues': ROOT / 'scripts/reference/browser/native_physical_relay.cjs',
               'asymmetric': ROOT / 'scripts/reference/browser/webrtc_asymmetric.gd',
               'asymmetric_validator': ROOT / 'scripts/reference/browser/webrtc_asymmetric.py',
               'asymmetric_controller': ROOT / 'scripts/reference/browser/webrtc_asymmetric.cjs',
               'relay_stream': ROOT / 'scripts/reference/browser/native_relay_proxy.cjs',
               'relay_carrier': ROOT / 'scripts/reference/browser/native_relay_trace.cjs',
               'recording_validator': ROOT / 'scripts/reference/browser/webrtc_recording.py',
               'drop': ROOT / 'scripts/reference/browser/webrtc_drop.gd',
               'drop_donor': ROOT / 'scripts/reference/browser/webrtc_drop_donor.gd',
               'drop_donor_validator': ROOT / 'scripts/reference/browser/webrtc_drop_donor.py',
               'drop_overlap': ROOT / 'scripts/reference/browser/webrtc_drop_overlap.gd',
               'drop_validator': ROOT / 'scripts/reference/browser/webrtc_drop.py',
               'drop_overlap_validator': ROOT / 'scripts/reference/browser/webrtc_drop_overlap.py',
               'browser_launcher': ROOT / 'scripts/reference/browser/webrtc.cjs',
               'browser_matrix': ROOT / 'scripts/reference/browser/webrtc_matrix.py',
               'phase_timings': ROOT / 'scripts/reference/browser/phase_timings.py',
               'receipt_arguments': ROOT / 'scripts/reference/receipt_arguments.py',
               'browser_display': ROOT / 'scripts/reference/browser/webrtc_display.cjs',
               'watchdog': ROOT / 'scripts/reference/browser/webrtc_watchdog.cjs', 'browser_runner': ROOT / 'scripts/reference/browser/webrtc_runner.py',
               'server_owner': ROOT / 'scripts/reference/browser/owned_server.py',
               'instrument_test': ROOT / 'scripts/reference/browser/webrtc_instrument.test.cjs',
               'online_browser': ROOT / 'scripts/reference/browser/online.cjs', 'online_host': ROOT / 'scripts/reference/browser/online_host.cjs',
               'display_test': ROOT / 'scripts/reference/browser/webrtc_display.test.cjs',
               'watchdog_test': ROOT / 'scripts/reference/browser/webrtc_watchdog.test.cjs', 'node': Path(shutil.which('node')),
               'browser_lock': ROOT / 'scripts/reference/browser/package-lock.json', 'openssl': Path(shutil.which('openssl'))}
    sources.update(rendered_scene=ROOT / 'scripts/reference/browser/webrtc_rendered.gd',
                   rendered_profile=ROOT / 'scripts/reference/browser/webrtc_rendered.py',
                   browser_installer=ROOT / 'scripts/reference/devcontainer_browsers.py')
    if turn_tool:
        sources['turn'] = Path(turn_tool).resolve()
    sources['ice_controller'] = ROOT / 'scripts/reference/browser/webrtc_ice.cjs'
    sources['ice_validator'] = ROOT / 'scripts/reference/browser/webrtc_ice.py'
    sources['ice_game'] = ROOT / 'scripts/reference/browser/webrtc_ice.gd'
    sources['local_stun'] = ROOT / 'scripts/reference/browser/local_stun.py'
    if stun_tool is not None:
        sources['stun'] = stun_tool
    if args.online_example:
        sources.update(online_example=ROOT / 'examples/online', offline_example=ROOT / 'examples/offline',
                       online_relay_browser=ROOT / 'scripts/reference/browser/online_relay_reconnect.cjs',
                       online_replans_browser=ROOT / 'scripts/reference/browser/online_replans.cjs',
                       online_promotion_browser=ROOT / 'scripts/reference/browser/online_promotion.cjs',
                       online_wide_mesh_browser=ROOT / 'scripts/reference/browser/online_wide_mesh.cjs',
                       online_mesh_suspension_browser=ROOT / 'scripts/reference/browser/online_mesh_suspension.cjs',
                       online_mesh_suspension_validator=ROOT / 'scripts/reference/browser/online_mesh_suspension.py',
                       online_replay_interruption_browser=ROOT / 'scripts/reference/browser/online_replay_interruption.cjs',
                       online_replay_interruption_validator=ROOT / 'scripts/reference/browser/online_replay_interruption.py',
                       online_turn_browser=ROOT / 'scripts/reference/browser/online_turn_mesh.cjs',
                       integration_game=ROOT / 'examples/integration/game.gd', integration_game_uid=ROOT / 'examples/integration/game.gd.uid',
                       online_launcher=ROOT / 'scripts/reference/online_example_probe.py',
                       online_diagnostics=ROOT / 'scripts/reference/online_diagnostics.py',
                       diagnostic_cli=ROOT / 'scripts/diagnose_trace.gd',
                       online_installer=ROOT / 'scripts/reference/online_install.py',
                       online_install_check=ROOT / 'scripts/reference/browser/online_install_check.gd',
                       license=ROOT / 'LICENSE',
                       diagnostic_guide=ROOT / 'docs/diagnostic-viewer.md',
                       online_guide=ROOT / 'docs/online-example.md', integration_guide=ROOT / 'docs/integration.md',
                       online_bridge=ROOT / 'scripts/reference/browser/online_bridge.gd')
        if args.online_turn_mesh:
            sources['online_turn_validator'] = ROOT / 'scripts/reference/browser/online_turn_mesh.py'
        online_labels = ('online', 'online-corrupt', 'online-events', 'online-corrupt-events', 'install', 'no-sdk-import',
                         'no-sdk', 'install-sdk', 'sdk-import', 'documented-export')
        if args.relay_reconnect:
            online_labels += tuple(f'relay-{count}{suffix}' for count in (2, 4, 8) for suffix in ('', '-events'))
        if args.online_replans or not args.relay_reconnect:
            online_labels += ('online-replans', 'online-replans-events')
        if args.online_promotion or not any(focused_online):
            online_labels += ('online-promotion', 'online-promotion-events')
        if args.online_mixed_browser:
            online_labels += ('online-mesh-2-mixed-browser', 'online-mesh-2-mixed-browser-events')
        if args.online_wide_mixed_browser:
            from online_example_probe import mesh_room_label
            online_labels += tuple(mesh_room_label(count, mixed=True, role=role) + suffix
                                   for count, role in wide_mixed_cases for suffix in ('', '-events'))
        if args.online_wide_mesh:
            online_labels += tuple(f'online-mesh-{count}{suffix}' for count in (4, 8) for suffix in ('', '-events'))
        if args.online_wide_mesh or not any(focused_online):
            online_labels += ('online-mesh-4-silent', 'online-mesh-4-silent-events')
        owned_logs.extend(f'{version}-{label}.log' for version in versions for label in online_labels)
        owned_logs.extend(f'{version}-online.png' for version in versions)
        owned_logs.extend(f'{version}-online-replay.frrp' for version in versions)
        owned_logs.extend(f'{version}-{name}' for version in versions
                          for name in ('online-viewer.png', 'diagnostic.json', 'diagnostic-reproduction.log'))
        for version in versions:
            (args.output / f'{version}-online.png').unlink(missing_ok=True)
            (args.output / f'{version}-online-replay.frrp').unlink(missing_ok=True)
            for name in ('online-viewer.png', 'diagnostic.json', 'diagnostic-reproduction.log'):
                (args.output / f'{version}-{name}').unlink(missing_ok=True)
            for label in online_labels:
                (args.output / f'{version}-{label}.log').unlink(missing_ok=True)
    node_modules = CACHE / 'browser/node_modules'
    if 'webkit' not in pair:
        browser_name = f"chromium-{pins['browser']['chromium_revision']}-{arch}.zip"
        browser_archive = fetch(pins['artifacts'][browser_name], browser_name, args.offline)
        browser_root = CACHE / 'webrtc-browser' / arch
        browser_root.mkdir(parents=True, exist_ok=True)
        prepare_zip(browser_archive, browser_root)
        sources['browser_installation'] = browser_root
        sources['browser_archive'] = browser_archive
        sources['browser_executable'] = browser_root / pins['browser']['chromium_executables'][arch]
    template_artifacts = {}
    sources['web_templates'] = ROOT / 'scripts/reference/web_templates.py'
    engines = {}
    environment = os.environ.copy()
    environment.update(XDG_DATA_HOME=str(CACHE / 'godot-data'),
                       FORTRESS_PLAYWRIGHT_PACKAGE=str(node_modules / '@playwright/test'),
                       FORTRESS_BROWSER_PAIR=json.dumps(pair), FORTRESS_WEBRTC_RENDER_PROFILE=args.render_profile,
                       FORTRESS_WEBRTC_PERFORMANCE=str(int(args.performance)), FORTRESS_WEBRTC_PLAN_REPLACEMENT=args.plan_replacement or '',
                       FORTRESS_WEBRTC_RELAY_ONLY=str(int(args.physical_relay_only)))
    if turn_tool:
        environment.update(FORTRESS_ICE_ADDRESS=stun_address(), FORTRESS_ICE_TURN=str(sources['turn']),
                           FORTRESS_ICE_TURN_PROTOCOL=ice_turn_protocol)
    browser_versions = {name: pins['browser'][name + '_version'] for name in ('chromium', 'firefox')}
    if 'webkit' in pair:
        browser_versions['webkit'] = prepare_webkit(pins, sources, environment)
        webkit_inputs = webkit_gtk_inputs(sources['webkit_executable'])
        sources.update(webkit_inputs)
        package_trees = (Path(environment['FORTRESS_PLAYWRIGHT_PACKAGE']),)
    else:
        environment['FORTRESS_CHROMIUM_EXECUTABLE'] = str(sources['browser_executable'])
        sources['browser_registry'] = node_modules / 'playwright-core/browsers.json'
        if digest(sources['browser_registry']) != pins['browser']['browser_registry_sha256']:
            raise ValueError('browser registry differs from pin')
        package_trees = tuple(node_modules / name for name in PACKAGE_RELATIVES)
    for package_tree in package_trees:
        if package_tree.is_symlink() or (package_tree.parent != node_modules and package_tree.parent.is_symlink()):
            raise ValueError('executed browser package is symlinked')
        for module in sorted(package_tree.rglob('*')):
            relative = module.relative_to(node_modules)
            if module.is_symlink():
                raise ValueError('executed browser module is symlinked')
            if module.is_file():
                sources['browser_package/' + relative.as_posix()] = module
    if 'firefox' in pair:
        prepare_firefox(pins, arch, args.offline, sources, environment)
    for version in versions:
        name = f'Godot_v{version}-stable_linux.{arch}.zip'
        archive = fetch(pins['artifacts'][name], name, args.offline)
        editor_dir = CACHE / 'webrtc-editors' / version
        editor_dir.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(archive) as package:
            expected_engine = hashlib.sha256(package.read(name[:-4])).hexdigest()
        prepare_zip(archive, editor_dir, executable_members=(name[:-4],))
        engine = resolve_engine(args.godot) if args.godot else editor_dir / name[:-4]
        validate_engine(engine, expected_engine)
        engines[version] = engine
        template_name = f'Godot_v{version}-stable_export_templates.tpz'
        template_artifacts[template_name] = pins['artifacts'][template_name]
        templates = web_template_archive(template_artifacts[template_name], template_name, args.offline, CACHE, fetch)
        template_dir = Path(environment['XDG_DATA_HOME']) / 'godot/export_templates' / (version + '.stable')
        template_dir.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(templates) as package:
            for member in package.namelist():
                if Path(member).name.startswith('web_'):
                    (template_dir / Path(member).name).write_bytes(package.read(member))
        sources.update({f'engine_{version}': engine, f'engine_archive_{version}': archive, f'templates_{version}': templates,
                        f'template_installation_{version}': template_dir})
    before = native_inventory(sources)
    server_before = source_inventory(args.server_source)
    expected = {name: before[name] for name in ('builder', 'fetch', 'pins', 'run', 'native_launcher', 'sdk_launcher', 'receipt_arguments', 'cargo', 'rustc')}
    expected['archive'] = before['server_archive']
    validate_build_receipt(build, server_pin['revision'], server_before, before['server'], expected, before['build_log'])
    if 'webkit' in pair:
        gtk_fingerprint = validate_webkit_gtk_pin(pins, arch, before)
        version_output = run([environment['FORTRESS_WEBKIT_EXECUTABLE'], '--version'], environment, args.output / 'webkit-gtk-version.log', timeout=10)
        gtk_version = webkit_runtime_version(version_output)
    run([str(sources['node']), '--test', str(sources['instrument_test']), str(sources['watchdog_test']), str(sources['display_test'])],
        environment, args.output / 'instrument-controls.log')
    records, executed_records = [], []
    with tempfile.TemporaryDirectory(prefix='fortress-real-webrtc-') as temporary, ExitStack() as network:
        root = Path(temporary)
        certificate, tls_private_key = root / 'localhost.crt', root / 'localhost.key'
        run([str(sources['openssl']), 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
             '-subj', '/CN=localhost', '-addext', 'subjectAltName=IP:127.0.0.1', '-keyout', str(tls_private_key), '-out', str(certificate)],
            environment, args.output / 'tls-certificate.log')
        environment.update(FORTRESS_TLS_CERT=str(certificate), FORTRESS_TLS_KEY=str(tls_private_key))
        sdk = extract(sdk_archive, sdk_pin, root / 'sdk-reference')
        server_source = extract(server_archive, server_pin, root / 'server-reference')
        if source_inventory(server_source) != server_before:
            raise ValueError('server source differs from pinned archive')
        config = json.loads((server_source / 'config.example.json').read_text())
        port = local_port()
        if args.online_example:
            from online_install import server_config
            max_players = 8 if args.relay_reconnect or args.online_wide_mesh or args.online_wide_mixed_browser else (2 if any(focused_online[:-1]) else 4)
            config = server_config(server_source, port, max_players=max_players)
        config['port'] = port
        config['session'].update(default_topology='mesh', enable_webrtc=True, enable_direct=False, enable_ice_pregather=False, ice_servers=[])
        if args.relay_reconnect:
            config['session'].update(default_topology='relay', enable_webrtc=False)
        config['turn'].update(enabled=False, urls=[], stun_urls=[])
        if stun_tool is not None:
            endpoint = network.enter_context(local_stun(stun_tool, root, args.output / 'stun.log'))
            config['session']['ice_servers'] = [{'urls': [endpoint]}]
        if not args.online_example:
            config['security']['allowed_apps'][0].update(app_id='fortress-live-webrtc', app_name='Local WebRTC rollback witness',
                                                        max_players_per_room=8, rate_limit_per_minute=100000)
        for key in config['rate_limit']:
            if key.startswith('max_'):
                config['rate_limit'][key] = max(config['rate_limit'][key], 1000000)
        server_environment = {'PATH': os.environ.get('PATH', ''), 'SIGNAL_FISH_CONFIG_JSON': json.dumps(config), 'RUST_LOG': 'error'}
        with (args.output / 'server.log').open('wb') as log:
            with OwnedServer(sources['server'], server_environment, port, log) as server:
                if args.online_example:
                    environment['FORTRESS_SERVER_CONTROL'] = server.url
                for version, engine in engines.items():
                    if args.online_example:
                        from online_example_probe import run_online
                        try:
                            with ExitStack() as editor_lease:
                                if not lease_before_preparation:
                                    acquire_host(editor_lease, 'online-witness')
                                record, executed_record = run_online(root, version, engine, sdk, sources, environment,
                                                                     args.output, certificate, tls_private_key, port, server,
                                                                     relay_reconnect=args.relay_reconnect, online_replans=args.online_replans,
                                                                     wide_mesh=args.online_wide_mesh, online_promotion=args.online_promotion,
                                                                     turn_mesh=args.online_turn_mesh, replay_interruption=args.online_replay_interruption,
                                                                     mixed_identity=(pair, browser_versions) if mixed_online else None,
                                                                     wide_mixed_cases=wide_mixed_cases)
                        except Exception as error:
                            # A rejected run names the step that failed and how long it took.
                            receipt.write_text(json.dumps({'passed': False, 'failure': str(error),
                                                          'step_durations': getattr(error, 'step_durations', [])},
                                                         indent=2) + '\n')
                            raise
                        records.append(record)
                        executed_records.append(executed_record)
                        continue
                    preparing_export = time.monotonic_ns()
                    project = root / version
                    project.mkdir()
                    shutil.copytree(sources['addon'], project / 'addons/fortress_rollback')
                    shutil.copytree(sdk / 'addons/signal_fish', project / 'addons/signal_fish')
                    for key, filename in [('host', 'host.gd'), ('generation', 'webrtc_generation.gd'), ('game', 'webrtc_game.gd'), ('setup', 'webrtc_setup.gd'),
                                          ('timed_game', 'webrtc_performance.gd'),
                                          ('mixed', 'webrtc_mixed.gd'), ('physical', 'webrtc_physical.gd'), ('recording', 'webrtc_recording.gd'),
                                          ('asymmetric', 'webrtc_asymmetric.gd'),
                                          ('rendered_scene', 'webrtc_rendered.gd'), ('drop', 'webrtc_drop.gd'),
                                          ('drop_overlap', 'webrtc_drop_overlap.gd'), ('drop_donor', 'webrtc_drop_donor.gd'),
                                          ('clock_test', 'clock_test.gd'), ('clock_fixture', 'clock_fixture.gd'), ('ice_game', 'webrtc_ice.gd')]:
                        shutil.copyfile(sources[key], project / filename)
                    (project / 'project.godot').write_text(
                        'config_version=5\n[application]\nconfig/name="WebRTC witness"\nrun/main_scene="res://main.tscn"\n'
                        '[rendering]\nrenderer/rendering_method="gl_compatibility"\n')
                    (project / 'main.tscn').write_text('[gd_scene load_steps=2 format=3]\n'
                        '[ext_resource type="Script" path="res://host.gd" id="1"]\n[node name="Witness" type="Node"]\nscript = ExtResource("1")\n')
                    (project / 'export_presets.cfg').write_text('[preset.0]\nname="Web"\nplatform="Web"\nrunnable=true\n'
                        'export_filter="all_resources"\ninclude_filter=""\nexclude_filter=""\n[preset.0.options]\n'
                        'variant/extensions_support=false\nvariant/thread_support=false\n')
                    export = root / ('export-' + version)
                    export.mkdir()
                    executed = {'addon': project / 'addons/fortress_rollback', 'sdk': project / 'addons/signal_fish',
                                'timed_game': project / 'webrtc_performance.gd', 'generation': project / 'webrtc_generation.gd',
                                'host': project / 'host.gd', 'game': project / 'webrtc_game.gd', 'setup': project / 'webrtc_setup.gd', 'project': project / 'project.godot',
                                'mixed': project / 'webrtc_mixed.gd', 'recording': project / 'webrtc_recording.gd', 'drop': project / 'webrtc_drop.gd',
                                'physical': project / 'webrtc_physical.gd',
                                'asymmetric': project / 'webrtc_asymmetric.gd',
                                'drop_overlap': project / 'webrtc_drop_overlap.gd', 'drop_donor': project / 'webrtc_drop_donor.gd',
                                'clock_test': project / 'clock_test.gd', 'clock_fixture': project / 'clock_fixture.gd', 'ice_game': project / 'webrtc_ice.gd',
                                'rendered_scene': project / 'webrtc_rendered.gd',
                                'scene': project / 'main.tscn', 'preset': project / 'export_presets.cfg', 'certificate': certificate, 'private_key': tls_private_key}
                    frozen = inventory(executed)
                    command = [str(engine), '--headless', '--path', str(project)]
                    actual = run([str(engine), '--version'], environment, args.output / f'{version}-version.log').strip()
                    if not actual.startswith(version + '.stable.'):
                        raise ValueError('unexpected engine version')
                    run(command + ['--editor', '--quit'], environment, args.output / f'{version}-import.log')
                    frozen = freeze_after_import(executed, frozen)
                    clock_output = run(command + ['--script', 'res://clock_test.gd', '--quit-after', '2'],
                                       environment, args.output / f'{version}-clock-test.log')
                    if 'WEBRTC_CLOCK_TEST passed' not in clock_output:
                        raise ValueError('transport clock regression incomplete')
                    recording_engine = engine_identity(clock_output, version, actual)
                    run(command + ['--export-release', 'Web', str(export / 'index.html')], environment, args.output / f'{version}-export.log')
                    presentation = None
                    if args.render_profile == 'pinned':
                        presentation = validate_stock_template(export, sources[f'templates_{version}'])
                    export_before = inventory({'export': export})
                    export_us = elapsed_us(preparing_export)
                    def run_label(label, cancel):
                        started = time.monotonic_ns()
                        faults = label == 'faults'
                        browser_command = [str(sources['node']), str(sources['browser_launcher']), str(export),
                                           f'ws://127.0.0.1:{port}/v3/ws', label, str(args.output / f'{version}-{label}-events.log')]
                        if label == 'mixed-disabled':
                            code, output = capture(browser_command, environment, args.output / f'{version}-{label}.log',
                                                   timeout=540, cancel=cancel)
                            result = validate_disabled_control(code, output)
                            validate_identity(result, pair, browser_versions)
                        else:
                            output = run_browser(browser_command, environment, args.output / f'{version}-{label}.log',
                                                 rooms=3 if label == 'ice-failure' else room_count(label), cancel=cancel)
                            validate_identity(json.loads(output), pair, browser_versions)
                            if label == 'ice-failure':
                                result = json.loads(output)
                                result['ice_verdict'] = validate_ice_witness(result, ice_turn_protocol)
                            elif label == 'peer-drop-overlap':
                                result = validate_drop_overlap(json.loads(output))
                                control = check_overlap_order_controls(result)
                                (args.output / f'{version}-{label}-control.json').write_text(json.dumps(control) + '\n')
                            elif label == 'peer-drop-donor-process':
                                result = validate_donor_history(json.loads(output), True)
                                control = check_donor_history_controls(result)
                                (args.output / f'{version}-{label}-control.json').write_text(json.dumps(control) + '\n')
                            elif label.startswith('peer-drop'):
                                result = validate_drop_browser(json.loads(output), label == 'peer-drop-corrupt', label == 'peer-drop-close',
                                                               label == 'peer-drop-answer', label == 'peer-drop-relay',
                                                               missing_history=label in ('peer-drop-missing', 'peer-drop-missing-lost'),
                                                               history_lost=label == 'peer-drop-missing-lost',
                                                               commit_loss=label == 'peer-drop-commit',
                                                               second_departure=label == 'peer-drop-second' or label in serial_labels,
                                                               second_boundary=serial_labels.get(label, ''),
                                                               rollback_departure=label == 'peer-drop-rollback',
                                                               foreign_proposal=label == 'peer-drop-foreign',
                                                               room_departure=label == 'peer-drop-room',
                                                               room_continue=label == 'peer-drop-room-continue',
                                                               process_death=label == 'peer-drop-process',
                                                               process_missing=label == 'peer-drop-process-missing',
                                                               room_after_drop=label == 'peer-drop-room-after-drop',
                                                               room_before_drop=label == 'peer-drop-room-before-drop')
                                if label == 'peer-drop-missing':
                                    validate_donor_history(result, False)
                                if label in serial_labels:
                                    control = check_serial_controls(result, serial_labels[label])
                                    (args.output / f'{version}-{label}-control.json').write_text(json.dumps(control) + '\n')
                            elif label in PHYSICAL_LABELS:
                                result = validate_physical(json.loads(output), held=label == 'relay-physical', relay_only=args.physical_relay_only)
                            elif label == 'recording-asymmetric':
                                result = validate_asymmetric(json.loads(output), recording_engine, pair=pair)
                                validate_rendering(result, args.render_profile)
                                controls = check_asymmetric_controls(result, recording_engine, pair=pair)
                                (args.output / f'{version}-{label}-control.json').write_text(json.dumps(controls) + '\n')
                            elif label == 'recording-pressure':
                                result = validate_pressure(json.loads(output), recording_engine)
                            elif label in ('corrupt', 'default'):
                                result = validate_restore_control(json.loads(output), label)
                            else:
                                result = validate_browser(json.loads(output), faults, mixed=label.startswith('mixed'),
                                                          default_budgets=label == 'mixed-default',
                                                          physical_close=label in ('mixed-close', 'mixed-restore'), expected_engine=recording_engine,
                                                          restore_pair=label == 'mixed-restore', plan_replacement=args.plan_replacement or '')
                                if result['browser'] != '/'.join(pair):
                                    raise ValueError('browser witness pair differs from the requested browsers')
                                if args.performance:
                                    result['performance_summary'] = summarize_performance(result)
                        phase_timings = result.get('phase_timings')
                        measured_room_us = None
                        if label != 'mixed-disabled':
                            expected_rooms = 3 if label == 'ice-failure' else room_count(label)
                            browser_us, measured_room_us = browser_walls(phase_timings, expected_rooms)
                            if browser_us > elapsed_us(started):
                                raise ValueError('browser phases exceed the child label wall')
                        label_wall_us = elapsed_us(started)
                        outcome = result['ice_verdict']['qualification'] if label == 'ice-failure' else 'passed'
                        with PRINT_LOCK:
                            print(f'{version} {label} {outcome} in {label_wall_us / 1_000_000:.0f}s', file=sys.stderr, flush=True)
                        control = label if label in ('corrupt', 'default', 'mixed-disabled', 'peer-drop-corrupt',
                                                      'peer-drop-room-continue', 'peer-drop-process-missing') else None
                        return {'engine': actual, 'faults': faults, 'control': control,
                                'command': browser_command, 'result': result, 'label_wall_us': label_wall_us,
                                'summed_room_us': measured_room_us}

                    # Chromium pairs overlap labels while their live pages stay within one
                    # eight-player room's budget; headed Firefox pairs keep the serial run
                    # their shared display placement pins.
                    wave_started = time.monotonic_ns()
                    results = {'ice-failure': run_label('ice-failure', None)} if args.ice_failure else run_wave(labels, pair == ('chromium', 'chromium'), run_label)
                    timing = summarize(elapsed_us(wave_started), ((row['label_wall_us'], row['summed_room_us']) for row in results.values()))
                    timing['unmeasured_room_labels'] = [label for label, row in results.items() if row['summed_room_us'] is None]
                    for label in labels:
                        records.append(results[label])
                    if inventory(executed) != frozen or inventory({'export': export}) != export_before:
                        raise ValueError('executed Web sources changed')
                    executed_records.append({'engine': actual, 'source_inventory': frozen, 'export_inventory': export_before,
                                             'presentation': presentation, 'export_preparation_us': export_us, 'label_waves': timing})
                server.verify_live()
                server_events = list(server.events)
    if 'webkit' in pair:
        validate_webkit_gtk_inputs(sources['webkit_executable'], webkit_inputs)
    if native_inventory(sources) != before or source_inventory(args.server_source) != server_before:
        raise ValueError('source or tool inventory changed during execution')
    report = {'passed': True, 'sdk_revision': sdk_pin['revision'], 'server_revision': server_pin['revision'],
              'browser_pair': list(pair), 'render_profile': args.render_profile, 'labels': [] if args.online_example else labels,
              'plan_replacement': args.plan_replacement, 'physical_relay_only': args.physical_relay_only,
              'plan_replacement_qualified': bool(args.plan_replacement and set(versions) == {pins['godot']['minimum'], pins['godot']['current_stable']}),
              'input_inventory': before,
              'template_artifacts': template_artifacts, 'server_source_inventory': server_before, 'executed': executed_records,
              'server_config': config, 'server_events': server_events, 'records': records,
              'log_sha256': {name: digest(args.output / name) for name in owned_logs if (args.output / name).exists()},
              'limits': 'Real release Web exports in two independent selected browser processes. '
                        'The Chromium–Firefox and WebKit pairs use a local STUN-only listener. '
                        'Ordinary labels use 2/4/8 peers, 40 submitted frames and 38 corrected canonical prefixes per peer. '
                        'Repeated polling and late-message checks run in the clean two-peer Chromium/Chromium room. '
                        'The default clean room uses a public late join to change the server WebRTC generation. '
                        'The optional plan-replacement profile instead feeds staged copies of the original plan through the browser socket listener. '
                        'The original SDK sockets remain signed in. The old channel clears its Godot handler before close and both adapters require a restart. '
                        'Recording-pressure uses two peers and 257 original frames across queue reuse with repeated synthetic direct/socket buffer refusal, '
                        'post-wrap exact-byte relay retries, real addressed server receipts and decoded original final-state recordings. '
                        'Ordinary peer-drop labels use three peers: one stops protocol service after seven inputs, while two certify a frozen sample '
                        'over real WebRTC and continue to 40 inputs with 38 independent canonical prefix checks. Ordinary drop labels retain ICE. '
                        'The peer-drop-close label stops one endpoint and closes every constructed RTC connection and channel before survivors agree, '
                        'then unavailable routes use the bounded relay fallback. Signaling membership remains frozen. '
                        'The peer-drop-answer label loses the first inventory answer at the real channel send boundary and requires an exact-byte retry. '
                        'The peer-drop-missing label withholds the departing page original input frames four through six on one direct link; '
                        'the complete survivor transfers the missing rows into the recipient, and its first retained-history chunk is '
                        'withheld on its own real link so the donor resends chunk zero before certification. '
                        'The peer-drop-donor-process label closes the selected donor context while its original packet waits at the recipient. '
                        'SignalFish reports the donor departure, the adapter refuses the held packet after the restart fence, '
                        'and the recipient keeps its pending operation and confirmed replay. The matched delivery installs the held bytes. '
                        'The peer-drop-missing-lost label withholds every retained-history chunk on the donor real link; the barrier '
                        'expires, both survivors terminate without a freeze or a local continuation, the recipient never installs the '
                        'interval, each survivor compares its pre-cut confirmed prefix with reconstructed original inputs, and a post-terminal step must not advance the frame. '
                        'The peer-drop-commit label withholds the coordinator first COMMIT and the follower first committed report '
                        'at their channel send boundaries. Both later exact-byte retries, coordinator receipt of the acknowledgement '
                        'and canonical continuation are required. '
                        'The peer-drop-second label departs a second page after twelve inputs; the single survivor freezes that slot '
                        'on its own confirmed frontier, then continues to 40 inputs with 38 canonical prefix checks. '
                        'The serial boundary labels stop the second page after the first acknowledgement before turn 8 or after '
                        'confirming turn 39. The last survivor captures 42 canonical boundaries and the finalized second freeze byte. '
                        'The peer-drop-overlap label certifies the first departure in a fixed four-player room. Its coordinator withholds '
                        'COMMIT to one follower, and another closes its endpoint before dispatching the transmitted COMMIT. Both remaining '
                        'survivors end for participant loss. Only the coordinator retains the certified freeze. '
                        'The peer-drop-rollback label makes both survivors predict frame seven before the departing page submits it, '
                        'so a real pending correction is captured before the freeze at the agreed cut of seven, applies the certified '
                        'frozen value after commit, and continues with 38 canonical prefix checks. A lost held packet or a cut-six '
                        'record is rejected. '
                        'The peer-drop-relay label closes every endpoint RTC path before agreement, requires addressed relay certificate/commit bytes, '
                        'and preserves original canonical history during relay continuation. '
                        'The peer-drop-foreign label has the non-coordinating survivor publish a well-formed prepare for the real departed '
                        'target; the coordinator receives it, refuses it because only the lowest surviving slot may propose, keeps its own '
                        'agreed cut and value, and continues with 38 canonical prefix checks. '
                        'The peer-drop-room label has one page leave the live room after seven inputs; both survivors observe player_left, '
                        'latch restart_required, keep the frozen roster and departed slot, publish no drop and submit no further input. '
                        'The peer-drop-room-continue control steps a survivor after the fence and must fail validation with '
                        'peer_drop_room_continued. '
                        'The peer-drop-process label closes the departing page browser context after seven inputs instead of calling '
                        'leave_room; the server announces the closed socket, exactly one player_left names the departure and both '
                        'survivors latch the same fence while the departing page publishes no row. The Node harness reads the '
                        'departing identity and verifies the page is still holding a healthy, authenticated room connection before '
                        'the close. The witness closes the browser context; a killed OS process is not separately driven. The '
                        'server-notice window is bounded by the witness fence wait: the '
                        'local server notices a closed socket in milliseconds, and the witness fails with peer_drop_room_fence after '
                        'ten seconds without an event. The peer-drop-process-missing control withholds the room event and must fail '
                        'both survivor fence waits with peer_drop_room_fence while the departing page fails its gate wait. '
                        'The peer-drop-room-after-drop label certifies a coordinated drop, continues to 40 inputs with 38 canonical '
                        'prefix checks, then leaves the room; the survivors record the committed cut and frozen value, the canonical '
                        'history and the terminal fence together. The peer-drop-room-before-drop control delivers the room event while '
                        'the barrier is pending; both survivors fence with the pre-drop canonical history unchanged, no certified '
                        'value and exactly one pending publication. The control parks the barrier after its pending event, so '
                        'the pre-commit ordering is deterministic; it proves the pending fence, not a live commit race. '
                        'Post-drop simulation corruption must fail the canonical gate. No complete pinned barrier parity claim. '
                        'The clean two-peer room holds one original RTC input, matches its single admission across three live polls and repeats SDK '
                        'and adapter polls after physical teardown with a synthetic callback carrying already-admitted bytes. '
                        'All successful browser data channels and peer connections close at teardown. Snapshot restore corruption fails '
                        'at the gameplay canonical prefix comparison. Mixed runs exercise actual relay bytes and direct restoration under '
                        'synthetic single-link send pressure, with default and selected work budgets and correlated overlapping input bytes. '
                        'The mixed-close label closes a real unreliable channel at frame four and keeps the affected pair on relay through final confirmation. '
                        'The mixed-restore label verifies original input over relay during the outage and on fresh reciprocal direct channels after replacement. '
                        'Healthy links remain direct in both labels. '
                        'Disabled fallback fails the gameplay watchdog. Injected send drops, delays, and buffer pressure apply to their named labels. '
                        'The matrix does not cover WAN/NAT/TURN, native WebRTC, unselected browsers, in-place ICE restart or same-roster generation replacement.'}
    if set(PHYSICAL_LABELS).issubset(labels):
        report['limits'] += (' The paired physical labels measure fixture-owned local TCP holds and healthy controls in the selected Chromium rooms. '
                             'The held runs track physical socket queues and relay ownership, including a separate sender hold with exact-byte retry. '
                             'Longer congestion on external networks remains unmeasured.')
    if 'webkit' in pair:
        report['webkit_runtime'] = {'registry_revision': pins['browser']['webkit_revision'], 'playwright_version': browser_versions['webkit'],
                                    'gtk_version': gtk_version, 'gtk_runtime_sha256': gtk_fingerprint}
        report['limits'] += (' The WebKit runtime digest binds the launch wrapper and installed GTK files to the published bundle. '
                             'The receipt stores the selected revision and native version.')
    if args.online_example:
        report['limits'] = ('Clean runtime installation without repository cache, fresh engine user directories, missing-SDK guidance '
                            'and offline canonical replay, then optional SDK installation and the documented production-scene export. '
                            'The two-seat matches run the shipped online scene in independent Chromium processes on each selected engine; '
                            'physical keyboard movement, sender-owned original input histories, corrected canonical prefixes, '
                            'actual rollback, suspension/expiry and pre-Leave RTC/WebSocket closure. Both signaling socket pairs '
                            'are cut during gameplay. The owned server then exits with SIGKILL and restarts on the same endpoint; '
                            'a fifth room establishes a new identity and corrected gameplay after delayed old-room inputs. '
                            'Separate rooms exercise controlled routing changes and a server-issued relay-to-mesh promotion. '
                            'A four-seat room drops one direction at the open-channel callback and verifies the corrected frame over relay. '
                            'Local ICE and injected input delivery delay/send pressure; no WAN/NAT/TURN, other browser, transparent reconnect '
                            'or ICE restoration claim.')
    if args.ice_failure:
        report['passed'] = all(record['result']['ice_verdict']['passed'] for record in records)
        report['turn_protocol'] = ice_turn_protocol
        report['limits'] = ('Three independent two-player rooms use the same fixture-owned TURN listener. '
                            'The cut room stops the TURN process during a pending correction. '
                            'Qualification requires ICE failure, lost readiness, and adapter refusal before session expiry on both links. '
                            'Local TURN is outside the SignalFish game-data route.')
        report['qualification'] = ice_qualification([boundary for record in records for boundary in record['result']['ice_verdict']['boundaries']])
    if args.relay_reconnect:
        report['limits'] = ('Two-, four- and eight-seat relay rooms in exported Chromium. One socket is interrupted, the same SignalFish seat reconnects, '
                            'and an explicitly started fresh room continues after the original old relay delivery is fed to its SDK. '
                            'Physical socket loss and browser-local replay of a captured delivery.')
    if args.online_replans:
        report['limits'] = ('A two-seat Chromium room consumes controlled relay plan deliveries around the actual server mesh plan. '
                            'The stock codec, signaling routes, binary relay, WebRTC channels and rollback sessions run normally. '
                            'The pinned server retains its original mesh plan throughout.')
    if args.online_wide_mesh:
        report['limits'] = ('Four- and eight-seat Chromium rooms use the shipped GDScript WebRTC scene. A physical unreliable channel closes. '
                            'The selected pair uses binary relay while its replacement signaling waits, then returns to direct play. '
                            'A separate four-seat room drops one direction at the open channel listener before replacing the channel. '
                            'That room then leaves and joins a second room on the same pages; the second baseline relay capture must be empty. '
                            'Healthy links carry fresh input directly through the cut. Queue samples cover SDK poll and scene tick boundaries.')
    if args.online_mixed_browser:
        report['limits'] = ('Headless Chromium and headed Firefox use the shipped GDScript scene in a two-seat room. '
                            'The original channel closes during prediction. Private relay repairs the missing input before '
                            'replacement channels extend canonical confirmation on the original match. Local STUN supplies ICE discovery.')
    if args.online_wide_mixed_browser:
        report['limits'] = ('Alternating pinned Chromium and Firefox seats play fresh four- and eight-seat rooms with local STUN. '
                            'Independent rooms close one unreliable channel during prediction for each receiver browser. '
                            'The accepted private SignalFish carrier supplies the original correction while unaffected channels keep moving. '
                            'Both endpoints resume direct play on replacement channels. Same-size healthy rooms retain all original channels. '
                            'Two four-seat rooms pause Chromium service with all original channels open. The affected links use relay '
                            'until a fresh direct round trip, with a one-way silent link staying on relay in the control room.')
        if args.wide_mixed_suspension_only:
            report['limits'] = ('Alternating pinned Chromium and Firefox seats play a healthy four-seat room and two four-seat suspension rooms. '
                                'Each suspension pauses Chromium with the original channels open. Affected links use relay until fresh direct round trips. '
                                'The control room keeps one direction silent and that link stays on relay.')
    if args.online_replay_interruption:
        report['limits'] = ('Two shipped online Chromium rooms hold original direct inputs while Finish replay waits. '
                            'One delivers the held inputs. One cuts the recorder signaling socket and downloads the unchanged confirmed prefix.')
    if args.online_turn_mesh:
        report['limits'] = ('Three playable four-seat Chromium rooms select the fixture-owned UDP TURN route for one pair. '
                            'The affected pair uses the existing addressed SignalFish fallback after TURN process loss. '
                            'The controls retain the route or disable the receive watch. '
                            'The case qualifies local UDP loss through relay recovery. ICE failure events and restart have separate witnesses.')
    if args.online_promotion:
        report['limits'] = ('Two-seat Chromium rooms exercise an incompatible-seat refusal and a server-issued mesh promotion. '
                            'The successful room finalizes with a temporary relay-only seat before freezing the Godot gameplay roster. '
                            'A held signaling window verifies relay gameplay before the unchanged match begins direct play.')
    receipt.write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps({'passed': report['passed'], 'results': str(receipt), 'engines': versions, 'runs': len(records)}))
    if not report['passed']:
        sys.exit(1)

if __name__ == '__main__':
    main()
