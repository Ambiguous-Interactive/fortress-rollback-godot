#!/usr/bin/env python3
"""Create a standalone example project; development tooling stays in this checkout."""
import argparse
import json
import os
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
NATIVE = ROOT / 'experiments/gdextension'
if str(NATIVE) not in sys.path:
    sys.path.insert(0, str(NATIVE))

from export import ARCH, HOST  # noqa: E402
from native_archive import (  # noqa: E402
    _check_symlink_components,
    _is_link,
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
    if _is_link(Path(project)):
        raise ValueError('SDK installation path follows a symlink or junction: project root')
    current = Path(project)
    for part in ('addons', 'signal_fish'):
        current = current / part
        if _is_link(current):
            raise ValueError('SDK installation path follows a symlink or junction: addons/signal_fish')
    destination = Path(project) / 'addons/signal_fish'
    if os.path.lexists(destination):
        raise ValueError('SDK destination already exists: addons/signal_fish')
    return destination


def install_sdk(project, sdk):
    source = _sdk_source(sdk)
    destination = _sdk_destination(project)
    shutil.copytree(source, destination)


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
    parser.add_argument('--native-addon', type=Path, help='install a validated prebuilt native addon archive')
    parser.add_argument('--native-target', choices=TARGETS, help='native archive target; defaults to the archive manifest')
    parser.add_argument('--port', type=int, default=8080)
    parser.add_argument('--max-players', type=int, choices=range(2, 9), default=2)
    parser.add_argument('--route', choices=('mesh', 'relay'), default='mesh', help='initial topology for the local server')
    args = parser.parse_args(argv)
    if args.server_source:
        if args.sdk or args.native_addon or args.native_target:
            parser.error('--sdk, --native-addon and --native-target require --project')
        print(json.dumps(server_config(args.server_source, args.port, max_players=args.max_players, route=args.route), indent=2))
        return
    if args.native_target and args.native_addon is None:
        parser.error('--native-target requires --native-addon')
    project = args.project
    if project.exists() and not project.is_dir():
        raise ValueError('destination must be an empty directory')
    existing_project = project.is_dir() and any(project.iterdir())
    if existing_project:
        if not (project / 'project.godot').is_file():
            raise ValueError('destination must be an empty directory')
        if not args.sdk and args.native_addon is None:
            raise ValueError('destination must be an empty directory')
        if args.sdk:
            _sdk_source(args.sdk)
            _sdk_destination(project)
        if args.native_addon:
            files, resolved = validate_native_addon(args.native_addon, target=args.native_target)
            _write_native_addon(project, files, resolved, replace=True)
        if args.sdk:
            install_sdk(project, args.sdk)
        return
    files = resolved = None
    if args.native_addon:
        _check_symlink_components(project, Path('project.godot'))
        files, resolved = validate_native_addon(args.native_addon, target=args.native_target)
    if args.sdk:
        _sdk_source(args.sdk)
        _sdk_destination(project)
    create_project(project, include_runtime=args.native_addon is None)
    if args.native_addon:
        _write_native_addon(project, files, resolved, replace=False)
    if args.sdk:
        install_sdk(project, args.sdk)


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError) as error:
        print(f'Example project setup failed: {error}', file=sys.stderr)
        raise SystemExit(1) from error
