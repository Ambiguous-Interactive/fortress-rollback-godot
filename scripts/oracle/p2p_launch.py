#!/usr/bin/env python3
"""Run actual upstream P2P mesh and shipped Godot byte sessions, twice each."""
from copy import deepcopy
import hashlib
import json
from functools import partial
import os
from pathlib import Path
import subprocess
import sys
from time import monotonic_ns

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'reference'))
from fetch import ROOT, CACHE, digest, load_manifest, sources
from receipt_arguments import OwnedReceiptParser, preview_arguments
from run import setup_rust, rust_environment
from launch import executable_fingerprint, execute, git_identity, qualify_cases, require_unchanged
from engine_path import resolve_engine
from p2p_contract import validate, validate_scenario, compare, REVISION
from p2p_controls import process_controls
import p2p_lifecycle_corpus
import p2p_lifecycle
import p2p_lifecycle_controls
import p2p_mixed
import p2p_mutation_controls
import p2p_partition_wrap
import p2p_flight_bound
import p2p_fleet
import p2p_wide_pressure
import p2p_recovery
import p2p_capacity
import p2p_prediction
import p2p_artifact
from p2p_artifact import parse_godot
import p2p_topology_controls
import p2p_value_controls
import p2p_wrap
import p2p_schedule
from source_build import prepare_source_build, source_build_environment, upstream_inventory
from source_wire import decode_trace


def source(binary, scenario, *, source_revision=REVISION):
    result = subprocess.run([str(binary)], input=json.dumps(scenario), capture_output=True, encoding='utf-8', timeout=30, env=rust_environment())
    if result.returncode or result.stderr.strip():
        raise ValueError('corpus source process failed: ' + result.stderr[:200])
    value = decode_trace(result.stdout); validate(value, scenario, True, source_revision=source_revision)
    return value


FIXTURES = ROOT / 'scripts/oracle/fixtures/wrap_flood'
PRESSURE_TIMING = 'pressure-timing.json'


def wrap_fixture(name):
    """Load one committed wrap-flood fixture, failing closed on digest or profile drift.

    The corpus was built by p2p_wrap.build() against the pinned oracle and verified
    byte-identical on both pinned engines; the committed schedules keep the launcher
    off the builder's quadratic replays so the qualification wave fits the merge
    queue's check-response timeout. Every launch-time gate still runs against the
    current binary: validate, compare, evidence, controls and raw compression.
    """
    path = FIXTURES / (name + '.json')
    manifest = json.loads((FIXTURES / 'MANIFEST.json').read_text(encoding='utf-8'))
    scenario = json.loads(path.read_text(encoding='utf-8'))
    if manifest.get('format') != 1 or name + '.json' not in manifest.get('fixtures', {}):
        raise ValueError('wrap fixture manifest entry: ' + name)
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    if digest != manifest['fixtures'][name + '.json']:
        raise ValueError('wrap fixture digest drift: ' + name + '; regenerate the fixtures')
    validate_scenario(scenario)
    if (scenario['players'] != p2p_wrap.PROFILES[name][0] or scenario.get('queue_capacity', 128) != p2p_wrap.PROFILES[name][1]
            or scenario['max_prediction'] != p2p_wrap.PROFILES[name][3]
            or scenario.get('delays') != p2p_wrap.PROFILES[name][4]
            or scenario.get('layout') != p2p_wrap.PROFILES[name][5]
            or scenario.get('input_width', 4) != (p2p_wrap.PROFILES[name][6] or 4)):
        raise ValueError('wrap fixture profile drift: ' + name)
    return scenario


def minimized(scenario):
    """Validate one pinned minimized regression schedule before it joins the corpus."""
    validate_scenario(scenario)
    return scenario


def case_builders(binary, observe=source):
    """The committed schedule corpus as an ordered name -> zero-arg builder table.

    One table owns both the launcher's executed case set and the published
    profile report's inventory (scripts/oracle/profile_report.py), so the two
    cannot drift: the launcher builds from these builders and the report lists
    exactly these names in exactly this order.
    """
    builders = {}
    for players in range(2, 9):
        for delay in (0, 2):
            builders[f'mesh_{players}_delay_{delay}'] = partial(build_case, binary, players, delay, 'ordinary', observe=observe)
    for name, (players, window, delay) in p2p_prediction.LOW_PROFILES.items():
        # This healthy profile needs withheld remote inputs to exercise the prediction cap.
        if (players, window, delay) == (2, 1, 2):
            builders[name] = partial(build_case, binary, players, delay, 'stall', window=window, opening_steps=4, rounds=10, observe=observe)
        else:
            builders[name] = partial(build_case, binary, players, delay, 'ordinary', window=window, rounds=10, observe=observe)
    builders[p2p_prediction.WINDOW_ONE_RECOVERY] = p2p_prediction.window_one_scenario
    for players in (2, 4, 8):
        for mode in ('loss', 'reorder', 'stall', 'retry'):
            builder = partial(build_case, binary, players, 0, mode, observe=observe)
            builders[f'mesh_{players}_{mode}'] = p2p_prediction.StallCase(4, builder) if players == 2 and mode == 'stall' else builder
    for window in (2, 3, 5, 6, 7):
        builder = partial(build_case, binary, 2, 0, 'stall', window=window, opening_steps=max(6, window + 2), observe=observe)
        builders[f'mesh_2_window_{window}_stall'] = p2p_prediction.StallCase(window, builder)
    # Exercise ordinary delivery and the cap at the default production window.
    for players in (2, 4, 8):
        builders[f'mesh_{players}_window_8'] = partial(build_case, binary, players, 0, 'ordinary', window=8, observe=observe)
    # Eight admissions, two blocked attempts, then enough receipt turns to confirm the whole speculative prefix.
    builders['mesh_2_window_8_stall'] = p2p_prediction.StallCase(
        8, partial(build_case, binary, 2, 0, 'stall', window=8, opening_steps=10, rounds=7, observe=observe))
    for window, width in p2p_prediction.LONG_PROFILES:
        suffix = '' if width == 4 else f'_width_{width}'
        # Bound each undrained decoded flight to 1024 bytes for the wider rows.
        flight_batch = min(128, 1024 // width)
        builders[f'mesh_2_window_{window}{suffix}_stall'] = p2p_prediction.StallCase(
            window, partial(build_case, binary, 2, 0, 'stall', window=window, width=width, capacity=2 * window + 2,
                         opening_steps=window + 2, rounds=2, catch_up_steps=window - 3, flight_batch=flight_batch,
                         lifecycle={'quality_us': 100000000, 'keepalive_us': 100000000, 'notify_us': 5000000,
                                    'timeout_us': 10000000, 'checksum_interval': 0, 'divergent_peer': -1}, observe=observe), width=width)
    # Explicit multi-local endpoint layouts: couch co-op machines owning several local slots.
    for name, (layout, mode) in LAYOUT_CASES.items():
        builders[name] = partial(build_layout_case, binary, layout, mode, observe=observe)
    # Per-machine construction delays: heterogeneous starting schedules under one shared pin.
    for name, (players, delays, mode) in DELAY_PROFILES.items():
        builders[name] = partial(build_case, binary, players, 0, mode, delays=delays, observe=observe)
    builders['mesh_4_couch_delays_2_0'] = partial(build_layout_case, binary, [2, 2], 'ordinary', delays=[2, 0], observe=observe)
    # The profile-plus-raise differential and its pinned minimized regression schedule.
    builders['mesh_2_delays_2_0_raise'] = partial(build_case, binary, 2, 0, 'delay_profile_raise', delays=[2, 0], observe=observe)
    for name, scenario in MINIMIZED_PROFILES.items():
        builders[name] = partial(minimized, scenario)
    # Non-default input widths: the minimum width, wide 32-byte rows under a loss fault,
    # and the combined maximum profile (window eight, width 32, eight peers).
    for name, (players, mode, window, width) in WIDTH_CASES.items():
        builders[name] = partial(build_case, binary, players, 0, mode, window=window, width=width, observe=observe)
    for name, (players, delay, mode) in DELAY_CASES.items():
        builders[name] = partial(build_case, binary, players, delay, mode, observe=observe)
    builders[p2p_recovery.NAME] = partial(p2p_recovery.build, binary, observe)
    builders[p2p_capacity.NAME] = partial(p2p_capacity.build, binary, observe)
    for name in p2p_mixed.PROFILES:
        builders[name] = partial(p2p_mixed.build, name, binary, observe)
    return builders


def case_names():
    """The launcher's committed case inventory without building any schedule."""
    return list(case_builders(None))


LONG_MESH_CASES = ('mesh_8_mixed_fault_wrap', p2p_mixed.WIDE_CASE)


def mesh_partition(part):
    names = case_names()
    if part == 'main':
        return [name for name in names if name not in LONG_MESH_CASES]
    if part == 'long':
        return [name for name in names if name in LONG_MESH_CASES]
    return names


# Lane 2 also runs the lifecycle corpus. The measured wrap cases leave room
# beside replay in lane 3 and the shorter launchers in lane 4.
WRAP_PARTITIONS = (
    ('mesh_8_wrap_flood', 'mesh_3_wrap_flood_delays_2_1_0', 'mesh_4_wrap_flood_couch_3x1'),
    ('mesh_7_wrap_flood', 'mesh_2_wrap_flood'),
    ('mesh_6_wrap_flood', 'mesh_4_wrap_flood_width_32', 'mesh_4_wrap_flood', 'mesh_4_wrap_flood_delays_2_0',
     'mesh_3_wrap_flood', 'mesh_4_wrap_flood_capacity_9'),
    ('mesh_5_wrap_flood', 'mesh_8_wrap_flood_32', 'mesh_4_wrap_flood_window_8', 'mesh_4_wrap_flood_width_1',
     'mesh_4_wrap_flood_split_2x1x1', 'mesh_4_wrap_flood_couch_2x2'),
)


def wrap_partition(part):
    return p2p_wrap.NAMES if part is None else WRAP_PARTITIONS[part - 1]


def corpus(binary, selected=None, wrap_only=False, wrap_part=None, *, group=None, hints=None, source_revision=REVISION):
    """Schedules derive only from actual sent packet inventories, never request traces."""
    cases = {}
    if wrap_only:
        for name in wrap_partition(wrap_part):
            if selected is None or selected == name:
                cases[name] = wrap_fixture(name)
        return cases
    if hints is None:
        hints = p2p_schedule.schedule_hints()
    names = [] if group == 'lifecycle' else mesh_partition(group)
    if group in (None, 'lifecycle'):
        names.extend(p2p_lifecycle_corpus.NAMES)
    for name in names:
        if selected is not None and selected != name:
            continue
        observe = p2p_schedule.builder_observer(binary, hints.get(name), partial(source, source_revision=source_revision))
        if name in p2p_lifecycle_corpus.NAMES:
            cases[name] = p2p_lifecycle_corpus.build(binary, observe, name)
        else:
            cases[name] = case_builders(binary, observe)[name]()
    if selected in p2p_wrap.NAMES:
        cases[selected] = wrap_fixture(selected)
    return cases


# Runtime set_input_delay after each listed (frame, peer) step: raises, repeats, refused decreases and too-large values.
DELAY_CASES = {'mesh_2_delay_change_loss': (2, 0, 'delay_loss'), 'mesh_4_delay_change_rapid': (4, 2, 'delay_rapid'),
               'mesh_3_delay_change_stall': (3, 0, 'delay_stall')}
DELAY_CHANGES = {
    'delay_loss': {(0, 1): [1], (1, 0): [2], (2, 1): [1, 3], (3, 0): [1, 500, 2, 3], (4, 1): [4, 0]},
    # Raises start after frame zero's flight is acknowledged: upstream drops a resend that starts at a nonzero initial delay (see docs).
    'delay_rapid': {**{(1, peer): [3] for peer in range(4)}, (2, 1): [4, 5, 6], (3, 2): [59, 58], (4, 3): [4, 4, 1000], (5, 0): [5]},
    'delay_stall': {(1, 1): [2], (2, 2): [1, 2]},
    # The profile-plus-raise shape: peer 1 raises after its frame-one step, following the
    # frame-zero deliveries, so the confirmed-frontier fold's raise stamping is compared
    # while a remote slot's received evidence already precedes the raise (#373).
    'delay_profile_raise': {(1, 1): [1]},
}

# Multi-local endpoint layouts: (machine sizes, mode). The couch mesh holds the shared-address
# row shape, the split holds three machines, and the fault modes hold loss recovery and a
# prediction-window stall released through reversed withheld flights under one layout.
LAYOUT_CASES = {'mesh_4_couch_2x2': ([2, 2], 'ordinary'), 'mesh_6_split_2x2x2': ([2, 2, 2], 'ordinary'),
                'mesh_4_couch_loss': ([2, 2], 'loss'), 'mesh_4_couch_stall': ([2, 2], 'stall')}

# Per-machine construction delay profiles: (players, per-machine delays, mode). The minimum
# mesh splits the band's extremes; the three-player loss case holds every compared value under
# a frame-zero fault; the four-player profile interleaves the extremes across the full mesh.
DELAY_PROFILES = {'mesh_2_delays_2_0': (2, [2, 0], 'ordinary'), 'mesh_3_delays_2_1_0_loss': (3, [2, 1, 0], 'loss'),
                  'mesh_4_delays_2_0_2_0': (4, [2, 0, 2, 0], 'ordinary')}
# The profile-plus-raise corpus case restores the reviewed #373 divergence as compared
# coverage: after peer 1 raises following its first confirmed row, upstream's confirmed
# frontier counts the raise-stamped local slot while skipping the un-acknowledged remote
# slot's unqualified receipt, and production must re-derive its mesh confirmation limit
# the same way. The shrinker's pinned minimized schedule stays a separate regression case
# with its provenance (session185 shrink report, outcome "reproduced").
MINIMIZED_PROFILES = {'mesh_2_delays_2_0_raise_min': {
    'format': 1, 'players': 2, 'input_delay': 0, 'max_prediction': 4, 'delays': [2, 0],
    'operations': [
        {'kind': 'step', 'peer': 0, 'now_us': 1, 'bytes': '11000000'},
        {'kind': 'deliver', 'now_us': 3, 'packet': 0},
        {'kind': 'step', 'peer': 1, 'now_us': 8, 'bytes': '44000000'},
        {'kind': 'delay', 'peer': 1, 'delay': 1},
    ]}}

# Non-default input widths: (players, mode, window, width). The minimum-width cases hold the
# smallest supported row and a loss fault under it; the wide case carries 32-byte rows; the
# combined case uses the default prediction window at the wide width and full mesh size.
WIDTH_CASES = {'mesh_2_width_1': (2, 'ordinary', 4, 1), 'mesh_4_width_1_loss': (4, 'loss', 4, 1),
               'mesh_4_width_32': (4, 'ordinary', 4, 32), 'mesh_8_width_32_window_8': (8, 'ordinary', 8, 32)}


def build_layout_case(binary, layout, mode, delays=None, *, observe=source):
    """Schedules where machines own several local slots: step ops address one slot, and a
    machine's advance happens on the op that completes its row. The stall case withholds the
    couch machine's flights so the solo machine runs its prediction window out through the
    pinned engine's silent stall, then releases everything reversed for the deep rollback
    recovery; the loss case drops round-zero packets and recovers them through later batch
    flights."""
    players = sum(layout)
    scenario = {'format': 1, 'players': players, 'input_delay': 0, 'max_prediction': 4,
                'layout': list(layout), 'operations': []}
    if delays is not None:
        scenario['delays'] = list(delays)
    now = 0; delivered = set(); withheld = []; latest = None
    machines = []
    start = 0
    for size in layout:
        machines.append(list(range(start, start + size))); start += size
    owner = [machine for machine, slots in enumerate(machines) for _ in slots]
    def append(kind, refresh=True, **kwargs):
        nonlocal now, latest
        now += 1; scenario['operations'].append(dict(kind=kind, now_us=now, **kwargs))
        if refresh:
            latest = observe(binary, scenario)
    def step(slot):
        frame = next((r['frame_after'] for r in reversed(latest['records']) if r['peer'] == owner[slot]), 0) if latest else 0
        append('step', peer=slot, bytes=((frame + 1) * (slot + 1) * 17).to_bytes(4, 'little').hex())
    def deliver_new(lose=False, keep=False):
        nonlocal latest
        while True:
            pending = [p for p in latest['packets'] if p['id'] not in delivered]
            if not pending:
                return
            for p in pending:
                delivered.add(p['id'])
                if lose and p['id'] % 3 == 1:
                    continue
                if keep and p['from'] == 0:
                    withheld.append(p['id'])
                    continue
                append('deliver', refresh=False, packet=p['id'])
            latest = observe(binary, scenario)
    for frame in range(6):
        # Stall rounds four and five step only the starved machine, so both machines hold
        # four predicted frames before the release and converge again through the recovery.
        stepping = machines if frame < 4 or mode != 'stall' else machines[1:]
        for slots in stepping:
            for slot in slots:
                step(slot)
        deliver_new(lose=(mode == 'loss' and frame == 0), keep=mode == 'stall')
    if mode == 'stall':
        for p in reversed(withheld):
            append('deliver', refresh=False, packet=p)
            latest = observe(binary, scenario)
        for frame in range(2):
            for slots in machines:
                for slot in slots:
                    step(slot)
            deliver_new()
    for machine in range(len(machines)):
        append('poll', peer=machines[machine][0])
    validate_scenario(scenario)
    return scenario


def build_case(binary, players, delay, mode, window=4, width=4, delays=None, *, capacity=128, opening_steps=6, rounds=6,
               catch_up_steps=0, flight_batch=128, lifecycle=None, observe=source):
    scenario = {'format': 1, 'players': players, 'input_delay': delay, 'max_prediction': window, 'operations': []}
    if capacity != 128:
        scenario['queue_capacity'] = capacity
    if lifecycle is not None:
        scenario['lifecycle'] = lifecycle
    if width != 4:
        scenario['input_width'] = width
    if delays is not None:
        scenario['delays'] = list(delays)
    now = 0; delivered = set(); latest = None
    def append(kind, refresh=True, **kwargs):
        nonlocal now, latest
        now += 1; scenario['operations'].append(dict(kind=kind, now_us=now, **kwargs))
        if refresh:
            latest = observe(binary, scenario)
    def step(peer):
        frame = next((r['frame_after'] for r in reversed(latest['records']) if r['peer'] == peer), 0) if latest else 0
        head = ((frame + 1) * (peer + 1) * 17) % 256 ** width
        if width == 4:
            append('step', peer=peer, bytes=head.to_bytes(width, 'little').hex())
            return
        # Deterministic wide payloads: every byte varies with its position, the frame and
        # the peer and is kept nonzero, so the fold contribution lives in the tail bytes
        # too and an engine that ignores them cannot match the confirmed history.
        payload = bytes(((head >> (8 * (index % 4))) ^ (index * 37 + frame * 11 + peer * 5 + 1)) & 255 | 1
                        for index in range(width))
        append('step', peer=peer, bytes=payload.hex())
    def change(peer, delay):
        nonlocal latest
        scenario['operations'].append({'kind': 'delay', 'peer': peer, 'delay': delay}); latest = observe(binary, scenario)
    def flush(reverse=False, lose=False):
        nonlocal latest
        while True:
            pending = [p for p in latest['packets'] if p['id'] not in delivered]
            if not pending:
                return
            if reverse:
                pending.reverse()
            for p in pending:
                delivered.add(p['id'])
                if lose and (p['id'] % 3 == 1 if mode == 'delay_loss' else p['id'] < players * (players - 1) + 1):
                    continue
                append('deliver', refresh=False, packet=p['id'])
            latest = observe(binary, scenario)
    if mode in {'stall', 'delay_stall'}:
        for ordinal in range(opening_steps):
            step(0)
            # Drain outbound samples before the pending flight reaches a row or compressed byte limit.
            # The other peer still withholds all actual input until after both blocked attempts.
            if (ordinal + 1) % flight_batch == 0:
                flush()
            if mode == 'delay_stall' and latest['records'][-1]['frame_before'] == latest['records'][-1]['frame_after']:
                change(0, 2)
        for peer in range(1, players):
            step(peer)
        flush(reverse=True)
    if mode == 'retry':
        for peer in range(players):
            step(peer)
        # Drop the entire first input flight. Exact interval stays silent;
        # interval+1 retries. Then drop the first ACK flight and retry again.
        delivered.update(p['id'] for p in latest['packets'])
        now = 199999; append('poll', peer=0); append('poll', peer=0)
        for p in list(latest['packets']):
            if p['id'] not in delivered:
                delivered.add(p['id']); append('deliver', packet=p['id'])
        delivered.update(p['id'] for p in latest['packets'])
        now = 400000; append('poll', peer=0); append('poll', peer=0)
        flush()
    for frame in range(rounds):
        for peer in range(players):
            step(peer)
            for delay in DELAY_CHANGES.get(mode, {}).get((frame, peer), []):
                change(peer, delay)
        if mode in {'reorder', 'delay_rapid'} and frame == 1:
            initial = [p['id'] for p in latest['packets'] if p['semantic']['kind'] == 'input']
            flush(reverse=True)
            append('deliver', packet=initial[0])
        else:
            flush(lose=(mode == 'loss' and frame == 0) or (mode == 'delay_loss' and frame < 4))
    if catch_up_steps:
        # Keep the first peer at its resumed frontier while the late peer catches up.
        # One final step repairs the accumulated deliveries in order.
        for ordinal in range(catch_up_steps):
            step(1)
            if (ordinal + 1) % flight_batch == 0:
                flush()
        flush()
        step(0)
        flush()
    for peer in range(players):
        append('poll', peer=peer)
    validate_scenario(scenario)
    return scenario


def negative_controls(actual, expected, scenario, *, source_revision=REVISION):
    if 'lifecycle' in scenario:
        return p2p_lifecycle_controls.controls(actual, expected, scenario, source_revision=source_revision)
    request_op = next(i for i, r in enumerate(actual['records']) if any(q['kind'] == 'advance' for q in r['requests']))
    request_index = next(i for i, q in enumerate(actual['records'][request_op]['requests']) if q['kind'] == 'advance')
    controls = {
        'incomplete': lambda x: x.update(complete=False),
        'partial': lambda x: x['records'].pop(),
        'bool_confirmed': lambda x: x['records'][request_op].update(confirmed_frame=True),
        'float_frame': lambda x: x['records'][request_op].update(frame_before=0.0),
        'event': lambda x: x['records'][request_op]['events'].append('Synchronized'),
        'confirmed': lambda x: x['records'][request_op].update(confirmed_frame=42),
        'callback': lambda x: x['records'][request_op]['requests'].pop(request_index),
        'embedded_bool': lambda x: x['scenario'].update(format=True),
        'packet_ack': lambda x: x['packets'][0]['semantic'].update(ack_frame=42),
    }
    if scenario['max_prediction'] > 0:
        # A layout scenario's first record can be a refused incomplete-row step with no requests.
        save_record = next(i for i, r in enumerate(actual['records']) if r['requests'] and r['requests'][0]['kind'] == 'save')
        controls['duplicate_initial_save'] = lambda x: x['records'][save_record]['requests'].insert(
            0, deepcopy(x['records'][save_record]['requests'][0]))
    stalled = next((i for i, record in enumerate(actual['records']) if record['error'] == 'PREDICTION_STALL'), None)
    if stalled is not None:
        controls['missing_stall_error'] = lambda x: x['records'][stalled].update(error=None)
    layout_packet = next((i for i, p in enumerate(actual['packets'])
                          if p['semantic']['kind'] == 'input' and len(p['semantic']['players']) > 1), None)
    if layout_packet is not None:
        # Multi-local row shape: dropping an owned slot or flipping a non-leading chunk must fail.
        def layout_players(x):
            x['packets'][layout_packet]['semantic']['players'].pop()
        def layout_row(x):
            row = x['packets'][layout_packet]['semantic']['frames'][0]
            x['packets'][layout_packet]['semantic']['frames'][0] = row[:8] + ('ff' if row[8:10] != 'ff' else '00') + row[10:]
        controls['layout_players'] = layout_players
        controls['layout_row'] = layout_row
    if scenario.get('input_width', 4) != 4:
        # Non-default input width: flipping a wide row's leading byte must fail the exact
        # packet comparison, so the observed wide rows are compared byte-exactly, not skipped.
        width_packet = next((i for i, p in enumerate(actual['packets']) if p['semantic']['kind'] == 'input'), None)
        if width_packet is not None:
            def width_row(x):
                row = x['packets'][width_packet]['semantic']['frames'][0]
                x['packets'][width_packet]['semantic']['frames'][0] = ('ff' if row[:2] != 'ff' else '00') + row[2:]
            def width_tail(x):
                # The row's final byte: the sample generation keeps every wide byte nonzero,
                # so flipping the tail must fail, proving the comparison reads past the head.
                row = x['packets'][width_packet]['semantic']['frames'][0]
                start = len(row) - 2
                x['packets'][width_packet]['semantic']['frames'][0] = row[:start] + ('ff' if row[start:] != 'ff' else '00')
            controls['width_row'] = width_row
            controls['width_tail'] = width_tail
    for name, mutate in controls.items():
        mutant = deepcopy(actual); mutate(mutant)
        try:
            compare(mutant, expected, scenario, source_revision=source_revision)
        except ValueError:
            pass
        else:
            raise ValueError('negative control survived: ' + name)
    names = list(controls)
    if 'delays' in scenario:
        # Per-machine delay profile: flipping machine 0's delay flips that machine's slots'
        # neutral-prefix expectation, so confirmed rows below the real start must fail.
        # Per-machine delay profile: flipping machine 0's start must reach the confirmed-prefix
        # band, so the flipped trace embeds the flipped scenario and validation must fail at
        # exactly the prefix diagnostic — not at an embedded-scenario mismatch, which would
        # satisfy the control without exercising the per-slot band at all.
        flipped = deepcopy(scenario)
        flipped['delays'][0] = 2 - flipped['delays'][0]
        validate_scenario(flipped)
        mutant = deepcopy(actual)
        mutant['scenario'] = flipped
        try:
            validate(mutant, flipped)
        except ValueError as disagreement:
            if 'submitted confirmed prefix' not in str(disagreement):
                raise ValueError('delay-profile control failed at the wrong boundary: ' + str(disagreement)) from disagreement
        else:
            raise ValueError('negative control survived: delays_profile')
        names.append('delays_profile')
    return names


def differential_failure(name, binary, engine, scenario, expected, failure, output, *, source_revision=REVISION):
    report = p2p_artifact.shrink(name, binary, engine, scenario, expected, str(failure), output, source_revision=source_revision)
    stats = report['statistics']
    raise ValueError(f'{name}: differential disagreement survives shrinking from {stats["original_operations"]} to '
        f'{stats["final_operations"]} operations; first divergence: {report["minimized_failure"]}; original failure: {failure}; '
        f'evidence in {output}')


def qualify_case(binary, engine, output, source_revision, seed, case):
    name, scenario = case
    submitted = output / (name + '-scenario.json'); submitted.write_text(json.dumps(scenario, indent=2) + '\n')
    expected = p2p_artifact.replay_source(binary, submitted, scenario, output, name, source_revision=source_revision)
    raw = output / (name + '-source.json')
    actuals = []
    for repeat in (1, 2):
        stdout, stderr = execute([str(engine), '--headless', '--path', str(ROOT), '--script',
            'res://tests/oracle/p2p_trace.gd', '--', '--scenario', str(submitted.resolve())], output / f'{name}-godot-{repeat}.log')
        try:
            actual = parse_godot(stdout, stderr)
        except ValueError as failure:
            # A rejected trace script is itself a Godot-side disagreement with the validated source run.
            differential_failure(name, binary, engine, scenario, expected, failure, output, source_revision=source_revision)
        try:
            compare(actual, expected, scenario, source_revision=source_revision)
        except ValueError as failure:
            differential_failure(name, binary, engine, scenario, expected, failure, output, source_revision=source_revision)
        actuals.append(actual)
    if actuals[0] != actuals[1]:
        raise ValueError('Godot repeat mismatch')
    path = output / (name + '-actual.json'); path.write_text(json.dumps(actuals[0], indent=2) + '\n')
    controls = negative_controls(actuals[0], expected, scenario, source_revision=source_revision)
    lifecycle_evidence = p2p_lifecycle.corpus_evidence(name, expected, controls) if 'lifecycle' in scenario else {}
    if name in p2p_partition_wrap.PROFILES:
        lifecycle_evidence = {'source': p2p_partition_wrap.evidence(name, expected, scenario),
                              'godot': p2p_partition_wrap.evidence(name, actuals[0], scenario),
                              'control_diagnostics': p2p_partition_wrap.controls(name, actuals[0], scenario)}
        controls.extend(lifecycle_evidence['control_diagnostics'])
    recovery_evidence = {}
    if name == p2p_recovery.NAME:
        recovery_evidence = {'source': p2p_recovery.evidence(expected, scenario), 'godot': p2p_recovery.evidence(actuals[0], scenario)}
        controls.extend(p2p_recovery.controls(actuals[0], scenario))
    if name in p2p_mixed.PROFILES:
        recovery_evidence = {'source': p2p_mixed.evidence(name, expected, scenario, seed=seed),
                             'godot': p2p_mixed.evidence(name, actuals[0], scenario, seed=seed)}
        controls.extend(p2p_mixed.controls(name, actuals[0], scenario, seed=seed))
    if name == p2p_mixed.WIDE_CASE:
        recovery_evidence['flight_bounds'] = p2p_flight_bound.qualify(binary, engine, ROOT, output, execute)
    prediction_evidence = {}
    builder = case_builders(None).get(name)
    if isinstance(builder, p2p_prediction.StallCase):
        prediction_evidence, prediction_controls = builder.qualify(actuals[0], expected, scenario)
        controls.extend(prediction_controls)
    if name in p2p_prediction.LOW_PROFILES:
        profile = p2p_prediction.LOW_PROFILES[name]
        prediction_evidence = {side: p2p_prediction.low_evidence(profile, trace, scenario, source=side == 'source')
                               for side, trace in [('source', expected), ('godot', actuals[0])]}
        p2p_prediction.low_confirmation_control(actuals[0], expected, scenario, source_revision=source_revision)
        controls.append('low_prediction_confirmed_frontier')
    if name == p2p_prediction.WINDOW_ONE_RECOVERY:
        prediction_evidence = {'source': p2p_prediction.window_one_evidence(expected, scenario, source=True),
                               'godot': p2p_prediction.window_one_evidence(actuals[0], scenario)}
        p2p_prediction.window_one_control(actuals[0], scenario)
        controls.append('window_one_early_forward_admission')
    capacity_evidence = {}
    if name == p2p_capacity.NAME:
        capacity_evidence = {'source': p2p_capacity.evidence(expected, scenario), 'godot': p2p_capacity.evidence(actuals[0], scenario)}
        controls.extend(p2p_capacity.controls(actuals[0], scenario))
    wrap_evidence = {}
    if name in p2p_wrap.NAMES:
        wrap_evidence = {'source': p2p_wrap.evidence(expected, scenario), 'godot': p2p_wrap.evidence(actuals[0], scenario)}
        controls.extend(p2p_wrap.controls(actuals[0], scenario))
    evidence = {'name': name, 'operations': len(scenario['operations']), 'packets': len(expected['packets']),
        'scenario_sha256': digest(submitted), 'source_sha256': digest(raw), 'actual_sha256': digest(path),
        'negative_controls': controls, 'lifecycle_evidence': lifecycle_evidence, 'recovery_evidence': recovery_evidence,
        'capacity_evidence': capacity_evidence, 'prediction_evidence': prediction_evidence,
        'wrap_evidence': wrap_evidence, 'fresh_process_repeat_equal': True}
    if seed is not None:
        evidence['generation'] = {'seed': seed, 'players': scenario['players']}
    if name == 'mesh_2_delays_2_0_raise':
        evidence['shrink_control'] = p2p_artifact.confirm_reduction(binary, engine, scenario, output, source_revision=source_revision)
        evidence['topology_control'] = p2p_topology_controls.qualify(binary, engine, output, source_revision=source_revision)
        evidence['value_control'] = p2p_value_controls.qualify(binary, engine, output, source_revision=source_revision)
        evidence['mutation_controls'] = p2p_mutation_controls.qualify(binary, engine, output, source_revision=source_revision)
        controls.append('confirmed_frontier_reduces_with_same_first_diagnostic')
    return evidence



def source_files():
    return [*(ROOT / 'addons/fortress_rollback/core').glob('*.gd'), *(ROOT / 'addons/fortress_rollback/protocol').glob('*.gd'),
        *(ROOT / 'tests/oracle').glob('*.gd'), *Path(__file__).parent.glob('*.py'), *FIXTURES.glob('*'),
        *p2p_schedule.HINTS.parent.glob(p2p_schedule.HINTS.name), ROOT / 'scripts/oracle/rust/src/bin/p2p.rs',
        ROOT / 'scripts/oracle/rust/Cargo.toml', ROOT / 'scripts/oracle/rust/Cargo.lock',
        ROOT / 'scripts/oracle/rust/src/bin/p2p_fleet.rs', *(ROOT / 'scripts/oracle/rust/src/bin/p2p_fleet').glob('*.rs'),
        p2p_fleet.FIXTURE, p2p_fleet.BANDWIDTH_FIXTURE, p2p_wide_pressure.FIXTURE,
        ROOT / 'scripts/oracle/rust/src/source_revision.rs', *(ROOT / 'scripts/oracle/rust/src/bin/p2p').glob('*.rs'), ROOT / 'docs/reference/pins.json',
        *(ROOT / 'scripts/reference').glob('*.py')]

def executable_identity(path):
    resolved = path.resolve(strict=True)
    fingerprint = executable_fingerprint(resolved)
    return {**fingerprint, 'path': str(resolved), 'mode': fingerprint['file'][-1] & 0o777}


def main(wrap_only=False):
    """Run the differential gates; wrap_only scopes the corpus to the committed
    wrap-flood fixtures for the wave's separate wrap launcher."""
    parser = OwnedReceiptParser(description=__doc__, receipt='receipt.json', companion_receipts=(PRESSURE_TIMING,))
    parser.add_argument('--godot', required=True, help='engine name on PATH or a path to it')
    parser.add_argument('--offline', action='store_true')
    parser.add_argument('--case-jobs', type=int, choices=(1, 2), default=1, help='number of independent case workers')
    group = parser.add_mutually_exclusive_group()
    group.add_argument('--case')
    if wrap_only:
        group.add_argument('--wrap-part', type=int, choices=range(1, 5))
        parser.add_argument('--include-lifecycle', action='store_true', help='also run all lifecycle schedules with the same verified oracle')
    else:
        group.add_argument('--fleet', action='store_true', help='run only the fixed upstream fleet schedule')
        group.add_argument('--wide-pressure', action='store_true', help='qualify one shaped link in the eight-peer 64-byte mesh')
        group.add_argument('--scenario', type=Path, help='replay one saved schedule on pinned Rust and Godot')
        group.add_argument('--seed', type=int, help='generate and run a rotating-loss schedule from an unsigned 64-bit seed')
        parser.add_argument('--players', type=int, choices=range(2, 9), help='player count for --seed')
        parser.add_argument('--expect-divergence', help='require this exact first diagnostic on both fresh runs')
        parser.add_argument('--confirmed-prefix-control', action='store_true', help='fail with evidence from the fixed gameplay mutation')
        parser.add_argument('--minimize', action='store_true', help='reduce a reproduced --expect-divergence')
        parser.add_argument('--minimize-topology', action='store_true', help='also try removing endpoints and local slots from a reproduced divergence')
        group.add_argument('--mesh-only', nargs='?', const='mesh', choices=('mesh', 'main', 'long'),
                           help='run the full ordinary mesh corpus or one hosted partition')
    output_name = 'p2p-oracle'
    if not wrap_only:
        preview = preview_arguments(sys.argv[1:], ('--fleet', '--wide-pressure'))
        if preview.wide_pressure is not None:
            output_name = 'p2p-wide-pressure'
        elif preview.fleet is not None:
            output_name = 'p2p-fleet'
    parser.add_argument('--output', type=Path, default=CACHE / 'results' / output_name)
    args = parser.parse_args()
    artifact = None if wrap_only or args.scenario is None else args.scenario.resolve(strict=True)
    if artifact is not None:
        output = args.output.resolve()
        if artifact.parent == output:
            raise ValueError('scenario artifact must be outside the output directory')
        if output.is_dir() and any(path.is_file() and artifact.samefile(path) for path in output.iterdir()):
            raise ValueError('scenario artifact aliases an existing output file')
    if wrap_only and args.include_lifecycle and args.wrap_part is None:
        parser.error('--include-lifecycle requires --wrap-part')
    if not wrap_only and (args.seed is None) != (args.players is None):
        parser.error('--seed and --players must be supplied together')
    if not wrap_only and args.seed is not None and not 0 <= args.seed < 2 ** 64:
        parser.error('--seed must be an unsigned 64-bit integer')
    if not wrap_only and args.scenario is None and (args.expect_divergence is not None or args.minimize or args.minimize_topology):
        parser.error('--expect-divergence, --minimize and --minimize-topology require --scenario')
    if not wrap_only and args.confirmed_prefix_control and (artifact is None or args.expect_divergence is not None):
        parser.error('--confirmed-prefix-control requires --scenario and supplies its own exact diagnostic')
    if not wrap_only and (args.minimize or args.minimize_topology) and args.expect_divergence is None:
        parser.error('--minimize and --minimize-topology require --expect-divergence')
    with parser.claim_output(args.output):
        return run(args, wrap_only, artifact)


def run(args, wrap_only, artifact=None):
    started = monotonic_ns()
    args.output.mkdir(parents=True, exist_ok=True)
    receipt = args.output / 'receipt.json'; receipt.unlink(missing_ok=True)
    include_pressure = not wrap_only and args.wide_pressure
    timing_path = args.output / PRESSURE_TIMING
    timing_path.unlink(missing_ok=True)
    failure_receipt = args.output / 'failure-control.json'
    control = not wrap_only and args.confirmed_prefix_control
    if control:
        failure_receipt.unlink(missing_ok=True)
    if artifact is not None:
        artifact_scenario, artifact_digest = p2p_artifact.read_scenario(artifact)
    identity = git_identity()
    engine = resolve_engine(args.godot)
    files = source_files()
    hashes = {str(p.relative_to(ROOT)): digest(p) for p in sorted(files)}
    manifest = load_manifest(); trees = sources(manifest, offline=args.offline)
    source_revision = manifest['sources']['fortress']['revision']
    cargo_manifest = prepare_source_build(ROOT / 'scripts/oracle/rust/Cargo.toml', trees['fortress'], source_revision, CACHE)
    build_environment = source_build_environment(cargo_manifest, trees['fortress'], source_revision)
    adapter_hashes = upstream_inventory(cargo_manifest.parent)
    upstream_hashes = upstream_inventory(trees['fortress'])
    engine_identity = executable_identity(engine)
    cargo, _ = setup_rust(manifest, args.offline)
    version = manifest['rust']['version']
    cargo_version, _ = execute([str(cargo), '+' + version, '--version'], args.output / 'cargo-version.log')
    rust_version, _ = execute([str(cargo.with_name('rustc')), '+' + version, '--version'], args.output / 'rustc-version.log')
    engine_version, _ = execute([str(engine), '--version'], args.output / 'engine-version.log')
    if not engine_version.startswith(('4.3.stable', '4.7.2.stable')):
        raise ValueError('unsupported engine profile')
    execute([str(cargo), '+' + version, 'build', '--locked', '--offline', '--manifest-path',
        str(cargo_manifest), '--bin', 'p2p'], args.output / 'build.log', timeout=600, environment=build_environment)
    # The oracle bin's own unit tests pin the hostile layout and player-count bounds.
    test_command = [str(cargo), '+' + version, 'test', '--locked', '--offline', '--manifest-path',
        str(cargo_manifest), '--bin', 'p2p']
    execute(test_command, args.output / 'oracle-tests.log', timeout=600, environment=build_environment)
    binary = CACHE / 'target/debug/p2p'
    binary_identity = executable_identity(binary)
    require_unchanged('upstream source inventory', upstream_hashes, upstream_inventory(trees['fortress']))
    require_unchanged('Godot executable', engine_identity, executable_identity(engine))
    wrap_part = getattr(args, 'wrap_part', None)
    mesh_part = None if wrap_only else args.mesh_only
    seed = None if wrap_only else args.seed
    include_fleet = not wrap_only and args.fleet
    needs_planner = include_fleet or include_pressure
    if seed is not None:
        name = f'mesh_{args.players}_mixed_fault_wrap'
        cases = {name: p2p_mixed.build(name, binary, partial(source, source_revision=source_revision), seed=seed)}
    else:
        cases = {} if artifact is not None or needs_planner else corpus(
            binary, args.case, wrap_only=wrap_only, wrap_part=wrap_part, group=mesh_part, source_revision=source_revision)
    if wrap_only and args.include_lifecycle:
        cases.update(corpus(binary, group='lifecycle', source_revision=source_revision))
    if args.case:
        cases = {args.case: cases[args.case]}
    evidence = []
    if needs_planner:
        if source_revision != p2p_fleet.REVISION:
            raise ValueError('fleet fixture requires its recorded upstream revision')
        fleet_binary = CACHE / 'target/debug/p2p_fleet'
        execute([str(cargo), '+' + version, 'build', '--locked', '--offline', '--manifest-path',
            str(cargo_manifest), '--features', 'fleet-oracle', '--bin', 'p2p_fleet'],
            args.output / 'fleet-build.log', timeout=600, environment=build_environment)
        fleet_identity = executable_identity(fleet_binary)
        if include_fleet:
            fleet_evidence = p2p_fleet.qualify(binary, fleet_binary, engine, trees['fortress'], source_revision, args.output)
        else:
            pressure_evidence, pressure_timing = p2p_wide_pressure.qualify(binary, fleet_binary, engine, source_revision, args.output, args.case_jobs)
            fleet_evidence = {'wide_pressure': pressure_evidence}
        evidence.append(dict(fleet_evidence, planner_identity=fleet_identity, planner_features=['fleet-oracle']))
    if artifact is not None:
        if control:
            evidence.append(p2p_mutation_controls.replay_confirmed_prefix_control(
                binary, engine, artifact_scenario, args.output, source_revision=source_revision))
        else:
            evidence.append(p2p_artifact.replay(binary, engine, artifact_scenario, args.output,
                                               args.expect_divergence, args.minimize, source_revision=source_revision, topology=args.minimize_topology))
        evidence[0]['artifact_sha256'] = artifact_digest

    qualify = partial(qualify_case, binary, engine, args.output, source_revision, seed)
    for result in qualify_cases(qualify, cases, args.case_jobs):
        evidence.append(result)
        print(result['name'] + ': actual input/ACK packets, ordered callbacks and confirmation match twice', flush=True)
    if artifact is None and seed is None and not wrap_only and not needs_planner and args.case is None and mesh_part != 'long':
        p2p_prediction.require_complete_profiles((profile['window'], profile['input_width'])
                                                for item in evidence
                                                if item['name'] not in (*p2p_prediction.LOW_PROFILES, p2p_prediction.WINDOW_ONE_RECOVERY)
                                                and (profile := item['prediction_evidence'].get('godot')))
    process_evidence = process_controls(binary, engine, cases['mesh_2_delay_0'],
        json.loads((args.output / 'mesh_2_delay_0-source.json').read_text()),
        json.loads((args.output / 'mesh_2_delay_0-actual.json').read_text()), args.output, source_revision=source_revision) if 'mesh_2_delay_0' in cases else []
    process_evidence.extend(p2p_lifecycle_controls.process_controls(binary, engine, cases, args.output, source_revision=source_revision))
    receipt_started = monotonic_ns()
    require_unchanged('local source inventory', hashes, {str(p.relative_to(ROOT)): digest(p) for p in sorted(source_files())})
    require_unchanged('upstream source inventory', upstream_hashes, upstream_inventory(trees['fortress']))
    require_unchanged('Godot executable', engine_identity, executable_identity(engine))
    require_unchanged('Rust oracle executable', binary_identity, executable_identity(binary))
    require_unchanged('Cargo adapter inventory', adapter_hashes, upstream_inventory(cargo_manifest.parent))
    require_unchanged('repository identity', identity, git_identity())
    if artifact is not None:
        require_unchanged('scenario artifact', artifact_digest, digest(artifact))
    if needs_planner:
        require_unchanged('fleet planner executable', fleet_identity, executable_identity(fleet_binary))
    publication = failure_receipt if control else receipt
    receipt_text = json.dumps({'format': 1, 'complete': True, 'passed': not control,
        'upstream_revision': source_revision, 'upstream_archive_sha256': manifest['sources']['fortress']['archive']['digest'],
        'manifest_sha256': digest(ROOT / 'docs/reference/pins.json'), 'upstream_source_sha256': upstream_hashes,
        'upstream_lock_sha256': upstream_hashes['Cargo.lock'],
        'upstream_manifest_sha256': upstream_hashes['Cargo.toml'], 'source_sha256': hashes,
        'commit': identity['commit'],
        'working_tree_dirty': identity['working_tree_dirty'],
        'engine': engine_version.strip(), 'engine_sha256': engine_identity['sha256'], 'binary_sha256': binary_identity['sha256'],
        'engine_identity': engine_identity, 'engine_path': str(engine),
        'binary_identity': binary_identity, 'execution_identities_unchanged': True,
        'cargo': cargo_version.strip(), 'rustc': rust_version.strip(), 'default_features': False, 'features': [],
        'mesh_only': mesh_part is not None, 'mesh_part': mesh_part, 'includes_lifecycle_partition': wrap_only and args.include_lifecycle,
        'wrap_part': wrap_part, 'process_controls': process_evidence, 'cases': evidence}, indent=2) + '\n'
    if include_pressure:
        receipt_bytes = receipt_text.encode('utf-8')
        publication.write_bytes(receipt_bytes)
        finished = monotonic_ns()
        launcher_wall_us = (finished - started) // 1000
        receipt_generation_us = (finished - receipt_started) // 1000
        runner_keys = ('RUNNER_OS', 'RUNNER_ARCH', 'ImageOS', 'ImageVersion', 'GITHUB_RUN_ID', 'GITHUB_RUN_ATTEMPT', 'GITHUB_JOB')
        timing = {
            'format': 1, 'commit': identity['commit'], 'engine': engine_version.strip(),
            'invocation': {'mode': 'wide-pressure', 'godot': str(args.godot), 'engine_path': str(engine),
                           'offline': args.offline, 'case_jobs': args.case_jobs, 'output': str(args.output.resolve())},
            'runner': {key: os.environ[key] for key in runner_keys if key in os.environ},
            'subprocess_scope': 'Owned execution, output capture, and log publication',
            'receipt_sha256': hashlib.sha256(receipt_bytes).hexdigest(), 'launcher_wall_us': launcher_wall_us,
            'receipt_generation_us': receipt_generation_us, 'qualification': pressure_timing,
            'launcher_other_us': launcher_wall_us - receipt_generation_us - pressure_timing['wall_us'],
        }
        temporary_timing_path = timing_path.with_suffix('.json.tmp')
        temporary_timing_path.write_text(json.dumps(timing, indent=2) + '\n', encoding='utf-8')
        temporary_timing_path.replace(timing_path)
        p2p_wide_pressure.report(evidence[0]['wide_pressure'])
    else:
        publication.write_text(receipt_text)
        if include_fleet:
            p2p_fleet.report(evidence[0])
    if control:
        print(f'Confirmed-prefix failure control: {evidence[0]["diagnostic"]}', file=sys.stderr, flush=True)
        return 1


if __name__ == '__main__':
    sys.exit(main())
