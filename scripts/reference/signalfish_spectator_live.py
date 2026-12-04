#!/usr/bin/env python3
"""Run production Fortress spectator adapters over actual SignalFish and authenticated loopback control."""
import json
import hashlib
import platform
import sys
import zipfile
import os
from pathlib import Path
import secrets
import shutil
import socket
import subprocess
import tempfile
import threading
from urllib.parse import urlsplit

from fetch import CACHE, ROOT, digest, fetch, load_manifest
from engine_path import resolve_engine
from receipt_arguments import OwnedReceiptParser
from signalfish_probe import inventory
from signalfish_live_probe import (build_cargo, extract, source_inventory, validate_build_receipt, wait_ready)
from spectator_control import Control
import host_capacity
import owned_process
import spectator_browser
import spectator_membership
from browser.phase_timings import SpectatorCellClock
from browser.webrtc_import import freeze_after_import
from browser.webrtc_runner import cancel_on_interrupt, run_waves

FILES = ['signalfish_spectator_live.gd', 'spectator_live_game.gd']
MARKER = 'FORTRESS_LIVE_SPECTATOR_RESULT '
FAILURE = 'FORTRESS_LIVE_SPECTATOR_FAILED '
DEPARTURE = 'FORTRESS_LIVE_SPECTATOR_DEPARTURE '
LATE_SIGNALS = spectator_browser.LATE_SIGNALS
LOGS = ['server.log', 'native.log', 'browser-import.log', 'browser-export.log', 'browser.log']
_RELAY_PORT_LOCK = threading.Lock()


def validate_result(returncode, output):
    rows = [json.loads(line[len(MARKER):]) for line in output.splitlines() if line.startswith(MARKER)]
    if returncode != 0 or 'ERROR:' in output or len(rows) != 1 or not isinstance(rows[0], dict):
        raise ValueError('live spectator failed; inspect native.log')
    result = rows[0]
    for field, expected in [('passed', True), ('frames', 48), ('compared', 48), ('seated_players', 2), ('viewer_seated', False), ('provisioning_controls', 7)]:
        if type(result.get(field)) is not type(expected) or result[field] != expected:
            raise ValueError('incomplete live spectator evidence: ' + field)
    if any(type(result.get(field)) is not int or result[field] < 1 for field in ['host_rollbacks', 'binary_receives', 'viewer_binary_receives']):
        raise ValueError('unobserved rollback or actual binary receipt')
    if type(result.get('catchup_steps')) is not int or not 2 <= result['catchup_steps'] <= 4 or type(result.get('paused_frames')) is not int or result['paused_frames'] != 8:
        raise ValueError('paused catch-up evidence missing')
    return result


def validate_late_failure(returncode, output, signal_name):
    rows = [json.loads(line[len(FAILURE):]) for line in output.splitlines() if line.startswith(FAILURE)]
    if returncode != 1 or MARKER in output or 'ERROR:' in output or len(rows) != 1 or not isinstance(rows[0], dict):
        raise ValueError('late spectator failure was not rejected cleanly')
    if rows[0].get('reason') != 'late SDK error or spectator altered host seats' or signal_name not in rows[0].get('errors', []):
        raise ValueError('late spectator control failed before its intended boundary')
    return {'signal': signal_name, 'rejected': True}


def validate_departure(returncode, output, departure):
    rows = [json.loads(line[len(DEPARTURE):]) for line in output.splitlines() if line.startswith(DEPARTURE)]
    if returncode != 0 or 'ERROR:' in output or MARKER in output or FAILURE in output or len(rows) != 1 or not isinstance(rows[0], dict):
        raise ValueError('physical spectator departure was not verified')
    result = rows[0]
    clean_tail = departure == 'host-after-end'
    published = 48 if clean_tail else 20
    fields = {'passed': True, 'departure': departure, 'remote_departure': True, 'socket_closed': True,
              'host_continued': departure == 'viewer', 'host_frame': published + int(departure == 'viewer')}
    if clean_tail:
        fields.update(clean_complete=True, host_confirmed=47, final_frame=48)
    for field, expected in fields.items():
        if type(result.get(field)) is not type(expected) or result[field] != expected:
            raise ValueError('incomplete physical departure evidence: ' + field)
    for field, minimum in [('buffered_rows', 2), ('viewer_frame', 1), ('compared', 1), ('viewer_binary_receives', 1)]:
        if type(result.get(field)) is not int or result[field] < minimum:
            raise ValueError('missing paused history at physical departure: ' + field)
    boundary = result['viewer_frame']
    if boundary >= published or boundary + result['buffered_rows'] > published:
        raise ValueError('inconsistent physical departure history')
    if clean_tail:
        if result['compared'] != 48 or boundary + result['buffered_rows'] != 48:
            raise ValueError('complete authenticated final tail was not played after departure')
    elif boundary != result['compared']:
        raise ValueError('inconsistent physical departure history')
    return result


def linux_architecture():
    arch = {'aarch64': 'arm64', 'x86_64': 'x86_64'}.get(platform.machine())
    if platform.system() != 'Linux' or arch is None:
        raise ValueError('spectator witness supports Linux arm64/x86_64')
    return arch


def verify_engine(engine, data, offline):
    arch = linux_architecture()
    actual = digest(engine)
    versions = [data['godot']['minimum'], data['godot']['current_stable']]
    # Try the editor's own archive first. The digest comparison below decides its identity.
    for version in sorted(versions, key=lambda pin: engine.name != f'Godot_v{pin}-stable_linux.{arch}'):
        name = f'Godot_v{version}-stable_linux.{arch}'
        archive = fetch(data['artifacts'][name + '.zip'], name + '.zip', offline)
        with zipfile.ZipFile(archive) as package, package.open(name) as member:
            expected = hashlib.file_digest(member, 'sha256').hexdigest()
        if actual == expected:
            return archive, version
    raise ValueError('supplied Godot bytes do not match either pinned editor')


def parse_args(argv):
    parser = OwnedReceiptParser(description=__doc__, receipt='spectator-live.json')
    parser.add_argument('--godot', required=True)
    parser.add_argument('--server', required=True, type=Path)
    parser.add_argument('--server-source', required=True, type=Path)
    parser.add_argument('--build-receipt', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--offline', action='store_true')
    scenario = parser.add_mutually_exclusive_group()
    scenario.add_argument('--late-signal', choices=LATE_SIGNALS)
    scenario.add_argument('--departure', choices=['host', 'viewer', 'host-after-end'])
    parser.add_argument('--browser-viewer', action='store_true')
    parser.add_argument('--acceptance-delay-ms', type=int)
    parser.add_argument('--browser-fault', choices=[*spectator_browser.ADMISSION_FAILURES, 'viewer-departure', 'host-departure',
                                                     *spectator_browser.REPLACEMENTS, spectator_browser.LIFECYCLE,
                                                     *spectator_browser.COORDINATED_DROP])
    args = parser.parse_args(argv)
    if args.acceptance_delay_ms is not None and (not args.browser_viewer or not 1 <= args.acceptance_delay_ms <= 5000):
        parser.error('--acceptance-delay-ms requires browser viewing and a hold from 1 through 5000 ms')
    if args.acceptance_delay_ms is not None and args.browser_fault in [*spectator_browser.ADMISSION_FAILURES, spectator_browser.LIFECYCLE]:
        parser.error('--acceptance-delay-ms cannot be combined with admission rejection or lifecycle faults')
    if args.browser_viewer and args.departure:
        parser.error('--departure is a native control; use --browser-fault for an exported departure')
    if args.late_signal and args.browser_fault:
        parser.error('--late-signal cannot be combined with --browser-fault')
    if args.browser_fault and not args.browser_viewer:
        parser.error('--browser-fault requires --browser-viewer')
    return parser, args


def prepare_browser_downloads(data, version=None, *, godot=None):
    for name in ('sdk', 'server'):
        fetch(data['sources'][name]['archive'], name + '.tar.gz')
    if version is None:
        _, version = verify_engine(resolve_engine(godot), data, False)
    spectator_browser.browser_archives(data, version, linux_architecture(), False)


def attempt_evidence(args):
    return {'schema_version': 1, 'negative_control': args.late_signal, 'departure': args.departure,
            'browser_viewer': args.browser_viewer, 'browser_fault': args.browser_fault,
            'acceptance_delay_ms': args.acceptance_delay_ms, 'python_version': sys.version, 'phase': 'setup'}


def main(argv=None):
    parser, args = parse_args(argv)
    if not args.browser_viewer:
        run_claimed(parser, args)
        return
    args.output.mkdir(parents=True, exist_ok=True)
    receipt = args.output / 'spectator-live.json'
    with parser.claim_output(args.output), cancel_on_interrupt():
        pending = {'passed': False, 'failure': 'in_progress'}
        try:
            publish(receipt, pending)
            if not args.offline:
                prepare_browser_downloads(load_manifest(), godot=args.godot)
            run_waves((('spectator',),), lambda _cell, cancel: run(args, cancel), inline_single=False)
        except BaseException as failure:
            try:
                if json.loads(receipt.read_text()) == pending:
                    publish(receipt, {'passed': False, 'failure': str(failure) or type(failure).__name__, **attempt_evidence(args), 'logs': {}})
            except (OSError, ValueError) as diagnostic_failure:
                failure.add_note(f'could not finalize pending spectator receipt: {diagnostic_failure}')
            raise


def run_cell(argv, cancel, *, shared_host=False):
    parser, args = parse_args(argv)
    return run_claimed(parser, args, cancel, shared_host=shared_host)


def run_claimed(parser, args, cancel=None, *, shared_host=False):
    args.output.mkdir(parents=True, exist_ok=True)
    with parser.claim_output(args.output):
        report = run(args, cancel, shared_host=shared_host)
        return report, digest(args.output / 'spectator-live.json')


def publish(receipt, report):
    with tempfile.NamedTemporaryFile(mode='w', encoding='utf-8', dir=receipt.parent, delete=False) as stream:
        pending = Path(stream.name)
        try:
            json.dump(report, stream, indent=2)
            stream.write('\n')
            stream.close()
            pending.replace(receipt)
        finally:
            pending.unlink(missing_ok=True)


def retire_native_relay(server):
    server.terminate()
    try:
        server.wait(timeout=5)
    except subprocess.TimeoutExpired:
        server.kill()
        server.wait(timeout=5)


def retire(failures, owner, close):
    try:
        close()
    except Exception as failure:
        failures.append((owner, failure))


def has_membership_trace(args):
    return args.browser_viewer and args.browser_fault is None and args.late_signal is None and args.acceptance_delay_ms is None


def comparison_configuration(server, runtime):
    def scrub(room):
        comparable = room.copy()
        for name in ('endpoint', 'control'):
            url = urlsplit(room[name])
            comparable[name] = (url.scheme, url.hostname, url.username, url.password, url.path, url.query, url.fragment)
        for name in ('host_token', 'viewer_token', 'identity', 'key', 'session'):
            if name in comparable:
                comparable[name] = None
        return comparable

    comparable = scrub(runtime)
    if 'restart' in comparable:
        comparable['restart'] = scrub(runtime['restart'])
    payload = json.dumps({'server': server | {'port': None}, 'runtime': comparable}, sort_keys=True)
    return hashlib.sha256(payload.encode()).hexdigest()


def run(args, cancel=None, *, shared_host=False):
    clock = SpectatorCellClock()
    receipt = args.output / 'spectator-live.json'
    publish(receipt, {'passed': False, 'failure': 'in_progress'})
    evidence = attempt_evidence(args)
    cleanup_failures = []
    started_logs = []
    try:
        for name in LOGS:
            (args.output / name).unlink(missing_ok=True)
            started_logs.append(name)
        membership_log = args.output / spectator_membership.MEMBERSHIP_LOG
        membership_log.unlink(missing_ok=True)
        started_logs.append(membership_log.name)
        with clock.cleanup_scope() as scratch:
            if not shared_host:
                scratch.callback(retire, cleanup_failures, 'host_capacity', host_capacity.release)
                if not host_capacity.acquire_when_free('live-spectator-witness', 900,
                                                       check_cancel=cancel.refuse_cancelled if cancel else None):
                    raise ValueError('development host stayed busy before spectator witness')
            witness(args, evidence, cleanup_failures, scratch, clock, cancel)
        evidence['phase'] = 'cleanup'
        if cleanup_failures:
            raise cleanup_failures[0][1]
        evidence['phase'] = 'publication'
        clock.enter('receipt_preparation_us')
        evidence['logs'] = {name: digest(args.output / name) for name in LOGS
                            if name == 'server.log' or name.startswith('browser') == args.browser_viewer}
        if has_membership_trace(args):
            evidence['membership'] = spectator_membership.verify(args.output)
            evidence['logs'][membership_log.name] = digest(membership_log)
        if args.browser_viewer:
            evidence.update(clock.finish())
        report = {'passed': True, **{key: value for key, value in evidence.items() if key != 'phase'}}
        publish(receipt, report)
    except BaseException as failure:
        clock.enter('receipt_preparation_us')
        summary = {'passed': False, 'failure': str(failure) or type(failure).__name__, **evidence}
        if isinstance(failure, spectator_browser.BrowserFailure):
            if failure.phase:
                summary['browser_phase'] = failure.phase
            if failure.cleanup:
                cleanup_failures.insert(0, ('browser', failure.cleanup))
            if failure.observations:
                summary['browser_observations'] = failure.observations
        if getattr(failure, '__notes__', None):
            summary['diagnostics'] = failure.__notes__
        if cleanup_failures:
            summary['cleanup_failures'] = [{'owner': owner, 'failure': str(error)} for owner, error in cleanup_failures]
        summary['logs'] = {}
        for name in started_logs:
            path = args.output / name
            try:
                summary['logs'][name] = digest(path)
            except FileNotFoundError:
                pass
            except OSError as error:
                failure.add_note(f'could not hash {name}: {error}')
        if args.browser_viewer:
            summary.update(clock.finish())
        try:
            publish(receipt, summary)
        except Exception as error:
            failure.add_note(f'could not publish terminal spectator receipt: {error}')
        raise
    print(json.dumps({'passed': True, 'receipt': str(receipt), 'result': evidence['result']}), flush=True)
    return report


def witness(args, evidence, cleanup_failures, scratch, clock, cancel=None):
    if cancel is not None:
        cancel.refuse_cancelled()
    clock.enter('input_verification_us')
    data = load_manifest()
    sdk = data['sources']['sdk']
    server_pin = data['sources']['server']
    evidence.update(sdk_revision=sdk['revision'], server_revision=server_pin['revision'])
    offline = args.offline or args.browser_viewer
    sdk_archive = fetch(sdk['archive'], 'sdk.tar.gz', offline)
    server_archive = fetch(server_pin['archive'], 'server.tar.gz', offline)
    engine = resolve_engine(args.godot)
    engine_archive, engine_version = verify_engine(engine, data, offline)
    evidence['engine_version'] = engine_version
    server_binary = args.server.resolve()
    builder_files = {'builder': ROOT / 'scripts/reference/signalfish_build_server.py', 'fetch': ROOT / 'scripts/reference/fetch.py',
                     'pins': ROOT / 'docs/reference/pins.json', 'run': ROOT / 'scripts/reference/run.py',
                     'native_launcher': ROOT / 'scripts/reference/signalfish_live_probe.py', 'sdk_launcher': ROOT / 'scripts/reference/signalfish_probe.py',
                     'receipt_arguments': ROOT / 'scripts/reference/receipt_arguments.py', 'archive': server_archive}
    sources = {'addon': ROOT / 'addons/fortress_rollback', 'engine': engine, 'server': server_binary, 'sdk_archive': sdk_archive,
               'server_archive': server_archive, 'launcher': Path(__file__).resolve(), 'control': ROOT / 'scripts/reference/spectator_control.py',
               'pins': ROOT / 'docs/reference/pins.json', 'engine_archive': engine_archive,
               'python': Path(sys.executable).resolve(), 'build_receipt': args.build_receipt, 'build_log': args.build_receipt.parent / 'build.log',
               'host_capacity': ROOT / 'scripts/host_capacity.py', 'owned_process': ROOT / 'scripts/reference/owned_process.py'}
    sources.update({'build_' + name: path for name, path in builder_files.items()})
    if args.browser_viewer:
        sources.update({name: ROOT / 'scripts/reference' / name for name in spectator_browser.FILES})
        sources['browser_launcher'] = ROOT / 'scripts/reference/spectator_browser.py'
        sources['membership_verifier'] = ROOT / 'scripts/reference/spectator_membership.py'
        sources['phase_timings'] = ROOT / 'scripts/reference/browser/phase_timings.py'
        sources['browser_lifecycle'] = ROOT / 'scripts/reference/spectator_lifecycle.py'
        sources['browser_controller'] = ROOT / 'scripts/reference/browser/spectator.cjs'
        sources['browser_runner'] = ROOT / 'scripts/reference/browser/webrtc_runner.py'
        if args.acceptance_delay_ms is not None:
            sources['acceptance_controller'] = ROOT / 'scripts/reference/browser/spectator_acceptance.cjs'
        sources['import_freezer'] = ROOT / 'scripts/reference/browser/webrtc_import.py'
        sources['godot_smoke'] = ROOT / 'scripts/reference/godot_smoke.py'
        sources['web_templates'] = ROOT / 'scripts/reference/web_templates.py'
    for helper in ['engine_path.py', 'local_ownership.py', 'receipt_arguments.py', 'signalfish_live_probe.py', 'signalfish_probe.py', 'run.py']:
        sources['helper/' + helper] = ROOT / 'scripts/reference' / helper
    sources.update({name: ROOT / 'scripts/reference' / name for name in FILES})
    before = inventory(sources)
    evidence['sources'] = before
    server_before = evidence['server_source'] = source_inventory(args.server_source)
    build = json.loads(args.build_receipt.read_text())
    cargo = build_cargo(build)
    tool_paths = {'build_cargo': cargo, 'build_rustc': cargo.with_name('rustc')}
    sources.update(tool_paths)
    before.update(inventory(tool_paths))
    builder_hashes = {name: before['build_' + name] for name in [*builder_files, 'cargo', 'rustc']}
    validate_build_receipt(build, server_pin['revision'], server_before, before['server'], builder_hashes, before['build_log'])
    clock.enter('source_staging_us')
    scratch_dir = CACHE / 'scratch'
    scratch_dir.mkdir(parents=True, exist_ok=True)
    temporary = tempfile.TemporaryDirectory(prefix='spectator-live-', dir=scratch_dir)
    scratch.callback(retire, cleanup_failures, 'project', temporary.cleanup)
    project = Path(temporary.name)
    sdk_source = extract(sdk_archive, sdk, project / 'sdk')
    server_source = extract(server_archive, server_pin, project / 'server')
    clock.enter('input_verification_us')
    if source_inventory(server_source) != server_before:
        raise ValueError('server source differs from verified archive')
    clock.enter('source_staging_us')
    shutil.copytree(ROOT / 'addons/fortress_rollback', project / 'addons/fortress_rollback')
    shutil.copytree(sdk_source / 'addons/signal_fish', project / 'addons/signal_fish')
    for name in FILES + (spectator_browser.FILES if args.browser_viewer else []):
        shutil.copyfile(sources[name], project / name)
    (project / 'project.godot').write_text('config_version=5\n[rendering]\nrenderer/rendering_method="gl_compatibility"\n')
    clock.enter('server_startup_us')
    config = json.loads((server_source / 'config.example.json').read_text())
    selection = scratch.enter_context(socket.socket())
    with _RELAY_PORT_LOCK:
        selection.bind(('127.0.0.1', 0))
        port = selection.getsockname()[1]
    config['port'] = port
    config['session'].update(default_topology='relay', enable_webrtc=False, enable_direct=False, enable_ice_pregather=False)
    config['security']['allowed_apps'][0].update(app_id='fortress-live-relay', app_name='Local spectator witness', max_players_per_room=8,
                                               rate_limit_per_minute=100000)
    server_config = project / 'server-config.json'
    server_config.write_text(json.dumps(config))
    clock.enter('input_verification_us')
    authored_paths = {'addon': project / 'addons/fortress_rollback', 'sdk': project / 'addons/signal_fish',
                      **{name: project / name for name in FILES + (spectator_browser.FILES if args.browser_viewer else [])}}
    staged_authored = inventory(authored_paths)
    for name, value in staged_authored.items():
        if name.startswith('addon/') or name in FILES + spectator_browser.FILES:
            if before.get(name) != value:
                raise ValueError('copied witness source differs before import')
    if inventory({'sdk': sdk_source / 'addons/signal_fish'}) != {
            name: value for name, value in staged_authored.items() if name.startswith('sdk/')}:
        raise ValueError('copied SDK source differs before import')
    export_server = None
    template_artifacts = {}
    with clock.cleanup_scope() as resources:
        if args.browser_viewer:
            evidence['phase'] = 'export'
            arch = linux_architecture()
            template_name = f'Godot_v{engine_version}-stable_export_templates.tpz'
            template_artifacts[template_name] = data['artifacts'][template_name]
            evidence['template_artifacts'] = template_artifacts
            try:
                exported, browser_environment, browser_sources = spectator_browser.prepare(
                    project, engine, engine_version, data, arch, offline, args.output, authored_paths, staged_authored, evidence, clock, cancel=cancel)
            except Exception as failure:
                partial_export = project / 'export'
                if partial_export.is_dir():
                    try:
                        evidence['exported'] = inventory({'web_export': partial_export})
                    except (OSError, ValueError) as error:
                        failure.add_note(f'could not hash partial export: {error}')
                raise
            evidence['exported'] = inventory({'web_export': exported})
            sources.update(browser_sources)
            expanded = inventory(sources)
            if any(expanded.get(name) != value for name, value in before.items()):
                raise ValueError('spectator witness inputs changed during browser preparation')
            before = expanded
            evidence['sources'] = before
            evidence.pop('browser_tools', None)
            clock.enter('server_startup_us')
            with _RELAY_PORT_LOCK:
                export_server = spectator_browser.ExportServer(exported)
            resources.callback(retire, cleanup_failures, 'export', export_server.close)
            export_server.start()
        if cancel is not None:
            cancel.refuse_cancelled()
        evidence['phase'] = 'startup'
        clock.enter('server_startup_us')
        with _RELAY_PORT_LOCK:
            control = Control(allowed_origin=export_server.url if export_server else None,
                              player_count=3 if args.browser_fault in spectator_browser.COORDINATED_DROP else 2)
        resources.callback(retire, cleanup_failures, 'control', control.close)
        url = control.start()
        runtime = {'endpoint': f'ws://127.0.0.1:{port}/v3/ws', 'control': url, 'host_token': control.host_token,
                   'viewer_token': control.viewer_token, 'identity': secrets.token_hex(32), 'key': secrets.token_hex(32), 'browser_fault': args.browser_fault}
        if args.browser_fault in spectator_browser.REPLACEMENTS:
            runtime['browser_fault'] = spectator_browser.REPLACEMENTS[args.browser_fault]
            runtime['replacement'] = args.browser_fault.removesuffix('-replacement')
        if args.browser_viewer:
            runtime['session'] = secrets.token_hex(16)
            if args.late_signal:
                runtime['late_signal'] = args.late_signal
        restart_control = None
        if args.browser_fault == spectator_browser.LIFECYCLE:
            with _RELAY_PORT_LOCK:
                restart_control = Control(allowed_origin=export_server.url)
            resources.callback(retire, cleanup_failures, 'restart_control', restart_control.close)
            runtime['restart'] = {
                'endpoint': runtime['endpoint'], 'control': restart_control.start(), 'host_token': restart_control.host_token,
                'viewer_token': restart_control.viewer_token, 'identity': secrets.token_hex(32), 'key': secrets.token_hex(32),
                'session': secrets.token_hex(16), 'browser_fault': None,
            }
        runtime_path = project / 'runtime.json'
        runtime_path.write_text(json.dumps(runtime))
        runtime_path.chmod(0o600)
        clock.enter('input_verification_us')
        executed = {'addon': project / 'addons/fortress_rollback', 'sdk': project / 'addons/signal_fish',
                    **{name: project / name for name in FILES + (spectator_browser.FILES if args.browser_viewer else [])},
                    'project': project / 'project.godot', 'runtime': runtime_path, 'server_config': server_config}
        if args.browser_viewer:
            executed.update({'web_export': exported, 'scene': project / 'main.tscn', 'export_preset': project / 'export_presets.cfg'})
        frozen = inventory(executed)
        evidence['executed'] = frozen
        evidence.pop('exported', None)
        if args.browser_viewer:
            imported = freeze_after_import(authored_paths, staged_authored)
            evidence['authored_before_import'] = staged_authored
            evidence['generated_import_metadata'] = sorted(imported.keys() - staged_authored.keys())
            evidence['comparison_configuration_sha256'] = comparison_configuration(config, runtime)
        elif inventory(authored_paths) != staged_authored:
            raise ValueError('staged native sources changed')
        clock.enter('server_startup_us')
        environment = {'PATH': os.environ.get('PATH', ''), 'SIGNAL_FISH_CONFIG_JSON': json.dumps(config), 'RUST_LOG': 'error'}
        if has_membership_trace(args):
            environment['RUST_LOG'] = 'error,signal_fish_server::server::room_service=info'
        server_log = (args.output / 'server.log').open('wb')
        resources.callback(retire, cleanup_failures, 'relay_log', server_log.close)
        with _RELAY_PORT_LOCK:
            if cancel is not None:
                cancel.refuse_cancelled()
            selection.close()
            command = [str(server_binary)]
            if args.browser_viewer:
                server, token = owned_process.spawn(command, environment, stdout=server_log, stderr=subprocess.STDOUT)
                resources.callback(retire, cleanup_failures, 'relay', lambda: owned_process.finish(server, token))
            else:
                # The native probe supervisor terminates the shared process group.
                server = subprocess.Popen(command, env=environment, stdout=server_log, stderr=subprocess.STDOUT)
                resources.callback(retire, cleanup_failures, 'relay', lambda: retire_native_relay(server))
            wait_ready(server, port, check_cancel=cancel.refuse_cancelled if cancel is not None else None)
        evidence['phase'] = 'browser' if args.browser_viewer else 'native'
        clock.enter('browser_execution_us')
        if args.browser_viewer:
            result = spectator_browser.execute(
                runtime_path, export_server.url, browser_environment, args.output, control,
                args.browser_fault or args.late_signal, args.acceptance_delay_ms, restart_control=restart_control, cancel=cancel)
            if (not args.late_signal and args.browser_fault not in [*spectator_browser.ADMISSION_FAILURES, spectator_browser.LIFECYCLE,
                                                                      spectator_browser.COORDINATED_DROP[1]]
                    and (control.received < 1 or control.done is None)):
                raise ValueError('browser authenticated acceptance or completion missing')
        else:
            command = [str(engine), '--headless', '--path', str(project), '--script', 'res://signalfish_spectator_live.gd', '--', str(runtime_path)]
            if args.late_signal:
                command.append(args.late_signal)
            elif args.departure:
                command.append(args.departure)
            try:
                process = subprocess.run(command, capture_output=True, timeout=75)
            except subprocess.TimeoutExpired as failure:
                deadline = ValueError('live spectator process deadline')
                try:
                    (args.output / 'native.log').write_bytes((failure.stdout or b'') + (failure.stderr or b''))
                except OSError as error:
                    deadline.add_note(f'could not write native.log: {error}')
                raise deadline from failure
            if server.poll() is not None:
                raise ValueError('owned server exited during spectator witness')
            output = process.stdout + process.stderr
            (args.output / 'native.log').write_bytes(output)
            text = output.decode('utf-8')
            if args.departure:
                result = validate_departure(process.returncode, text, args.departure)
            else:
                result = validate_late_failure(process.returncode, text, args.late_signal) if args.late_signal else validate_result(process.returncode, text)
            if control.received < 1 or control.rejected < 2:
                raise ValueError('authenticated control or rejection controls missing')
        clock.enter('input_verification_us')
        evidence.update(phase='validation', result=result)
        if server.poll() is not None:
            raise ValueError('owned server exited during spectator witness')
        if before != inventory(sources) or frozen != inventory(executed) or source_inventory(args.server_source) != server_before:
            raise ValueError('live witness sources or runtime changed')
    clock.enter('input_verification_us')
    if cleanup_failures:
        evidence['phase'] = 'cleanup'
        raise cleanup_failures[0][1]
    if args.browser_fault in ['initial-state', 'room-identity']:
        spectator_browser.validate_no_acceptance(control)
    if before != inventory(sources) or frozen != inventory(executed) or source_inventory(args.server_source) != server_before:
        raise ValueError('live witness inputs changed before publication')
    evidence.update(template_artifacts=template_artifacts, control_accepts=control.received, control_rejections=control.rejected,
                    limitations=['Loopback test admission uses per-run bearer capabilities, not a production identity provider.',
                                 ('Exported Chromium seats and viewer use separate browser contexts and SDK sockets.' if args.browser_viewer else
                                  'Native single-process host/viewer with injected seated remote inputs.')])


if __name__ == '__main__':
    main()
