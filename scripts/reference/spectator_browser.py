"""Stage and own an exported spectator room with independent Chromium contexts."""
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import hashlib
import json
import os
import re
from pathlib import Path
import subprocess
import shutil
import tempfile
import threading
import time
import zipfile

import owned_process  # noqa: E402
from fetch import CACHE, ROOT, digest, fetch, prepare_zip
from godot_smoke import run
from signalfish_probe import inventory
from spectator_lifecycle import LIFECYCLE, validate_boundaries
from spectator_membership import MEMBERSHIP_LOG
from browser.phase_timings import browser_walls, duration
from browser.webrtc_import import freeze_after_import

FILES = ['spectator_browser_scene.gd', 'spectator_browser_host.gd', 'spectator_browser_player.gd',
         'spectator_browser_viewer.gd', 'spectator_browser_remote.gd', 'spectator_browser_replacement.gd', 'spectator_drop_witness.gd']


def browser_archives(data, version, arch, offline):
    from web_templates import web_template_archive

    templates_name = f'Godot_v{version}-stable_export_templates.tpz'
    templates = web_template_archive(data['artifacts'][templates_name], templates_name, offline, CACHE, fetch)
    browser_name = f"chromium-{data['browser']['chromium_revision']}-{arch}.zip"
    browser = fetch(data['artifacts'][browser_name], browser_name, offline)
    return templates, browser


def prepare(project, engine, version, data, arch, offline, output, authored_paths, authored_before, evidence, clock, *, cancel=None):
    clock.enter('browser_tool_preparation_us')
    templates, browser_archive = browser_archives(data, version, arch, offline)
    environment = os.environ.copy()
    environment['XDG_CACHE_HOME'] = str(project / 'engine-cache')
    environment['XDG_CONFIG_HOME'] = str(project / 'engine-config')
    environment['XDG_DATA_HOME'] = str(project / 'engine-data')
    for location in ('engine-cache', 'engine-config', 'engine-data'):
        (project / location).mkdir()
        (project / location / '.gdignore').touch()
    directory = Path(environment['XDG_DATA_HOME']) / 'godot/export_templates' / (version + '.stable')
    directory.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(templates) as package:
        for member in package.namelist():
            if Path(member).name.startswith('web_'):
                (directory / Path(member).name).write_bytes(package.read(member))
    browser_dir = CACHE / 'verified-browser' / arch
    browser_dir.mkdir(parents=True, exist_ok=True)
    prepare_zip(browser_archive, browser_dir)
    environment['FORTRESS_CHROMIUM_EXECUTABLE'] = str(browser_dir / data['browser']['chromium_executables'][arch])
    environment['FORTRESS_PLAYWRIGHT_PACKAGE'] = str(CACHE / 'browser/node_modules/@playwright/test')
    clock.enter('input_verification_us')
    registry = CACHE / 'browser/node_modules/playwright-core/browsers.json'
    if digest(registry) != data['browser']['browser_registry_sha256']:
        raise ValueError('spectator Playwright registry differs from pin')
    tools = {'templates': templates, 'template_installation': directory, 'browser_archive': browser_archive,
             'browser_registry': registry, 'browser_installation': browser_dir,
             'browser_executable': Path(environment['FORTRESS_CHROMIUM_EXECUTABLE']), 'node': Path(shutil.which('node')).resolve()}
    package = CACHE / 'browser/node_modules'
    tools.update({name: package / relative for name, relative in (
        ('playwright_test', '@playwright/test'), ('playwright', 'playwright'), ('playwright_core', 'playwright-core'))})
    environment['FORTRESS_NODE_EXECUTABLE'] = str(tools['node'])
    tool_inventory = evidence['browser_tools'] = inventory(tools)
    clock.enter('export_preparation_us')
    (project / 'project.godot').write_text('config_version=5\n[application]\nrun/main_scene="res://main.tscn"\n'
                                         '[rendering]\nrenderer/rendering_method="gl_compatibility"\n')
    (project / 'main.tscn').write_text('[gd_scene load_steps=2 format=3]\n'
                                      '[ext_resource type="Script" path="res://spectator_browser_scene.gd" id="1"]\n'
                                      '[node name="SpectatorWitness" type="Node"]\nscript = ExtResource("1")\n')
    (project / 'export_presets.cfg').write_text('[preset.0]\nname="Web"\nplatform="Web"\nrunnable=true\nexport_filter="all_resources"\ninclude_filter=""\nexclude_filter=""\n'
                                              '[preset.0.options]\nvariant/extensions_support=false\nvariant/thread_support=false\n')
    for extracted in ['sdk', 'server']:
        (project / extracted / '.gdignore').write_text('')
    base = [str(engine), '--headless', '--path', str(project)]
    run(base + ['--editor', '--import', '--quit'], environment, output / 'browser-import.log', cancel=cancel)
    clock.enter('input_verification_us')
    imported = freeze_after_import(authored_paths, authored_before)
    clock.enter('export_preparation_us')
    exported = project / 'export'
    exported.mkdir()
    run(base + ['--export-release', 'Web', str(exported / 'index.html')], environment, output / 'browser-export.log', cancel=cancel)
    clock.enter('input_verification_us')
    verified_sources = inventory(authored_paths)
    if imported != verified_sources or tool_inventory != inventory(tools):
        raise ValueError('exported spectator authored sources or tools changed during import/export')
    return exported, environment, tools



class ExportServer:
    def __init__(self, directory):
        class Handler(SimpleHTTPRequestHandler):
            def end_headers(self):
                self.send_header('Cross-Origin-Opener-Policy', 'same-origin')
                self.send_header('Cross-Origin-Embedder-Policy', 'require-corp')
                super().end_headers()

            def log_message(self, *_args):
                pass
        self.server = ThreadingHTTPServer(('127.0.0.1', 0), partial(Handler, directory=str(directory)))
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.url = 'http://127.0.0.1:' + str(self.server.server_port)

    def start(self):
        self.thread.start()

    def close(self):
        if self.thread.ident is not None:
            self.server.shutdown()
            self.thread.join(timeout=5)
        self.server.server_close()
        if self.thread.is_alive():
            raise ValueError('spectator export server did not stop')


def validate_no_acceptance(control):
    if control.accepted_once is not False or type(control.received) is not int or control.received != 0 or control.done is not None:
        raise ValueError('exported admission control accepted or completed playback')


# The pinned engines' web HTTPRequest occasionally reports its own completed control POST as
# net::ERR_ABORTED during result-phase bookkeeping, after the page consumed the HTTP 200 and
# published its result. Demonstrated on the page's /done and /viewer POSTs, paired with a
# passing result and with an intended rejection. One exact, result-paired artifact per report
# is acknowledged; every other request failure stays fatal.
DISPOSAL_ABORT_PATHS = ('/done', '/viewer')
DISPOSAL_ABORT = {'method': 'POST', 'resourceType': 'fetch', 'failure': 'net::ERR_ABORTED', 'phase': 'result'}
LATE_SIGNALS = ('spectator_join_failed', 'spectator_left', 'spectator_disconnected')
REPLACEMENTS = {role + '-replacement': role + '-departure' for role in ['host', 'viewer']}
COORDINATED_DROP = ('coordinated-drop', 'coordinated-drop-status-control')
ADMISSION_FAILURES = {'initial-state': 'browser initial-state binding', 'room-identity': 'browser room identity binding'}


def published_complete_result(result):
    """True when the page published a complete decision beside which a disposal
    abort is plausible: a passing result, or the demonstrated admission
    rejection that refused the offered state. A page that failed a playback
    step mid-run stays fatal; the zero-simulation evidence itself is enforced
    separately from the browser report's own state."""
    if not isinstance(result, dict) or type(result.get('passed')) is not bool:
        return False
    if result.get('errors') or []:
        return False
    if result['passed'] is True:
        return True
    return result.get('reason') in ADMISSION_FAILURES.values()


def acknowledge_disposal_abort(browser, control):
    if not isinstance(browser, dict) or browser.get('runnerFailurePhase') is not None:
        return browser
    failures = browser.get('requestFailures')
    if not isinstance(failures, list) or len(failures) != 1 or not isinstance(failures[0], dict):
        return browser
    if control.allowed_origin is None:
        # Without an export server no fetch can produce this probe's disposal artifact.
        return browser
    artifact = failures[0]
    expected = {'origin': control.origin, **DISPOSAL_ABORT}
    if any(type(artifact.get(key)) is not type(value) or artifact.get(key) != value for key, value in expected.items()):
        return browser
    if artifact.get('path') not in DISPOSAL_ABORT_PATHS:
        return browser
    if browser.get('errors') != ['browser request failed']:
        return browser
    if not published_complete_result(browser.get('result')):
        return browser
    browser['requestFailures'] = []
    browser['errors'] = []
    browser['acknowledged_disposal_abort'] = artifact
    return browser


def validate_fault(returncode, browser, seats_live, control, fault, stderr=''):
    if (stderr or type(returncode) is not int or returncode != 1 or seats_live is not True or type(browser) is not dict
        or browser.get('browser') != 'Chromium' or type(browser.get('version')) is not str or not browser['version']
            or browser.get('errors') != [] or type(browser.get('result')) is not dict):
        raise ValueError('exported admission control did not reach its intended rejection')
    result = browser['result']
    if result.get('passed') is not False or result.get('reason') != ADMISSION_FAILURES[fault] or result.get('errors') != []:
        raise ValueError('exported admission control did not reach its intended rejection')
    expected = {'compared': 0, 'frame': 0, 'simulations': 0, 'accept_pending': False, 'accept_delivered': False}
    observed = browser.get('state')
    if type(observed) is not dict or any(type(observed.get(key)) is not type(value) or observed[key] != value for key, value in expected.items()):
        raise ValueError('exported admission control performed acceptance or playback work')
    validate_no_acceptance(control)


def bounded_tail(path, limit=2048):
    """A bounded log tail so a failed cell names its evidence in the step output."""
    try:
        with path.open('rb') as stream:
            stream.seek(0, os.SEEK_END)
            stream.seek(max(stream.tell() - limit * 4, 0))
            return stream.read(limit * 4).decode('utf-8', errors='replace')[-limit:]
    except OSError:
        return ''


class BrowserFailure(ValueError):
    def __init__(self, message, phase=None, cleanup=None, observations=None):
        super().__init__(message)
        self.phase = phase
        self.cleanup = cleanup
        self.observations = observations


def parse_browser_report(output):
    try:
        report = json.loads(output)
    except ValueError:
        return None
    return report if type(report) is dict else None


def observer_cleanup(stderr):
    prefix = 'FORTRESS_SPECTATOR_CLOSE_ERROR '
    lines = stderr.splitlines(keepends=True)
    for index, line in enumerate(lines):
        if line.startswith(prefix):
            diagnostic = parse_browser_report(line.removeprefix(prefix))
            if diagnostic is None:
                continue
            reason, status = diagnostic.get('failure'), diagnostic.get('exit_before_close')
            if isinstance(reason, str) and reason and type(status) is int and status in (0, 1):
                return reason[:1024], status, ''.join(lines[:index] + lines[index + 1:])
    return None, None, stderr


def validate_observer_report(report, stdout, stderr, cleanup):
    if report is None:
        reason = ('exported spectator observer failed before reporting; inspect browser.log' if stderr and not stdout
                  else 'malformed exported spectator browser report')
        raise BrowserFailure(reason, cleanup=cleanup)
    if 'runnerFailurePhase' in report or 'runnerFailureMessage' in report:
        phase = report.get('runnerFailurePhase')
        reason = report.get('runnerFailureMessage')
        raise BrowserFailure(reason[:1024] if isinstance(reason, str) and reason else 'exported spectator observer reported a failure',
                             phase[:64] if isinstance(phase, str) else None, cleanup)


def page_failure(report, fault):
    errors = report.get('errors')
    if isinstance(errors, list) and errors and isinstance(errors[0], str) and errors[0]:
        return errors[0][:1024]
    result = report.get('result')
    if not isinstance(result, dict) or result.get('passed') is not False:
        return None
    reason = result.get('reason')
    expected = 'browser final audit' if fault in LATE_SIGNALS else ADMISSION_FAILURES.get(fault)
    if isinstance(reason, str) and reason and reason != expected:
        return reason[:1024]
    return None


def execute(runtime, url, environment, output, control, fault=None, acceptance_delay_ms=None, *, restart_control=None, cancel=None):
    """Include the bounded browser log tail in a failed qualification step."""
    options = {} if restart_control is None else {'restart_control': restart_control}
    if cancel is not None:
        options['cancel'] = cancel
    try:
        return _execute(runtime, url, environment, output, control, fault, acceptance_delay_ms, **options)
    except ValueError as failure:
        # Escaping doubles newlines, so clipping the front of the representation
        # could discard the failure line at the end of a log: keep the tail.
        browser = repr(bounded_tail(output / 'browser.log'))[-2048:]
        diagnostic = f'{failure}; browser.log tail: {browser}'
        reported = (BrowserFailure(diagnostic, failure.phase, failure.cleanup, failure.observations)
                    if isinstance(failure, BrowserFailure) else ValueError(diagnostic))
        for note in getattr(failure, '__notes__', ()):
            reported.add_note(note)
        raise reported from failure


def classify_browser_output(returncode, stderr, browser_output, control):
    """Parse one spectator observer report and name its rejection, if any.

    The observer exits nonzero when it counts any browser error, including the
    expected /done disposal abort, so exit code 1 is acceptable only for the
    exact acknowledged report; every other exit, any stderr and malformed
    output keep the original rejection.
    """
    return classify_browser_report(returncode, stderr, parse_browser_report(browser_output), control)


def classify_browser_report(returncode, stderr, candidate, control):
    failure = 'exported spectator failed; inspect browser.log'
    if stderr or candidate is None:
        return None, failure
    candidate.pop('acknowledged_disposal_abort', None)
    if type(returncode) is int and returncode == 1:
        acknowledge_disposal_abort(candidate, control)
    if returncode != 0 and 'acknowledged_disposal_abort' not in candidate:
        return candidate, failure
    return candidate, None


def _execute(runtime, url, environment, output, control, fault=None, acceptance_delay_ms=None, *, restart_control=None, cancel=None):
    controller = ROOT / "scripts/reference/browser/spectator.cjs"
    environment = {**environment, "FORTRESS_ACCEPT_DELAY_MS": str(acceptance_delay_ms or 0)}
    if fault is None and acceptance_delay_ms is None:
        environment['FORTRESS_SPECTATOR_MEMBERSHIP_OUTPUT'] = str((output / MEMBERSHIP_LOG).resolve())
    else:
        environment.pop('FORTRESS_SPECTATOR_MEMBERSHIP_OUTPUT', None)
    if acceptance_delay_ms is not None:
        controller = controller.with_name("spectator_acceptance.cjs")
    browser_log = output / 'browser.log'
    options = {} if cancel is None else {'cancel': cancel}
    with tempfile.TemporaryDirectory(dir=output, prefix='.phase-timings-') as temporary:
        timing_file = Path(temporary) / 'rooms.jsonl'
        environment['FORTRESS_SPECTATOR_TIMING_OUTPUT'] = str(timing_file)
        started = time.monotonic_ns()
        try:
            returncode, browser_output, stderr = owned_process.run_split(
                [environment['FORTRESS_NODE_EXECUTABLE'], str(controller), url, str(runtime)],
                environment, browser_log, 160 if fault == LIFECYCLE else 80, **options)
        except subprocess.TimeoutExpired:
            raise ValueError('exported spectator browser process deadline') from None
        finished = time.monotonic_ns()
        browser_us = (finished - started) // 1000
        log_error = None
        try:
            browser_log.write_text(browser_output + stderr)
        except OSError as error:
            log_error = error
        try:
            result = validate_observer_output(returncode, browser_output, stderr, control, fault, restart_control)
        except ValueError as failure:
            if log_error:
                failure.add_note(f'could not write browser.log: {log_error}')
            raise
        if log_error:
            raise log_error
        if not timing_file.is_file():
            raise ValueError('spectator browser phase timings missing')
        timings = [json.loads(line) for line in timing_file.read_text().splitlines()]
        if len(timings) != (2 if fault == LIFECYCLE else 1):
            raise ValueError('spectator browser phase room count differs')
        measured_us = room_us = 0
        page_lifetimes = []
        for timing in timings:
            if not isinstance(timing, dict) or set(timing) != {'browser', 'socket_wait_us', 'page_lifetimes_us'}:
                raise ValueError('spectator timing fields differ')
            pages = timing['page_lifetimes_us']
            if (not isinstance(pages, list) or len(pages) != (4 if fault in (*REPLACEMENTS, *COORDINATED_DROP) else 3)
                    or any(not isinstance(life, list) or len(life) != 2 or any(type(mark) is not int for mark in life)
                           or not started // 1000 <= life[0] < life[1] <= finished // 1000 for life in pages)):
                raise ValueError('spectator page lifetimes missing or outside the browser process')
            page_lifetimes.extend(pages)
            socket_waits = timing['socket_wait_us']
            if not isinstance(socket_waits, dict) or set(socket_waits) != {'viewer', 'seated'}:
                raise ValueError('spectator socket waits missing')
            browser_elapsed, room_elapsed = browser_walls(timing['browser'], 1)
            seated_wait = socket_waits['seated']
            if (seated_wait is None) != (fault in ADMISSION_FAILURES):
                raise ValueError('spectator seated socket wait differs from the admission mode')
            waits = [duration(socket_waits['viewer'])]
            if seated_wait is not None:
                waits.append(duration(seated_wait))
            if max(waits) > room_elapsed:
                raise ValueError('spectator socket wait exceeds the room wall')
            measured_us += browser_elapsed
            room_us += room_elapsed
        if measured_us > browser_us:
            raise ValueError('spectator browser phases exceed the measured process wall')
    result['phase_timings'] = {'wall_us': browser_us, 'summed_room_us': room_us,
                               'browsers': [timing['browser'] for timing in timings],
                               'room_socket_wait_us': [timing['socket_wait_us'] for timing in timings], 'page_lifetimes_us': page_lifetimes}
    return result


def validate_observer_output(returncode, browser_output, stderr, control, fault, restart_control):
    report = parse_browser_report(browser_output)
    cleanup, previous_status, diagnostics = observer_cleanup(stderr)
    validate_observer_report(report, browser_output, diagnostics, cleanup)
    status = previous_status if cleanup else returncode
    try:
        result = validate_browser_execution(status, diagnostics, report, control, fault, restart_control)
    except BrowserFailure as failure:
        if cleanup:
            if fault == LIFECYCLE and set(report) == {'expired'} and failure.phase == 'restarted':
                raise BrowserFailure(cleanup, 'expired/cleanup', cleanup, failure.observations) from failure
            raise BrowserFailure(str(failure), failure.phase, cleanup, failure.observations) from failure
        raise
    except ValueError as failure:
        reason = page_failure(report, fault)
        if not reason and cleanup and diagnostics.strip():
            reason = diagnostics.strip().splitlines()[0][:1024]
        if reason or cleanup:
            raise BrowserFailure(reason or str(failure), 'result', cleanup) from failure
        raise
    if cleanup:
        phase = 'restarted/cleanup' if fault == LIFECYCLE else 'cleanup'
        raise BrowserFailure(cleanup, phase, cleanup)
    return result


def validate_browser_execution(returncode, stderr, candidate, control, fault, restart_control=None):
    if fault == LIFECYCLE:
        return validate_lifecycle(returncode, stderr, candidate, control, restart_control)
    browser, failure = classify_browser_report(returncode, stderr, candidate, control)
    if fault in ['initial-state', 'room-identity']:
        if browser is None:
            raise ValueError(failure)
        seats = browser.get('seats')
        live = (isinstance(seats, dict) and seats.get('hostLive') is True and seats.get('remoteLive') is True)
        validate_fault(returncode, browser, live, control, fault, stderr)
        return {'fault': fault, 'rejected': True, 'viewer': browser}
    if fault in LATE_SIGNALS:
        return validate_late_failure(returncode, browser, control, fault, stderr)
    if fault in COORDINATED_DROP:
        return validate_coordinated_drop(returncode, browser, control, fault, stderr, failure)
    if failure is not None:
        raise ValueError(failure)
    seats = browser.pop('seats', None)
    departure_fault = REPLACEMENTS.get(fault, fault)
    validate_seats(seats, departure_fault)
    host = seats['host']
    if departure_fault == 'host-departure':
        departure = {**host, 'socket_closed': seats['socketsClosed'],
                     'remote_host_departure_observed': seats['remote'].get('remote_host_departure_observed')}
        validate_host_departure(departure, browser)
    elif departure_fault == 'viewer-departure':
        validate_departure(host, browser)
    else:
        validate(host, browser)
    if fault in REPLACEMENTS:
        validate_replacement(browser, seats, control, fault.removesuffix('-replacement'))
    return {'host': host, 'remote': seats['remote'], 'viewer': browser, 'seated_sockets_closed': seats['socketsClosed']}


def validate_lifecycle(returncode, stderr, rooms, control, restart_control):
    acknowledged = False
    observations = {}
    for label, inspection in [('expired', control), ('restarted', restart_control)]:
        report = rooms.get(label)
        try:
            if not isinstance(report, dict):
                raise BrowserFailure('missing exported spectator lifecycle verdict')
            validate_observer_report(report, '', '', None)
            report.pop('acknowledged_disposal_abort', None)
            if returncode == 1 and report.get('errors') and inspection is not None:
                acknowledge_disposal_abort(report, inspection)
                acknowledged |= 'acknowledged_disposal_abort' in report
            if (report.get('browser') != 'Chromium' or type(report.get('version')) is not str or not report['version']
                    or report.get('errors') != []):
                raise BrowserFailure(page_failure(report, LIFECYCLE) or 'invalid exported spectator lifecycle verdict')
            if not isinstance(report.get('result'), dict) or report['result'].get('passed') is not True:
                raise BrowserFailure(page_failure(report, LIFECYCLE) or 'exported spectator lifecycle page did not pass')
            seats = report.get('seats')
            validate_seats(seats, LIFECYCLE if label == 'expired' else None)
            if label == 'expired':
                observations[label] = {'validation': 'observer_and_seats', 'report': report}
            else:
                validate(seats['host'], report)
        except ValueError as failure:
            phase = f'{label}/{failure.phase}' if isinstance(failure, BrowserFailure) and failure.phase else label
            raise BrowserFailure(str(failure), phase, observations=observations) from failure
    if stderr or set(rooms) != {'expired', 'restarted'} or (returncode != 0 and (returncode != 1 or not acknowledged)):
        reason = stderr.strip().splitlines()[0][:1024] if stderr.strip() else 'exported spectator lifecycle failed; inspect browser.log'
        raise BrowserFailure(reason, 'lifecycle', observations=observations)
    expired, restarted = rooms['expired'], rooms['restarted']
    try:
        validate_boundaries(expired, restarted, expired['seats'], restarted['seats'], control, restart_control)
    except ValueError as failure:
        raise BrowserFailure(str(failure), 'lifecycle', observations=observations) from failure
    return rooms


def validate_replacement(browser, seats, control, role):
    replacement = browser.get('replacement')
    if type(replacement) is not dict or replacement.get('role') != role:
        raise ValueError('missing replacement room observation')
    original, joined, row = (replacement.get(key) for key in ['original', 'joined', 'row'])
    if any(type(value) is not dict for value in [original, joined, row]):
        raise ValueError('missing actual replacement identities or row')
    uuid = re.compile(r'[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}')
    if (any(type(value) is not str or uuid.fullmatch(value) is None for value in
            [original.get('room'), original.get('host'), original.get('viewer'), joined.get('uuid')])
            or len({original['host'], original['viewer'], joined['uuid']}) != 3
            or joined.get('room') != original['room'] or joined.get('seated') is not (role == 'host')
            or type(control.admission) is not dict or type(control.room) is not dict
            or any(original[key] != control.admission.get(key) for key in ['room', 'host', 'viewer'])
            or joined.get('code') != control.room.get('code') or control.viewer != {'viewer': original['viewer']}):
        raise ValueError('replacement used a different room or an original identity')
    path = '/room' if role == 'host' else '/viewer'
    if (replacement.get('firstRejection') != {'path': path, 'status': 409, 'error': 'occupied'}
            or replacement.get('admission') != {'status': 400, 'error': 'invalid_admission', 'selected': original}
            or replacement.get('replayedAccept') != {'status': 403, 'error': 'wrong_lifetime'}
            or replacement.get('takeEmpty') is not (True if role == 'host' else None)
            or type(control.received) is not int or control.received != 1 or control.rejected != 3
            or control.accept is not None or control.done != {'complete': True}):
        raise ValueError('missing exact stale replacement control rejection')
    sender = joined['uuid'] if role == 'host' else original['host']
    if (type(row.get('frame')) is not int or row['frame'] != browser['result']['frame']
            or row.get('sender') != sender or type(row.get('sha256')) is not str or re.fullmatch(r'[0-9a-f]{64}', row['sha256']) is None
            or replacement.get('survivorsLive') is not True or replacement.get('socketClosed') is not True
            or replacement.get('liveAudited') is not True):
        raise ValueError('missing original buffered row replay and replacement teardown')
    seated = seats['remote' if role == 'host' else 'host']
    confirmed = seated.get('replacement_confirmed')
    if type(confirmed) is not int or confirmed != (19 if role == 'host' else 16):
        raise ValueError('missing original seated confirmation after replacement')
    if role == 'host' and seated.get('replacement_uuid') != joined['uuid']:
        raise ValueError('surviving seat did not observe the rejected replacement member')


def validate_coordinated_drop(returncode, browser, control, fault, stderr, failure):
    negative = fault == COORDINATED_DROP[1]
    if (stderr or browser is None or browser.get('runnerFailurePhase') is not None
            or browser.get('errors') != [] or (negative and returncode != 1)
            or (not negative and failure is not None)):
        raise ValueError('coordinated drop browser did not reach the expected verdict')
    seats = browser.get('seats')
    validate_seats(seats, fault)
    host, remote, departing = (seats[role] for role in ('host', 'remote', 'departing'))
    slot = departing.get('slot')
    if (type(slot) is not int or sorted([host['slot'], remote['slot'], slot]) != [0, 1, 2]
            or departing.get('passed') is not True or departing.get('frames') != 7 or departing.get('confirmed') != 6
            or seats.get('silentSeatLive') is not True or seats.get('silentSeatClosed') is not True):
        raise ValueError('coordinated drop did not preserve the silent SDK seat')
    canonical = drop_canonical_state(slot, include_status=True)
    for survivor, other in ((host, remote), (remote, host)):
        if any(survivor.get(key) != value for key, value in
               {'drop_frame': 6, 'departing_slot': slot, 'canonical': canonical}.items()):
            raise ValueError('survivor did not prove the certified cut and original final state')
        verify_drop_relay(survivor.get('drop_wire'), other.get('player_uuid'), slot)
    if sorted(row['drop_wire']['role'] for row in (host, remote)) != [0, 1]:
        raise ValueError('survivors did not exchange the certificate and commit')
    viewer = browser.get('result')
    expected = {'passed': not negative, 'frames': 48, 'compared': 48, 'viewer_seated': False, 'departing_slot': slot,
                'coordinated_drop_wire_rows': 7 if negative else 48, 'wire_status_mismatches': 41 if negative else 0,
                'first_status_mismatch': 7 if negative else -1, 'first_state_mismatch': 8 if negative else -1}
    if (not isinstance(viewer, dict) or any(type(viewer.get(key)) is not type(value) or viewer[key] != value
                                            for key, value in expected.items())
            or browser.get('viewerSocketClosed') is not True or control.received < 1):
        raise ValueError('viewer did not prove the original carried rows or the exact status rejection')
    if negative:
        if (viewer.get('reason') != 'coordinated drop status mismatch' or viewer.get('errors') != []
                or control.done is not None or browser.get('donePostCount') != 0
                or viewer.get('canonical') != drop_canonical_state(slot, include_status=False)):
            raise ValueError('coordinated drop status control did not falsify playback')
    elif viewer.get('canonical') != canonical or control.done is None or browser.get('donePostCount') != 1:
        raise ValueError('coordinated drop viewer missed the original canonical state or clean END')
    return {'host': host, 'remote': remote, 'departing': departing, 'viewer': browser, 'seated_sockets_closed': seats['socketsClosed']}


def drop_canonical_state(slot, *, include_status):
    sums = [0, 0, 0]
    for player in range(3):
        for frame in range(48):
            source = min(frame, 6) if player == slot else frame
            sample = (source * [3, 7, 5][player]) % 8 + 1
            marker = 256 if include_status and player == slot and frame >= 7 else 0
            sums[player] += (sample + marker) * (frame + 1)
    return b''.join(value.to_bytes(8, 'little') for value in (48, *sums)).hex()


def verify_drop_relay(receipt, other_uuid, departed_slot):
    if (not isinstance(receipt, dict) or type(receipt.get('role')) is not int or receipt['role'] not in (0, 1)
            or not isinstance(other_uuid, str) or receipt.get('sender') != other_uuid
            or not isinstance(receipt.get('payload'), str) or not re.fullmatch(r'[0-9a-f]{202,2048}', receipt['payload'])
            or len(receipt['payload']) % 2 or type(receipt.get('operation')) is not int):
        raise ValueError('coordinated drop relay receipt is malformed')
    packet = bytes.fromhex(receipt['payload'])
    required = (2, 2) if receipt['role'] == 1 else (4, 0)
    if (packet[:8] != b'FRGP\x03\x00\x0c\x00' or packet[24:32] != hashlib.sha256(other_uuid.encode()).digest()[:8]
            or tuple(packet[44:46]) != required or int.from_bytes(packet[52:56], 'little') != receipt['operation']
            or int.from_bytes(packet[64:68], 'little', signed=True) != 6
            or f"{int.from_bytes(packet[76:84], 'little'):016x}" != receipt.get('digest')
            or int.from_bytes(packet[90:94], 'little') != 3 or packet[94] != departed_slot):
        raise ValueError('coordinated drop relay packet differs from the agreed cut')


def validate_seats(seats, fault):
    if not isinstance(seats, dict) or seats.get('socketsClosed') is not True:
        raise ValueError('missing independent seated socket teardown')
    frames = 20 if fault == 'host-departure' else 48
    slots = []
    for role in ['host', 'remote']:
        row = seats.get(role)
        expected = {'passed': True, 'frames': frames, 'seated_rows': frames, 'seated_players': 3 if fault in COORDINATED_DROP else 2, 'confirmed': frames - 1}
        if not isinstance(row, dict) or any(type(row.get(key)) is not type(value) or row[key] != value for key, value in expected.items()):
            raise ValueError('missing verified seated history: ' + role)
        receives, slot = row.get('seated_relay_receives'), row.get('slot')
        if type(receives) is not int or receives < 1 or type(slot) is not int:
            raise ValueError('missing admitted seated traffic or slot: ' + role)
        slots.append(slot)
    if fault not in COORDINATED_DROP and sorted(slots) != [0, 1]:
        raise ValueError('seated browser players did not cover distinct agreed slots')
    if seats['host'].get('exact_first_row_retry') is not True or seats['host'].get('exact_first_seated_retry') is not True:
        raise ValueError('missing exact spectator or seated retry')


def validate(host, browser, *, passed=True):
    if not isinstance(host, dict) or not isinstance(browser, dict) or not isinstance(browser.get('result'), dict):
        raise ValueError('missing exported spectator result')
    viewer = browser['result']
    for row, expected in [(host, {'passed': True, 'frames': 48, 'seated_players': 2, 'confirmed': 47}),
                          (viewer, {'passed': passed, 'frames': 48, 'compared': 48, 'viewer_seated': False, 'paused_turns': 12})]:
        for key, value in expected.items():
            if type(row.get(key)) is not type(value) or row[key] != value:
                raise ValueError('incomplete exported spectator evidence: ' + key)
    if type(host.get('host_rollbacks')) is not int or host['host_rollbacks'] < 1:
        raise ValueError('exported witness lacks host rollback')
    if (type(viewer.get('viewer_binary_receives')) is not int or viewer['viewer_binary_receives'] < 1
            or type(viewer.get('paused_rows')) is not int or viewer['paused_rows'] < 2
            or type(viewer.get('catchup_steps')) is not int or not 2 <= viewer['catchup_steps'] <= 4
            or browser.get('browser') != 'Chromium' or type(browser.get('version')) is not str or not browser['version'] or browser.get('errors') != []):
        raise ValueError('missing physical browser playback evidence')


def validate_late_failure(returncode, browser, control, signal, stderr):
    if (stderr or type(returncode) is not int or returncode != 1 or type(browser) is not dict
            or browser.get('runnerFailurePhase') is not None or browser.get('requestFailures') != []
            or browser.get('viewerSocketClosed') is not True):
        raise ValueError('exported late SDK control missed its rejection or socket teardown')
    if type(browser.get('donePostCount')) is not int or browser['donePostCount'] != 0:
        raise ValueError('exported late SDK control attempted a completion POST')
    seats = browser.get('seats')
    validate_seats(seats, None)
    host = seats['host']
    validate(host, browser, passed=False)
    viewer = browser['result']
    errors = [] if signal == 'spectator_disconnected' else [signal]
    relay_code = 2 if signal == 'spectator_left' else 0  # FortressSignalFishRelayTypes.Code
    if (viewer.get('reason') != 'browser final audit' or viewer.get('errors') != errors
            or viewer.get('canonical_final') is not True or viewer.get('socket_live_at_rejection') is not True
            or type(viewer.get('relay_code')) is not int or viewer['relay_code'] != relay_code):
        raise ValueError('exported late SDK control failed outside the intended final drain')
    if signal == 'spectator_disconnected' and (host.get('late_viewer_disconnection') is not True
                                             or type(host.get('late_viewer_departure_frame')) is not int
                                             or host['late_viewer_departure_frame'] != 48):
        raise ValueError('exported late spectator_disconnected did not stop host publication')
    identities = [host.get('selected_host'), host.get('selected_viewer')]
    if (any(type(identity) is not str or not identity for identity in identities) or identities[0] == identities[1]
            or identities != [viewer.get('selected_host'), viewer.get('selected_viewer')]):
        raise ValueError('exported late SDK control lost the selected host or viewer identity')
    if control.accepted_once is not True or type(control.received) is not int or control.received != 1 or control.done is not None:
        raise ValueError('exported late SDK control lost ACCEPT or acknowledged completion')
    return {'late_signal': signal, 'rejected': True, 'browser_exit_code': returncode, 'host': host, 'remote': seats['remote'],
            'viewer': browser, 'seated_sockets_closed': seats['socketsClosed']}


def validate_departure(host, browser):
    if type(host) is not dict or type(browser) is not dict or type(browser.get('result')) is not dict:
        raise ValueError('missing exported physical departure evidence')
    viewer = browser['result']
    expected_host = {'passed': True, 'frames': 48, 'seated_players': 2, 'confirmed': 47,
                     'viewer_departure_observed': True, 'publication_stopped': True, 'host_frame_at_departure': 20, 'host_resumed_frame': 20}
    expected_viewer = {'passed': True, 'departure': 'viewer', 'socket_departed': True, 'playback_stopped': True, 'viewer_seated': False}
    for row, expected in [(host, expected_host), (viewer, expected_viewer)]:
        for key, value in expected.items():
            if type(row.get(key)) is not type(value) or row[key] != value:
                raise ValueError('incomplete exported physical departure evidence: ' + key)
    for key in ['frame', 'compared', 'buffered_rows', 'simulations_before', 'simulations_after']:
        if type(viewer.get(key)) is not int:
            raise ValueError('invalid exported physical departure observation: ' + key)
    if (not 8 <= viewer['frame'] < 20 or viewer['compared'] != viewer['frame'] or viewer['buffered_rows'] < 2
            or viewer['simulations_before'] != viewer['frame'] or viewer['simulations_after'] != viewer['simulations_before']
            or type(host.get('host_rollbacks')) is not int or host['host_rollbacks'] < 1
            or browser.get('departureClosed') is not True or browser.get('browser') != 'Chromium'
            or type(browser.get('version')) is not str or not browser['version'] or browser.get('errors') != []):
        raise ValueError('exported physical departure lacks paused history or canonical continuation')


def validate_host_departure(host, browser):
    if type(host) is not dict or type(browser) is not dict or type(browser.get('result')) is not dict:
        raise ValueError('missing exported selected-host departure evidence')
    viewer = browser['result']
    expected_host = {'passed': True, 'departure': 'host', 'frames': 20, 'confirmed': 19, 'socket_closed': True,
                     'remote_host_departure_observed': True, 'publication_stopped': True}
    expected_viewer = {'passed': True, 'departure': 'host', 'socket_departed': False, 'selected_host_departed': True,
                       'playback_stopped': True, 'viewer_seated': False}
    for row, expected in [(host, expected_host), (viewer, expected_viewer)]:
        for key, value in expected.items():
            if type(row.get(key)) is not type(value) or row[key] != value:
                raise ValueError('incomplete exported selected-host departure evidence: ' + key)
    for key in ['frame', 'compared', 'buffered_rows', 'simulations_before', 'simulations_after', 'viewer_binary_receives']:
        if type(viewer.get(key)) is not int:
            raise ValueError('invalid exported selected-host departure observation: ' + key)
    if (type(host.get('viewer_paused_frame')) is not int or host['viewer_paused_frame'] != viewer['frame']
            or not 8 <= viewer['frame'] < 20 or viewer['compared'] != viewer['frame'] or viewer['buffered_rows'] < 2
            or viewer['simulations_before'] != viewer['frame'] or viewer['simulations_after'] != viewer['simulations_before']
            or viewer['viewer_binary_receives'] < 1 or type(host.get('host_rollbacks')) is not int or host['host_rollbacks'] < 1
            or browser.get('departureClosed') is not False or browser.get('browser') != 'Chromium'
            or type(browser.get('version')) is not str or not browser['version'] or browser.get('errors') != []):
        raise ValueError('exported selected-host departure lacks buffered canonical history or independent socket evidence')
