"""Run one share of the Chromium transport inventory on a fresh hosted runner."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import os
import subprocess
import sys
import tempfile
import time

from fetch import CACHE, digest, fetch, load_manifest
from godot_smoke import prepare_editor
from signalfish_live_probe import extract
from signalfish_webrtc_probe import LABELS
from web_templates import web_template_archive
from spectator_browser import LATE_SIGNALS, LIFECYCLE
from signalfish_spectator_live import host_capacity, prepare_browser_downloads, publish, run_cell
from local_ownership import claim
from browser.phase_timings import SpectatorCellClock, duration, elapsed_us
from browser.webrtc_runner import MAX_CONCURRENT_PLAYERS, cancel_on_interrupt, run_waves

# Balance both pins with the probe's eight-live-page packing.
TRANSPORT = {
    'clean': ('clean', 'recording-asymmetric', 'peer-drop-process-missing', 'peer-drop-second-after-ack'),
    'faults': ('faults', 'peer-drop-foreign', 'peer-drop-room-before-drop', 'peer-drop-second-last-turn'),
    'mixed': ('mixed', 'corrupt', 'peer-drop-missing', 'peer-drop-second', 'peer-drop-overlap', 'peer-drop-room-after-drop'),
    'mixed-default': ('mixed-default', 'mixed-disabled', 'peer-drop-missing-lost', 'peer-drop-commit'),
    'mixed-close': ('mixed-close', 'mixed-restore', 'peer-drop', 'peer-drop-corrupt', 'peer-drop-room-continue', 'peer-drop-donor-process'),
    'departures': ('default', 'peer-drop-close', 'peer-drop-answer', 'peer-drop-relay', 'peer-drop-rollback',
                   'peer-drop-room', 'peer-drop-process', 'recording-pressure'),
}
SPECTATORS = {
    'admission': ('initial-state', 'room-identity', 'viewer-departure', 'host-departure', 'viewer-replacement', 'host-replacement'),
    'spectator-late': ('healthy', 'delayed-accept', *LATE_SIGNALS, LIFECYCLE),
}
PARTS = (*TRANSPORT, *SPECTATORS, 'online', 'native')
REFERENCE = Path(__file__).resolve().parent


def prepare_browser_archives(data, version, arch):
    if version not in (data['godot']['minimum'], data['godot']['current_stable']):
        raise ValueError('unknown Godot version')
    template = f'Godot_v{version}-stable_export_templates.tpz'
    browser = f"chromium-{data['browser']['chromium_revision']}-{arch}.zip"
    editor = f'Godot_v{version}-stable_linux.{arch}.zip'
    with ThreadPoolExecutor(max_workers=3) as pool:
        tasks = [pool.submit(web_template_archive, data['artifacts'][template], template, False, CACHE, fetch)]
        tasks.extend(pool.submit(fetch, data['artifacts'][name], name) for name in (browser, editor))
        for task in tasks:
            task.result()


def spectator_arguments(cells, version, editor, server, results):
    arguments = {}
    for cell in cells:
        flags = []
        if cell == 'delayed-accept':
            flags = ['--browser-fault', 'viewer-departure', '--acceptance-delay-ms', '1500']
        elif cell in LATE_SIGNALS:
            flags = ['--late-signal', cell]
        elif cell != 'healthy':
            flags = ['--browser-fault', cell]
        arguments[cell] = ['--godot', editor, '--browser-viewer', *flags, *server,
                           '--output', str(results / f'spectator-browser-{version}-{cell}')]
    return arguments


def spectator_waves(cells, jobs):
    return tuple(tuple(cells[index:index + jobs]) for index in range(0, len(cells), jobs))


def peak_pages(lifetimes):
    marks = sorted(edge for start, end in lifetimes for edge in ((start, 1), (end, -1)))
    active = maximum = 0
    for _, difference in marks:
        active += difference
        maximum = max(active, maximum)
    return maximum


def spectator_cell_phase_totals(reports, wall):
    totals = dict.fromkeys(SpectatorCellClock.PHASES, 0)
    for report in reports:
        phases = report['cell_phase_us']
        cell_wall = duration(report['witness_wall_us'])
        if (set(phases) != totals.keys() or sum(map(duration, phases.values())) != cell_wall or cell_wall > wall
                or duration(report['export_preparation_us']) != phases['export_preparation_us']
                or duration(report['result']['phase_timings']['wall_us']) > phases['browser_execution_us']):
            raise ValueError('spectator timing does not account for the cell wall')
        for phase, measured in phases.items():
            totals[phase] += measured
    return totals


def run_spectator_lane(part, arguments, results, version, jobs, data):
    output = results / f'{part}-{version}'
    output.mkdir(parents=True, exist_ok=True)
    receipt = output / 'spectator-lane.json'
    with claim('.oracle-output', directory=output.resolve()):
        publish(receipt, {'passed': False, 'failure': 'in_progress'})
        try:
            with cancel_on_interrupt():
                prepare_browser_downloads(data, version)
                _run_spectator_lane(arguments, receipt, version, jobs)
        except BaseException as failure:
            publish(receipt, {'passed': False, 'failure': str(failure) or type(failure).__name__})
            raise


def _run_spectator_lane(arguments, receipt, version, jobs):
    try:
        if not host_capacity.acquire_when_free('spectator-qualification-lane', 900):
            raise ValueError('development host stayed busy before spectator qualification')
        waves = spectator_waves(tuple(arguments), jobs)
        started = time.monotonic_ns()
        usage_before = os.times()
        results = run_waves(waves, lambda cell, cancel: run_cell(arguments[cell], cancel, shared_host=True), inline_single=False)
        reports = {cell: results[cell][0] for cell in arguments}
        wall = elapsed_us(started)
        usage_after = os.times()
        cpu_us = round(sum(usage_after[index] - usage_before[index] for index in range(4)) * 1_000_000)
        timings = {cell: report['result']['phase_timings'] for cell, report in reports.items()}
        for cell, timing in timings.items():
            if len(timing['browsers']) != (2 if cell == LIFECYCLE else 1):
                raise ValueError(f'unexpected spectator room inventory in {cell}')
        rooms = sum(len(timing['browsers']) for timing in timings.values())
        peak = peak_pages(life for timing in timings.values() for life in timing['page_lifetimes_us'])
        if not 3 <= peak <= MAX_CONCURRENT_PLAYERS:
            raise ValueError(f'unexpected spectator lane peak: {peak} live pages')
        phase_totals = spectator_cell_phase_totals(reports.values(), wall)
        lane = {'passed': True, 'version': version, 'waves': waves, 'rooms': rooms, 'peak_live_pages': peak, 'wall_us': wall,
                'cpu_us': cpu_us, 'summed_cell_us': sum(phase_totals.values()), 'summed_cell_phase_us': phase_totals,
                'summed_room_us': sum(timing['summed_room_us'] for timing in timings.values()), 'launcher_sha256': digest(Path(__file__)),
                'cell_receipts': {cell: results[cell][1] for cell in arguments}}
        publish(receipt, lane)
        print(lane, flush=True)
    finally:
        host_capacity.release()


def run_lanes(args, data, server_source):
    results = args.results or CACHE / 'results'
    build = CACHE / 'server-build'
    server = ['--server', str(build / 'target/debug/signal-fish-server'), '--server-source', str(server_source),
              '--build-receipt', str(build / 'build-receipt.json')]
    if args.part in TRANSPORT or args.part == 'online':
        online = args.part == 'online'
        labels = ['--online-example'] if online else ['--label=' + label for label in TRANSPORT[args.part]]
        subprocess.run([sys.executable, str(REFERENCE / 'signalfish_webrtc_probe.py'), '--version', args.version, *labels,
                        *server, '--output', str(results / ('online-example' if online else 'signalfish-webrtc'))], check=True)
    elif args.part in SPECTATORS:
        editor = str(prepare_editor(data, args.version))
        arguments = spectator_arguments(SPECTATORS[args.part], args.version, editor, server, results)
        run_spectator_lane(args.part, arguments, results, args.version, args.spectator_jobs, data)
    elif args.part == 'native':
        editor = str(prepare_editor(data, args.version))
        subprocess.run([sys.executable, str(REFERENCE / 'signalfish_native_probes.py'), '--godot', editor, *server,
                        '--version', args.version, '--results', str(results), '--jobs', '2'], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--version', required=True)
    parser.add_argument('--part', choices=PARTS, required=True)
    parser.add_argument('--prepare-browser', action='store_true', help='fetch the three pinned Linux x86_64 browser inputs for the hosted runner')
    parser.add_argument('--results', type=Path)
    parser.add_argument('--spectator-jobs', type=int, choices=(1, 2), default=1, help='comparison width for spectator cells')
    args = parser.parse_args()
    if args.spectator_jobs == 2 and (args.part not in SPECTATORS or args.prepare_browser):
        parser.error('--spectator-jobs 2 requires a spectator witness lane')
    if sorted(label for labels in TRANSPORT.values() for label in labels) != sorted(LABELS):
        raise ValueError('transport lanes must execute every browser label exactly once')
    data = load_manifest()
    if args.prepare_browser:
        prepare_browser_archives(data, args.version, 'x86_64')
        return
    pin = data['sources']['server']
    archive = fetch(pin['archive'], 'server.tar.gz')
    with tempfile.TemporaryDirectory(dir=CACHE) as temporary:
        run_lanes(args, data, extract(archive, pin, Path(temporary)))


if __name__ == '__main__':
    main()
