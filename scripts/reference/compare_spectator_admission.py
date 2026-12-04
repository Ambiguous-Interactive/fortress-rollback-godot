"""Compare both spectator admission widths on the same warm host and checkout."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import subprocess
import sys

from fetch import CACHE, ROOT, digest, load_manifest, prepare_zip
from godot_smoke import prepare_editor
from qualification_transport import REFERENCE, SPECTATORS, spectator_cell_phase_totals, spectator_waves
from signalfish_spectator_live import linux_architecture, publish
from spectator_browser import browser_archives
from browser.phase_timings import duration
from browser.webrtc_import import metadata_source
from browser.webrtc_runner import MAX_CONCURRENT_PLAYERS


def read_lane(directory, version, width):
    cells = SPECTATORS['admission']
    lane = json.loads((directory / f'admission-{version}/spectator-lane.json').read_text())
    if (lane['passed'] is not True or lane['version'] != version or duration(lane['rooms']) != len(cells)
            or lane['waves'] != [list(wave) for wave in spectator_waves(cells, width)]
            or not 4 <= duration(lane['peak_live_pages']) <= min(4 * width, MAX_CONCURRENT_PLAYERS)
            or set(lane['cell_receipts']) != set(cells)
            or lane['launcher_sha256'] != digest(REFERENCE / 'qualification_transport.py')):
        raise ValueError('spectator comparison lane inventory differs')
    reports = {}
    for cell in cells:
        path = directory / f'spectator-browser-{version}-{cell}/spectator-live.json'
        payload = path.read_bytes()
        report = json.loads(payload)
        if (lane['cell_receipts'][cell] != hashlib.sha256(payload).hexdigest() or report['passed'] is not True
                or report['engine_version'] != version or report['browser_fault'] != cell or report['browser_viewer'] is not True
                or any(report[key] is not None for key in ['negative_control', 'departure', 'acceptance_delay_ms'])):
            raise ValueError(f'spectator comparison cell differs: {cell}')
        reports[cell] = report
    totals = spectator_cell_phase_totals(reports.values(), duration(lane['wall_us']))
    recorded = {name: duration(value) for name, value in lane['summed_cell_phase_us'].items()}
    if totals != recorded or sum(totals.values()) != duration(lane['summed_cell_us']):
        raise ValueError('spectator comparison lane timing differs')
    duration(lane['cpu_us'])
    duration(lane['summed_room_us'])
    return lane, reports


def proof_inventory(report):
    executed = report['executed']
    generated = report['generated_import_metadata']
    authored = report['authored_before_import']
    if (not isinstance(generated, list) or any(not isinstance(name, str) or name not in executed or name in authored or name in report['sources']
            or metadata_source(name, ('.gd.uid',)) not in executed for name in generated) or generated != sorted(set(generated))):
        raise ValueError('spectator comparison import metadata differs')
    stable = ('sources', 'server_source', 'template_artifacts', 'sdk_revision', 'server_revision', 'authored_before_import', 'comparison_configuration_sha256')
    return {key: report[key] for key in stable} | {
        # Each cell freezes its own runtime, generated metadata and Web export.
        'executed_source': {name: sha for name, sha in executed.items() if name not in ('runtime', 'server_config')
                            and not name.startswith('web_export/') and name not in generated},
        'executed_paths': sorted(executed),
        'generated_import_metadata': generated,
        'logs': sorted(report['logs']),
    }


def warm_inputs(data, version):
    arch = linux_architecture()
    templates, browser = browser_archives(data, version, arch, False)
    browser_installation = CACHE / 'verified-browser' / arch
    prepare_zip(browser, browser_installation)
    editor = prepare_editor(data, version)
    npm = CACHE / 'browser'
    lock = digest(npm / 'package-lock.json')
    registry = npm / 'node_modules/playwright-core/browsers.json'
    if lock != digest(REFERENCE / 'browser/package-lock.json') or digest(registry) != data['browser']['browser_registry_sha256']:
        raise ValueError('warm Playwright install differs from the pinned lock or Chromium registry')
    subprocess.run(['npm', 'ls', '--prefix', str(npm), '--all', '--json'], check=True, stdout=subprocess.DEVNULL, timeout=30)
    paths = {'templates': templates, 'browser_archive': browser, 'browser_executable': browser_installation / data['browser']['chromium_executables'][arch],
             'engine': editor, 'browser_registry': registry}
    return {name: digest(path) for name, path in paths.items()}, lock


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--version', required=True)
    parser.add_argument('--results', required=True, type=Path)
    parser.add_argument('--paired-first', action='store_true')
    args = parser.parse_args()
    args.results.mkdir(parents=True, exist_ok=True)
    receipt = args.results / 'spectator-admission-comparison.json'
    publish(receipt, {'passed': False, 'failure': 'in_progress'})
    try:
        warm, lock = warm_inputs(load_manifest(), args.version)
        runner = {'system': platform.system(), 'architecture': platform.machine(), 'available_cpus': len(os.sched_getaffinity(0)),
                  'environment': os.environ.get('RUNNER_ENVIRONMENT'), 'image_os': os.environ.get('ImageOS'),
                  'image_version': os.environ.get('ImageVersion')}
        order = (2, 1) if args.paired_first else (1, 2)
        lanes = {}
        proofs = {}
        for width in order:
            directory = args.results / f'width-{width}'
            subprocess.run([sys.executable, str(REFERENCE / 'qualification_transport.py'), '--version', args.version, '--part', 'admission',
                            '--spectator-jobs', str(width), '--results', str(directory)], check=True)
            lanes[width], reports = read_lane(directory, args.version, width)
            if any(any(report['sources'].get(name) != sha for name, sha in warm.items()) for report in reports.values()):
                raise ValueError(f'spectator width {width} differs from the verified warm inputs')
            proofs[width] = {cell: proof_inventory(report) for cell, report in reports.items()}
        for cell in SPECTATORS['admission']:
            if proofs[1][cell] != proofs[2][cell]:
                different = sorted(key for key in proofs[1][cell] if proofs[1][cell][key] != proofs[2][cell][key])
                raise ValueError(f'spectator comparison proof inventories differ in {cell}: {different}')
        checkout = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip()
        publish(receipt, {'passed': True, 'checkout': checkout, 'version': args.version, 'width_order': order, 'runner': runner,
                          'warm_inputs': warm, 'package_lock_sha256': lock, 'widths': lanes})
    except BaseException as failure:
        publish(receipt, {'passed': False, 'failure': str(failure) or type(failure).__name__})
        raise


if __name__ == '__main__':
    main()
