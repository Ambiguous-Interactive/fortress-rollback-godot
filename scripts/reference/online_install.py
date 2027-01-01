#!/usr/bin/env python3
"""Create a standalone example project; development tooling stays in this checkout."""
import argparse
from contextlib import contextmanager
import gzip
import hashlib
import io
import json
import os
import shutil
import sys
import tarfile
import tempfile
import unicodedata
import zlib
from pathlib import Path
import fetch

ROOT = Path(__file__).resolve().parents[2]
NATIVE = ROOT / 'experiments/gdextension'
if str(NATIVE) not in sys.path:
    sys.path.insert(0, str(NATIVE))

from export import ARCH, HOST  # noqa: E402
from native_archive import (  # noqa: E402
    MAX_ARCHIVE_BYTES,
    MAX_ENTRIES,
    MAX_MEMBER_BYTES,
    MAX_UNCOMPRESSED_BYTES,
    _canonical_name,
    _check_symlink_components,
    _manifest_sections,
    _validate_target_libraries,
    extract_files,
    validate_archive,
)

TARGETS = ('web', 'linux', 'macos', 'windows')
EXTENSION = 'res://addons/fortress_native/fortress.gdextension'
NATIVE_MANIFEST = 'addons/fortress_native/fortress.gdextension'
EXTENSION_LIST = '.godot/extension_list.cfg'
PROJECT = '''config_version=5
[application]
config/name="Fortress online example"
run/main_scene="res://examples/online/online.tscn"
[display]
window/size/viewport_width=760
window/size/viewport_height=640
[physics]
common/physics_ticks_per_second=60
[rendering]
renderer/rendering_method="gl_compatibility"
'''
PRESET = '''[preset.0]
name="Web"
platform="Web"
runnable=true
export_filter="all_resources"
include_filter=""
exclude_filter=""
[preset.0.options]
variant/extensions_support=false
variant/thread_support=false
'''


def _sdk_source(sdk):
    source = Path(sdk) / 'addons/signal_fish'
    for filename in ('LICENSE', 'signal_fish_client.gd', 'signal_fish_config.gd', 'webrtc/sf_webrtc_mesh.gd'):
        if not (source / filename).is_file():
            raise ValueError('SDK installation is incomplete: ' + filename)
    return source


def _sdk_destination(project):
    relative = Path('addons/signal_fish')
    _check_symlink_components(Path(project), relative)
    destination = Path(project) / relative
    if os.path.lexists(destination):
        raise ValueError('SDK destination already exists: addons/signal_fish')
    return destination


def install_sdk(project, sdk):
    source = _sdk_source(sdk)
    destination = _sdk_destination(project)
    shutil.copytree(source, destination)


MAX_SDK_METADATA_BYTES = 64 * 1024


def _read_archive_bytes(archive):
    try:
        with Path(archive).open('rb') as stream:
            data = stream.read(MAX_ARCHIVE_BYTES + 1)
    except OSError as error:
        raise ValueError(f'SDK archive is not readable: {archive}') from error
    if len(data) > MAX_ARCHIVE_BYTES:
        raise ValueError(f'SDK archive exceeds the {MAX_ARCHIVE_BYTES}-byte limit: {archive}')
    return data


def _read_bounded(stream, limit, archive):
    chunks = []
    remaining = limit + 1
    while remaining > 0:
        chunk = stream.read(min(65536, remaining))
        if not chunk:
            break
        chunks.append(chunk)
        remaining -= len(chunk)
    if remaining == 0:
        raise ValueError(f'SDK archive expands beyond the {limit}-byte limit: {archive}')
    return b''.join(chunks)


def _validate_pax_payload(payload):
    offset = 0
    while offset < len(payload):
        space = payload.find(b' ', offset)
        if space < 0 or not payload[offset:space].isdigit():
            raise ValueError('SDK archive has invalid extended-header metadata')
        length = int(payload[offset:space])
        if length <= space - offset + 1 or offset + length > len(payload):
            raise ValueError('SDK archive has invalid extended-header metadata')
        record = payload[space + 1:offset + length]
        if not record.endswith(b'\n'):
            raise ValueError('SDK archive has invalid extended-header metadata')
        key, separator, _ = record[:-1].partition(b'=')
        if not separator or not key:
            raise ValueError('SDK archive has invalid extended-header metadata')
        try:
            key_text = key.decode('utf-8')
        except UnicodeDecodeError as error:
            raise ValueError('SDK archive has invalid extended-header metadata') from error
        if key_text == 'size' or key_text.startswith('GNU.sparse'):
            raise ValueError(f'SDK archive contains unsupported metadata: {key_text}')
        offset += length


def _validate_tar_layout(expanded, archive):
    if not expanded or len(expanded) % 512 != 0:
        raise ValueError(f'SDK archive has an invalid tar stream: {archive}')
    metadata_types = {tarfile.XHDTYPE, tarfile.XGLTYPE, tarfile.GNUTYPE_LONGNAME, tarfile.GNUTYPE_LONGLINK}
    member_types = {tarfile.REGTYPE, tarfile.AREGTYPE, tarfile.DIRTYPE}
    zero_block = bytes(512)
    offset = 0
    count = 0
    total = 0
    end_found = False
    while offset < len(expanded):
        block = expanded[offset:offset + 512]
        if block == zero_block:
            tail = expanded[offset:]
            if len(tail) < 1024 or any(tail):
                raise ValueError('SDK archive has an invalid end-of-archive marker or trailing data')
            end_found = True
            break
        try:
            info = tarfile.TarInfo.frombuf(block, 'utf-8', 'surrogateescape')
        except (tarfile.TarError, UnicodeError, ValueError) as error:
            raise ValueError(f'SDK archive has an invalid tar header at offset {offset}') from error
        count += 1
        if count > MAX_ENTRIES:
            raise ValueError(f'SDK archive contains more than {MAX_ENTRIES} entries: {archive}')
        size = info.size
        if size < 0 or size > MAX_MEMBER_BYTES:
            raise ValueError(f'SDK archive entry exceeds the size limit: {info.name}')
        if info.type in metadata_types:
            if size > MAX_SDK_METADATA_BYTES:
                raise ValueError(f'SDK archive metadata exceeds the size limit: {info.name}')
        elif info.type in member_types:
            total += size
            if total > MAX_UNCOMPRESSED_BYTES:
                raise ValueError(f'SDK archive expands beyond the {MAX_UNCOMPRESSED_BYTES}-byte limit: {archive}')
        else:
            raise ValueError(f'SDK archive contains a nonregular entry: {info.name}')
        padded = (size + 511) & ~511
        if offset + 512 + padded > len(expanded):
            raise ValueError(f'SDK archive is truncated at offset {offset}')
        if info.type in (tarfile.XHDTYPE, tarfile.XGLTYPE):
            _validate_pax_payload(expanded[offset + 512:offset + 512 + size])
        offset += 512 + padded
    if not end_found:
        raise ValueError('SDK archive is missing the end-of-archive marker')


def _extract_sdk_archive(data, destination, root, archive='<archive>'):
    if not root or '/' in root or '\\' in root or _canonical_name(root) != root:
        raise ValueError('SDK archive root is invalid')
    try:
        if data.startswith(b'\x1f\x8b'):
            with gzip.GzipFile(fileobj=io.BytesIO(data), mode='rb') as stream:
                expanded = _read_bounded(stream, MAX_UNCOMPRESSED_BYTES, archive)
        else:
            if len(data) > MAX_UNCOMPRESSED_BYTES:
                raise ValueError(f'SDK archive expands beyond the {MAX_UNCOMPRESSED_BYTES}-byte limit: {archive}')
            expanded = data
        _validate_tar_layout(expanded, archive)
        names = set()
        count = 0
        with tarfile.open(fileobj=io.BytesIO(expanded), mode='r:') as package:
            for member in package:
                count += 1
                if count > MAX_ENTRIES:
                    raise ValueError(f'SDK archive contains more than {MAX_ENTRIES} entries: {archive}')
                if member.type not in (tarfile.REGTYPE, tarfile.AREGTYPE, tarfile.DIRTYPE):
                    raise ValueError(f'SDK archive contains a nonregular entry: {member.name}')
                if getattr(member, 'sparse', None) is not None or any(
                    key == 'size' or key.startswith('GNU.sparse') for key in member.pax_headers
                ):
                    raise ValueError(f'SDK archive contains unsupported metadata: {member.name}')
                canonical = _canonical_name(member.name, directory=member.isdir())
                if canonical.split('/', 1)[0] != root:
                    raise ValueError(f'SDK archive has unexpected root: {member.name}')
                key = unicodedata.normalize('NFC', canonical).casefold()
                if key in names:
                    raise ValueError(f'SDK archive contains duplicate entry: {member.name}')
                names.add(key)
            if count == 0:
                raise ValueError('SDK archive is empty')
        with tarfile.open(fileobj=io.BytesIO(expanded), mode='r:') as package:
            package.extractall(destination, filter='data')
    except (OSError, tarfile.TarError, EOFError, zlib.error) as error:
        raise ValueError(f'SDK archive is not readable: {archive}') from error
    return Path(destination) / root


def _verified_sdk_root(archive, manifest, destination):
    archive = Path(archive)
    data = _read_archive_bytes(archive)
    source = manifest['sources']['sdk']
    pin = source['archive']
    digest = hashlib.new(pin['algorithm'], data).hexdigest()
    if digest != pin['digest']:
        raise ValueError(f'digest mismatch: {archive}: expected {pin["digest"]}, got {digest}')
    root = _extract_sdk_archive(data, destination, source['root'], archive)
    _sdk_source(root)
    return root


@contextmanager
def _sdk_source_tree(sdk, fetch_sdk):
    if sdk is not None:
        _sdk_source(sdk)
        yield Path(sdk)
        return
    if not fetch_sdk:
        yield None
        return
    manifest = fetch.load_manifest()
    source = manifest['sources']['sdk']
    archive = fetch.fetch(source['archive'], 'sdk.tar.gz', False, cache=fetch.CACHE, max_bytes=MAX_ARCHIVE_BYTES)
    with tempfile.TemporaryDirectory(prefix='fortress-sdk-') as temporary:
        yield _verified_sdk_root(archive, manifest, Path(temporary))


def _archive_target(tags):
    if 'web.wasm32' in tags:
        return 'web'
    if tags == {'macos'}:
        return 'macos'
    if any(tag.startswith('windows.') for tag in tags) and all(tag.startswith(('windows.', 'linux.', 'macos.')) for tag in tags):
        return 'windows'
    if len(tags) == 1 and next(iter(tags)).startswith('linux.'):
        return 'linux'
    raise ValueError('native addon archive target is not supported by the online example installer')


def validate_native_addon(archive, *, target=None):
    files = validate_archive(archive, root=ROOT)
    tags = set(_manifest_sections(files[NATIVE_MANIFEST]).get('libraries', {}))
    detected = _archive_target(tags)
    if target is not None and target != detected:
        raise ValueError(f'native addon archive target is {detected}, not {target}')
    _validate_target_libraries(detected, tags, ARCH, HOST)
    host_tag = f'{HOST}.{ARCH}'
    if detected not in ('web', HOST) and host_tag not in tags:
        raise ValueError(f'native addon archive target {detected} cannot run in the {HOST} editor')
    return files, detected


def _extension_metadata(project):
    relative = Path(EXTENSION_LIST)
    _check_symlink_components(project, relative)
    destination = project / relative
    if os.path.lexists(destination.parent) and not destination.parent.is_dir():
        raise ValueError('extension list directory is not a directory')
    if os.path.lexists(destination) and not destination.is_file():
        raise ValueError('extension list is not a file')
    lines = destination.read_text(encoding='utf-8').splitlines() if destination.is_file() else []
    mode = destination.stat().st_mode & 0o777 if destination.is_file() else None
    if EXTENSION not in lines:
        lines.append(EXTENSION)
    return relative.as_posix(), ('\n'.join(lines) + '\n').encode('utf-8'), mode


def _web_preset_metadata(project):
    relative = Path('export_presets.cfg')
    if not os.path.lexists(project / relative):
        return None
    _check_symlink_components(project, relative)
    preset_file = project / relative
    if not preset_file.is_file():
        raise ValueError('project export preset is not a file')
    text = preset_file.read_text(encoding='utf-8')
    lines = text.splitlines()
    web_presets = set()
    section = None
    for line in lines:
        stripped = line.strip()
        if stripped.startswith('[') and stripped.endswith(']'):
            section = stripped[1:-1].strip()
            continue
        if section and section.startswith('preset.') and not section.endswith('.options') and '=' in stripped:
            key, value = (part.strip() for part in stripped.split('=', 1))
            if key == 'platform' and value.strip('"\'') == 'Web':
                web_presets.add(section.removeprefix('preset.'))
    if not web_presets:
        raise ValueError('project export preset has no Web preset')
    options_sections = {f'preset.{preset}.options': preset for preset in web_presets}
    enabled = set()
    output = []
    changed = False
    section = None
    for line in lines:
        stripped = line.strip()
        if stripped.startswith('[') and stripped.endswith(']'):
            section = stripped[1:-1].strip()
            output.append(line)
            continue
        preset = options_sections.get(section)
        if preset is not None and '=' in stripped:
            key, value = (part.strip() for part in stripped.split('=', 1))
            if key == 'variant/extensions_support':
                if value == 'false':
                    output.append('variant/extensions_support=true')
                    changed = True
                    enabled.add(preset)
                    continue
                if value == 'true':
                    enabled.add(preset)
                    output.append(line)
                    continue
                raise ValueError('project Web export preset has invalid extensions support setting')
            if key == 'variant/thread_support':
                if value == 'true':
                    output.append('variant/thread_support=false')
                    changed = True
                    continue
                if value == 'false':
                    output.append(line)
                    continue
                raise ValueError('project Web export preset has invalid thread support setting')
        output.append(line)
    if web_presets - enabled:
        raise ValueError('project Web export preset lacks the extensions support setting')
    if not changed:
        return None
    trailing = '\n' if text.endswith(('\n', '\r')) else ''
    mode = preset_file.stat().st_mode & 0o777
    return relative.as_posix(), ('\n'.join(output) + trailing).encode('utf-8'), mode


def _write_native_addon(project, files, target, *, replace):
    project = Path(project)
    directories = (project / 'addons/fortress_rollback', project / 'addons/fortress_native')
    existing = [directory for directory in directories if os.path.lexists(directory)]
    if existing and not replace:
        raise ValueError('native addon directories must be absent before installation')
    extension_name, extension_data, extension_mode = _extension_metadata(project)
    metadata = {extension_name: extension_data}
    modes = {extension_name: extension_mode} if extension_mode is not None else {}
    if target == 'web':
        preset = _web_preset_metadata(project)
        if preset is not None:
            metadata[preset[0]] = preset[1]
            if preset[2] is not None:
                modes[preset[0]] = preset[2]
    extract_files(project, {**files, **metadata}, remove=tuple(existing) if replace else (), modes=modes or None)


def install_native_addon(project, archive, *, target=None, replace=False):
    files, resolved = validate_native_addon(archive, target=target)
    _write_native_addon(project, files, resolved, replace=replace)
    return files


def create_project(project, source=ROOT, *, include_runtime=True):
    if project.exists() and any(project.iterdir()):
        raise ValueError('destination must be an empty directory')
    project.mkdir(parents=True, exist_ok=True)
    if include_runtime:
        shutil.copytree(source / 'addons/fortress_rollback', project / 'addons/fortress_rollback')
    for directory in ('examples/offline', 'examples/online'):
        shutil.copytree(source / directory, project / directory)
    game = Path('examples/integration/game.gd')
    (project / game).parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source / game, project / game)
    game_uid = game.with_suffix('.gd.uid')
    if (source / game_uid).is_file():
        shutil.copyfile(source / game_uid, project / game_uid)
    shutil.copyfile(source / 'LICENSE', project / 'LICENSE')
    (project / 'project.godot').write_text(PROJECT, encoding='utf-8')
    (project / 'export_presets.cfg').write_text(PRESET, encoding='utf-8')


def server_config(source, port, *, max_players=2, route='mesh'):
    if type(port) is not int or not 1 <= port <= 65535:
        raise ValueError('server port must be between 1 and 65535')
    config = json.loads((source / 'config.example.json').read_text(encoding='utf-8'))
    config['port'] = port
    if type(max_players) is not int or not 2 <= max_players <= 8 or route not in ('mesh', 'relay'):
        raise ValueError('choose 2–8 players and mesh or relay')
    config['session'].update(default_topology=route, enable_webrtc=route == 'mesh', enable_direct=False, enable_ice_pregather=False, ice_servers=[])
    config['turn'].update(enabled=False, urls=[], stun_urls=[])
    config['security']['allowed_apps'][0].update(app_id='fortress-live-webrtc', app_name='Local WebRTC rollback example',
                                                max_players_per_room=max_players, rate_limit_per_minute=100000)
    return config


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    target = parser.add_mutually_exclusive_group(required=True)
    target.add_argument('--project', type=Path, help='empty destination, or installed project with --sdk or --native-addon')
    target.add_argument('--server-source', type=Path, help='print local server configuration for the pinned source')
    parser.add_argument('--sdk', type=Path, help='add the extracted SDK to the project')
    parser.add_argument('--fetch-sdk', action='store_true', help='download, verify and install the pinned SDK archive')
    parser.add_argument('--native-addon', type=Path, help='install a validated prebuilt native addon archive')
    parser.add_argument('--native-target', choices=TARGETS, help='native archive target; defaults to the archive manifest')
    parser.add_argument('--port', type=int, default=8080)
    parser.add_argument('--max-players', type=int, choices=range(2, 9), default=2)
    parser.add_argument('--route', choices=('mesh', 'relay'), default='mesh', help='initial topology for the local server')
    args = parser.parse_args(argv)
    if args.sdk is not None and args.fetch_sdk:
        parser.error('--sdk and --fetch-sdk cannot be combined')
    if args.server_source:
        if args.sdk or args.fetch_sdk or args.native_addon or args.native_target:
            parser.error('--sdk, --fetch-sdk, --native-addon and --native-target require --project')
        print(json.dumps(server_config(args.server_source, args.port, max_players=args.max_players, route=args.route), indent=2))
        return
    if args.native_target and args.native_addon is None:
        parser.error('--native-target requires --native-addon')
    project = args.project
    if project.exists() and not project.is_dir():
        raise ValueError('destination must be an empty directory')
    existing_project = project.is_dir() and any(project.iterdir())
    has_sdk = args.sdk is not None or args.fetch_sdk
    if existing_project:
        if not (project / 'project.godot').is_file():
            raise ValueError('destination must be an empty directory')
        if not has_sdk and args.native_addon is None:
            raise ValueError('destination must be an empty directory')
    if has_sdk:
        _sdk_destination(project)
        if args.sdk is not None:
            _sdk_source(args.sdk)
    if existing_project:
        files = resolved = None
        if args.native_addon:
            files, resolved = validate_native_addon(args.native_addon, target=args.native_target)
        with _sdk_source_tree(args.sdk, args.fetch_sdk) as sdk_source:
            if args.native_addon:
                _write_native_addon(project, files, resolved, replace=True)
            if sdk_source is not None:
                install_sdk(project, sdk_source)
        return
    files = resolved = None
    if args.native_addon:
        _check_symlink_components(project, Path('project.godot'))
        files, resolved = validate_native_addon(args.native_addon, target=args.native_target)
    with _sdk_source_tree(args.sdk, args.fetch_sdk) as sdk_source:
        create_project(project, include_runtime=args.native_addon is None)
        if args.native_addon:
            _write_native_addon(project, files, resolved, replace=False)
        if sdk_source is not None:
            install_sdk(project, sdk_source)


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError) as error:
        print(f'Example project setup failed: {error}', file=sys.stderr)
        raise SystemExit(1) from error
