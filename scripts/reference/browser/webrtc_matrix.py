"""Pinned browser identities for the real exported transport witness."""
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import zipfile

from fetch import CACHE, digest, fetch

PAIRS = {'chromium': ('chromium', 'chromium'), 'firefox': ('firefox', 'firefox'),
         'chromium-firefox': ('chromium', 'firefox'), 'webkit': ('webkit', 'webkit')}


def validate_identity(result, pair, versions):
    preferences = {'webgl.force-enabled': True, 'webgl.disabled': False, 'toolkit.shutdown.fastShutdownStage': 0} if 'firefox' in pair else None
    expected = [{'name': name, 'version': versions[name]} for name in pair]
    if (not isinstance(result, dict) or result.get('browsers') != expected
            or result.get('firefox_preferences') != preferences
            or (preferences is not None and any(type(result['firefox_preferences'][key]) is not type(value) for key, value in preferences.items()))
            or result.get('browser') != '/'.join(pair) or result.get('version') != expected[0]['version']):
        raise ValueError('browser process identities differ from the selected pinned pair')
    for record in result.get('records', []):
        peers = record.get('peers', [])
        if result.get('dropDonorProcess') is True:
            closed = record.get('donorHistory', {}).get('donor_index')
            if type(closed) is not int or closed not in (0, 1) or len(peers) != 2:
                raise ValueError('closed donor browser allocation differs')
            indexed = zip((index for index in range(3) if index != closed), peers)
        else:
            indexed = enumerate(peers)
        for index, peer in indexed:
            if result.get('dropDonorProcess') is True and (type(peer.get('page_index')) is not int or peer['page_index'] != index):
                raise ValueError('surviving donor-room browser allocation differs')
            display = peer.get('display')
            if pair[index % 2] == 'firefox':
                if (not isinstance(display, dict) or display.get('x') != 80 * index or type(display.get('x')) is not int
                        or display.get('y') != 0 or type(display.get('y')) is not int
                        or any(type(display.get(key)) is not int or not 1 <= display[key] <= 32768
                               for key in ('width', 'height', 'screen_width', 'screen_height'))
                        or display['width'] < 81 or display['screen_width'] <= display['x']):
                    raise ValueError('Firefox window visibility evidence invalid')
            elif display is not None:
                raise ValueError('non-Firefox endpoint cannot claim Firefox window placement')
            if peer.get('browser') != pair[index % 2]:
                raise ValueError('peer browser allocation differs from the selected pair')


def seed_firefox_runtime_lock(installation):
    # Firefox leaves this empty regular file after clean exit. Hash it from the
    # initial installation inventory instead of excluding runtime paths later.
    lock = installation / 'firefox/.parentlock'
    if installation.is_symlink() or lock.parent.is_symlink():
        raise ValueError('Firefox runtime lock parent must not be symlinked')
    try:
        with lock.open('xb'):
            pass
    except FileExistsError as failure:
        raise ValueError('Firefox runtime lock unexpectedly present in fresh archive') from failure


def prepare_firefox(pins, arch, offline, sources, environment, installation=None):
    if not os.environ.get('DISPLAY'):
        raise ValueError('Firefox WebGL witness requires DISPLAY; launch with xvfb-run -a')
    name = f"firefox-{pins['browser']['firefox_revision']}-ubuntu24.04-{arch}.zip"
    archive = fetch(pins['artifacts'][name], name, offline)
    # This archive is built for Ubuntu 24.04; fail explicitly on unsupported hosts.
    release = Path('/etc/os-release').read_text()
    if 'ID=ubuntu\n' not in release or 'VERSION_ID="24.04"' not in release:
        raise ValueError('pinned Firefox witness requires Ubuntu 24.04')
    installation = CACHE / 'webrtc-firefox' / arch if installation is None else Path(installation)
    if installation.exists():
        shutil.rmtree(installation)
    with zipfile.ZipFile(archive) as package:
        package.extractall(installation)
        for member in package.infolist():
            if not member.is_dir():
                (installation / member.filename).chmod((member.external_attr >> 16) & 0o777 or 0o644)
    seed_firefox_runtime_lock(installation)
    sources.update(firefox_archive=archive, firefox_installation=installation,
                   firefox_executable=installation / 'firefox/firefox')
    xdotool = shutil.which('xdotool')
    if xdotool is None:
        raise ValueError('Firefox WebGL witness requires xdotool for owned window placement')
    sources['xdotool'] = Path(xdotool).resolve()
    environment['FORTRESS_XDOTOOL_EXECUTABLE'] = str(sources['xdotool'])
    environment['FORTRESS_FIREFOX_EXECUTABLE'] = str(sources['firefox_executable'])


def prepare_webkit(pins, sources, environment, *, node_modules=None):
    if not environment.get('DISPLAY'):
        raise ValueError('WebKit witness requires DISPLAY; launch with xvfb-run -a')
    release = Path('/etc/os-release').read_text()
    if 'ID=ubuntu\n' not in release or 'VERSION_ID="24.04"' not in release:
        raise ValueError('WebKit witness requires Ubuntu 24.04')
    module = (CACHE / 'browser/node_modules' if node_modules is None else node_modules) / 'playwright-webkit'
    if module.is_symlink():
        raise ValueError('executed WebKit package is symlinked')
    package_manifest = module / 'package.json'
    if not package_manifest.is_file() or package_manifest.is_symlink():
        raise ValueError('WebKit package manifest missing or symlinked; install the locked browser packages')
    installed = json.loads(package_manifest.read_text())
    locked = json.loads(sources['browser_lock'].read_text())['packages'][f'node_modules/{module.name}']
    if not isinstance(installed, dict) or any(installed.get(field) != locked[field] for field in ('name', 'version')):
        raise ValueError('installed WebKit package name or version differs from the lock')
    registry_path = module / 'browsers.json'
    if not registry_path.is_file() or registry_path.is_symlink() or digest(registry_path) != pins['browser']['webkit_registry_sha256']:
        raise ValueError('WebKit registry digest differs from the pin; install the locked browser packages')
    registry = json.loads(registry_path.read_text())
    webkit = next(browser for browser in registry['browsers'] if browser['name'] == 'webkit')
    if webkit['revision'] != pins['browser']['webkit_revision']:
        raise ValueError('WebKit registry revision differs from the pin')
    environment['FORTRESS_PLAYWRIGHT_PACKAGE'] = str(module)
    executable = Path(subprocess.check_output([str(sources['node']), '-p',
        'require(process.env.FORTRESS_PLAYWRIGHT_PACKAGE).webkit.executablePath()'],
        env=environment, text=True, timeout=10).strip())
    if (executable.parent.name != 'webkit-' + webkit['revision'] or executable.name != 'pw_run.sh'
            or not (executable.parent / 'INSTALLATION_COMPLETE').is_file() or not os.access(executable, os.X_OK)):
        raise ValueError('install the pinned WebKit bundle with the playwright-webkit CLI')
    sources.update(webkit_package_manifest=package_manifest, webkit_registry=registry_path, webkit_executable=executable)
    environment['FORTRESS_WEBKIT_EXECUTABLE'] = str(executable)
    return webkit['browserVersion']


def webkit_gtk_inputs(executable):
    # The headed Playwright wrapper dispatches into minibrowser-gtk. Inventory
    # the shipped library links by their logical name and resolved bytes.
    gtk = executable.parent / 'minibrowser-gtk'
    if gtk.is_symlink() or not os.access(gtk / 'bin/MiniBrowser', os.X_OK):
        raise ValueError('pinned WebKit GTK MiniBrowser executable missing')
    root = gtk.resolve()
    inputs = {}
    for entry in gtk.rglob('*'):
        target = entry.resolve(strict=True)
        if not target.is_relative_to(root) or (entry.is_symlink() and target.is_dir()):
            raise ValueError('WebKit GTK link cannot be inventoried inside its bundle')
        if target.is_file():
            inputs['webkit_gtk/' + entry.relative_to(gtk).as_posix()] = target
    return inputs


def validate_webkit_gtk_pin(pins, arch, inventory):
    runtime = {name: value for name, value in inventory.items() if name == 'webkit_executable' or name.startswith('webkit_gtk/')}
    serialized = json.dumps(runtime, sort_keys=True, separators=(',', ':')).encode()
    actual = sha256(serialized).hexdigest()
    if actual != pins['browser']['webkit_gtk_runtime_sha256'][arch]:
        raise ValueError(f'published WebKit GTK runtime digest differs for {arch}')
    return actual


def validate_webkit_gtk_inputs(executable, expected):
    if webkit_gtk_inputs(executable) != expected:
        raise ValueError('WebKit GTK file inventory changed during execution')


def webkit_runtime_version(output):
    versions = [line for line in output.splitlines() if line.startswith('WebKitGTK ')]
    if len(versions) != 1 or not re.fullmatch(r'WebKitGTK [0-9]+\.[0-9]+\.[0-9]+(?: \([^()]+\))?', versions[0]):
        raise ValueError('WebKit GTK executable did not report one native version')
    return versions[0]
