#!/usr/bin/env python3
"""Repeat the native session workload in a pinned Chromium Web export."""

import argparse
from ast import literal_eval
from hashlib import sha256
import json
import os
from pathlib import Path
import platform
import re
import sys
from zipfile import ZipFile

from browser.webrtc_rendered import validate_stock_template
from devcontainer_browsers import arch_from_uname, chromium_zip_name, verify_playwright_package
from fetch import CACHE, MANIFEST, ROOT, digest, fetch, load_manifest, prepare_zip
from godot_smoke import prepare_editor, run
from run import capture
from web_templates import web_template_archive

sys.path.insert(0, str(ROOT / 'scripts'))
import host_capacity
from package_addon import snapshot

NATIVE = 'scripts/benchmark_session_hot_path.gd'
WEB = 'scripts/benchmark_session_web.gd'
BROWSER = 'scripts/reference/browser/session_benchmark.cjs'
PROJECT = """config_version=5
[application]
config/name="Fortress session benchmark"
run/main_loop_type="FortressWebSessionBenchmark"
run/main_scene="res://main.tscn"
[rendering]
renderer/rendering_method="gl_compatibility"
"""
PRESET = """[preset.0]
name="Web"
platform="Web"
runnable=true
export_filter="all_resources"
include_filter=""
exclude_filter=""
[preset.0.options]
custom_template/release={template}
variant/extensions_support=false
variant/thread_support=false
"""
ROWS = [(players, workload) for players in (2, 4, 8) for workload in ('steady', 'rollback')]
REPEATS = 2
SAMPLES = 15
WASM_PAGE_BYTES = 65536
CONTROLS = {
    'skipped': (b'var frame: int = 0\n\twhile frame < FRAMES:', b'var frame: int = FRAMES\n\twhile frame < FRAMES:',
                'the steady run did not reach the last frame'),
    'wrong-input': (b'var remote: PackedByteArray = PackedByteArray([(frame + player) & 255])',
                    b'var remote: PackedByteArray = PackedByteArray([(frame + player + 1) & 255])',
                    'checksum differs from the published baseline'),
}


def sources():
    return snapshot(ROOT) | {name: (ROOT / name).read_bytes() for name in (NATIVE, WEB, BROWSER)}


def native_checksums(contents):
    match = re.search(rb'^const BASELINE: Dictionary = (\{\n.*?^\})$', contents, re.MULTILINE | re.DOTALL)
    if not match:
        raise ValueError('expected a literal native BASELINE dictionary')
    baseline = literal_eval(match[1].decode('utf-8'))
    return {(players, workload): str(baseline[workload][players]) for players, workload in ROWS}


def export_inventory(export):
    files = sorted(export.iterdir())
    if any(not path.is_file() or path.is_symlink() for path in files):
        raise ValueError(f'expected only regular Web export files in {export}')
    return {path.name: digest(path) for path in files}


def export_project(editor, archives, output, environment, original, control):
    project, export = output / 'project', output / 'web'
    export.mkdir(parents=True)
    sources = {name: data for name, data in original.items() if name != BROWSER}
    if control:
        old, replacement, _ = CONTROLS[control]
        if sources[NATIVE].count(old) != 1:
            raise ValueError(f'{control} control no longer identifies a single workload site')
        sources[NATIVE] = sources[NATIVE].replace(old, replacement)
    paths = {**sources, 'project.godot': PROJECT.encode(),
             'main.tscn': b'[gd_scene format=3]\n[node name="Benchmark" type="Node"]\n',
             'export_presets.cfg': PRESET.format(template=json.dumps(str(archives[1]))).encode()}
    for name, data in paths.items():
        destination = project / name
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_bytes(data)
    command = [str(editor), '--headless', '--path', str(project)]
    run(command + ['--import'], environment, output / 'import.log')
    run(command + ['--export-release', 'Web', str(export / 'index.html')], environment, output / 'export.log')
    if any((project / name).read_bytes() != data for name, data in paths.items()):
        raise ValueError('export modified an authored project input')
    stock = validate_stock_template(export, archives[0])
    files = export_inventory(export)
    if stock['javascript_sha256'] != files['index.js'] or stock['wasm_sha256'] != files['index.wasm']:
        raise ValueError('Web export changed while verifying the stock template')
    return export, dict(stock, files_sha256=files), sha256(sources[NATIVE]).hexdigest()


def read_browser(export, environment, log, editor_version, chromium, *, checksums, identity, control=None):
    if export_inventory(export) != identity['files_sha256']:
        raise ValueError(f'Web export changed before browser execution: {export}')
    code, output = capture(['node', str(ROOT / BROWSER), str(export)], environment, log, timeout=120)
    if export_inventory(export) != identity['files_sha256']:
        raise ValueError(f'Web export changed during browser execution; see {log}')
    if code != (2 if control else 0):
        raise ValueError(f'browser exited {code} during {control or "measurement"}; see {log}')
    payloads = [line.removeprefix('FORTRESS_SESSION_BENCHMARK ') for line in output.splitlines() if line.startswith('FORTRESS_SESSION_BENCHMARK ')]
    if len(payloads) != 1:
        raise ValueError(f'expected one Web benchmark report; see {log}')
    receipt = json.loads(payloads[0])
    result = receipt['benchmark']
    editor_number, editor_status, editor_build, editor_hash = editor_version.rsplit('.', 3)
    expected = [int(part) for part in (editor_number.split('.') + ['0'])[:3]] + [editor_status, editor_build]
    engine = result['engine']
    if ([engine[key] for key in ('major', 'minor', 'patch', 'status', 'build')] != expected
            or not engine['hash'].startswith(editor_hash)):
        raise ValueError(f'Web runtime {engine} differs from the pinned editor {editor_version}; see {log}')
    if receipt['browser'] != chromium or result['release_web'] is not True:
        raise ValueError(f'browser or release feature differs from the pin; see {log}')
    if control:
        if 'reports' in result or result['failure'] != f'steady/2 run 0: {CONTROLS[control][2]}':
            raise ValueError(f'{control} produced an unexpected diagnostic; see {log}')
        expected_checksum = checksums[2, 'steady']
        if (result['expected_checksum'] != expected_checksum or result['observed_checksum'] == expected_checksum
                or (result['observed_checksum'] == '-1') != (control == 'skipped')):
            raise ValueError(f'{control} did not change the reported workload evidence; see {log}')
        return dict(result, exit_code=code)
    validate_measurement(result, checksums, log)
    return result


def validate_measurement(result, checksums, log):
    if [result[name] for name in ('frames', 'samples', 'warmups', 'window', 'state_bytes')] != [400, SAMPLES, 1, 8, 4096]:
        raise ValueError(f'exported workload parameters differ from the native baseline; see {log}')
    rows = result['reports']
    if [(row['players'], row['workload']) for row in rows] != ROWS:
        raise ValueError(f'missing, extra or reordered browser workloads; see {log}')
    if result.get('wasm_capacity_control') != [WASM_PAGE_BYTES, WASM_PAGE_BYTES * 2]:
        raise ValueError(f'WebAssembly capacity control did not observe one page of growth; see {log}')
    capacities = [result.get('initial_wasm_capacity_bytes')]
    for row in rows:
        key = row['players'], row['workload']
        if row['checksum'] != checksums[key]:
            raise ValueError(f'{key} checksum differs from the native baseline; see {log}')
        samples = sorted(row['samples_us'])
        if len(samples) != SAMPLES or any(type(sample) is not int or sample <= 0 for sample in samples):
            raise ValueError(f'missing or invalid time measurements; see {log}')
        summary = [samples[(percentile * len(samples) + 99) // 100 - 1] for percentile in (50, 95, 99)]
        if ([row[name] for name in ('p50_us', 'p95_us', 'p99_us')] != summary or row['iterations'] != result['frames']
                or (row['min_us'], row['max_us']) != (samples[0], samples[-1])):
            raise ValueError(f'percentiles or iteration count differ from the sample evidence; see {log}')
        capacity = row.get('wasm_capacity_bytes')
        if not isinstance(capacity, list) or len(capacity) != SAMPLES + 1:
            raise ValueError(f'invalid WebAssembly capacity observations; see {log}')
        capacities.extend(capacity)
    if (any(type(value) is not int or value <= 0 or value % WASM_PAGE_BYTES for value in capacities)
            or capacities != sorted(capacities)):
        raise ValueError(f'invalid WebAssembly capacity observations; see {log}')


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument('--offline', action='store_true')
    parser.add_argument('--cache', type=Path, default=CACHE, help='pinned archive and Playwright cache')
    parser.add_argument('--output', type=Path, required=True, help='new directory for exports, logs and the receipt')
    args = parser.parse_args()
    output, cache = args.output.resolve(), args.cache.resolve()
    output.mkdir(parents=True)
    data = load_manifest()
    original = sources()
    checksums = native_checksums(original[NATIVE])
    arch = arch_from_uname(platform.machine())
    if not host_capacity.acquire_when_free('session-web-benchmark', 900.0):
        raise RuntimeError('timed runs did not acquire the shared host lease')
    browser_artifact = chromium_zip_name(data, arch)
    browser_archive = fetch(data['artifacts'][browser_artifact], browser_artifact, args.offline, cache)
    member = data['browser']['chromium_executables'][arch]
    browser_root = cache / 'session-benchmark-browser' / Path(browser_artifact).stem
    prepare_zip(browser_archive, browser_root, executable_members=(member,))
    executable = browser_root / member
    chromium = data['browser']['chromium_version']
    node_modules = cache / 'browser/node_modules'
    registry = verify_playwright_package(data, node_modules)
    package = node_modules / data['browser']['package']
    playwright = json.loads((package / 'package.json').read_bytes())['version']
    if playwright != data['browser']['version']:
        raise ValueError(f'unexpected Playwright version: {playwright}')
    environment = dict(os.environ, FORTRESS_PLAYWRIGHT_PACKAGE=str(package), FORTRESS_CHROMIUM_EXECUTABLE=str(executable))
    tools = [MANIFEST, Path(__file__), browser_archive, executable, registry, package / 'package.json']
    frozen = {path: digest(path) for path in tools}
    records = []
    for version in (data['godot']['minimum'], data['godot']['current_stable']):
        version_output = output / version
        version_output.mkdir()
        editor = prepare_editor(data, version, args.offline, cache=cache)
        actual = run([str(editor), '--version'], environment, version_output / 'version.log').strip()
        if not actual.startswith(f'{version}.stable.'):
            raise ValueError(f'unexpected editor version: {actual}')
        name = f'Godot_v{version}-stable_export_templates.tpz'
        pin = data['artifacts'][name]
        templates = web_template_archive(pin, name, args.offline, cache,
                                         lambda entry, filename, offline: fetch(entry, filename, offline, cache))
        custom = version_output / 'web_nothreads_release.zip'
        with ZipFile(templates) as archive:
            custom.write_bytes(archive.read('templates/web_nothreads_release.zip'))
        for path in (editor, templates, custom):
            frozen[path] = digest(path)
        export, identity, _ = export_project(editor, (templates, custom), version_output / 'clean', environment, original, None)
        measurements = [read_browser(export, environment, version_output / f'browser-{repeat}.log', actual, chromium,
                                    checksums=checksums, identity=identity) for repeat in range(1, REPEATS + 1)]
        controls = {}
        for control in CONTROLS:
            fixture, fixture_identity, source = export_project(editor, (templates, custom), version_output / control, environment, original, control)
            result = read_browser(fixture, environment, version_output / f'{control}.log', actual, chromium,
                                  checksums=checksums, identity=fixture_identity, control=control)
            controls[control] = dict(result, workload_source_sha256=source, export=fixture_identity)
        records.append({'engine': actual, 'editor_sha256': frozen[editor], 'template_artifact': name,
                        'template_pin': {key: pin[key] for key in ('algorithm', 'digest')}, 'template_sha256': frozen[custom],
                        'export': identity, 'measurements': measurements, 'negative_controls': controls})
        print(f'{actual}: {REPEATS} Web runs, {len(ROWS)} workloads × {SAMPLES} samples each; skipped and wrong input rejected', flush=True)
    if sources() != original or any(digest(path) != expected for path, expected in frozen.items()):
        raise ValueError('benchmark source or tool identity changed during the run')
    result = {'status': 'passed', 'browser': chromium, 'browser_artifact': browser_artifact, 'browser_sha256': frozen[executable],
              'browser_archive_sha256': frozen[browser_archive], 'playwright_version': playwright, 'browser_registry_sha256': frozen[registry],
              'manifest_sha256': frozen[MANIFEST], 'launcher_sha256': frozen[Path(__file__)], 'host': platform.platform(),
              'logical_cpus': os.cpu_count(), 'sources_sha256': {name: sha256(contents).hexdigest() for name, contents in original.items()},
              'records': records}
    pending = output / 'session-web-benchmark.tmp'
    pending.write_text(json.dumps(result, indent=2) + '\n', encoding='utf-8')
    receipt = output / 'session-web-benchmark.json'
    pending.replace(receipt)
    print(f'Chromium {chromium}: passed. Receipt at {receipt}')


if __name__ == '__main__':
    main()
