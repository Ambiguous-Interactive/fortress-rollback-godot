#!/usr/bin/env python3
"""Record two installed-addon runs of the native P2P driver contract."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile

from fetch import CACHE, MANIFEST, ROOT, digest
from receipt_arguments import OwnedReceiptParser

SCRIPT = 'scripts/reference/native_p2p_coverage.py'
KIND = 'native-p2p'
RECEIPT_NAME = 'native-p2p.json'
ADDON_NAME = 'native-p2p-addon.zip'
CASES = ('ordered_frame_requests', 'synchronization', 'interruption_and_resume', 'disconnected', 'desync', 'sync_timeout')


def addon_digest(path):
    if not path.is_file() or path.is_symlink():
        return None
    try:
        with zipfile.ZipFile(path) as archive:
            names = archive.namelist()
            required = {'addons/fortress_native/fortress.gdextension',
                        'addons/fortress_native/libfortress_gdextension_experiment.so',
                        'addons/fortress_rollback/core/driver.gd'}
            if required.issubset(names) and len(names) == len(set(names)) and archive.testzip() is None:
                return digest(path)
    except zipfile.BadZipFile:
        return None
    return None


def receipt_error(receipt, editor, case, addon_digest):
    if case not in CASES:
        return f'unknown native P2P case: {case}'
    if receipt.get('engine') != editor['version'] or receipt.get('engine_sha256') != editor['sha256']:
        return 'native P2P receipt editor differs from the verified pin'
    if addon_digest is None:
        return 'native P2P addon archive is missing or incomplete'
    if not re.fullmatch('[0-9a-f]{64}', addon_digest) or receipt.get('addon_sha256') != addon_digest:
        return 'native P2P receipt addon digest differs from the retained archive'
    if receipt.get('runs') != [list(CASES), list(CASES)]:
        return 'incomplete native P2P case inventory across two fresh runs'
    return None


def run(godot, output):
    from coverage import checkout_commit, digest_bytes, executable_fingerprint, pinned_editor, resolve_engine
    from fetch import parse_manifest
    from local_ownership import claim

    output.mkdir(parents=True, exist_ok=True)
    (output / RECEIPT_NAME).unlink(missing_ok=True)
    commit = checkout_commit()
    pins = MANIFEST.read_bytes()
    manifest = parse_manifest(pins)
    pin = manifest['sources']['fortress']
    editor = resolve_engine(godot)
    version, fingerprint = pinned_editor(editor, manifest, CACHE)
    sys.path.insert(0, str(ROOT / 'experiments/gdextension'))
    from export import HERE, HOST, SCRATCH, install_package
    from platform_test import qualify_driver
    from verify_source import build_verified, verify_source

    if HOST != 'linux' or verify_source(HERE / 'Cargo.toml')[0] != pin['revision']:
        raise ValueError('native P2P coverage requires Linux and the pinned native source')
    SCRATCH.mkdir(parents=True, exist_ok=True)
    target = CACHE / 'target/gdextension'
    with tempfile.TemporaryDirectory(prefix='.native-p2p-', dir=output) as directory:
        stage = Path(directory)
        project = stage / 'project'
        shutil.copytree(HERE / 'project', project)
        addon = stage / ADDON_NAME
        with claim('.coverage-addon-build', directory=target):
            build_verified(HERE / 'Cargo.toml', ['--lib'], dict(os.environ, CARGO_TARGET_DIR=str(target)))
            install_package(project, addon, 'linux')
        addon_sha256 = digest(addon)
        runs = [qualify_driver(editor, addon)['p2p_cases'] for _ in range(2)]
        receipt = {'format': 1, 'kind': KIND, 'passed': True, 'complete': True, 'commit': commit,
                   'working_tree_dirty': False, 'pin_manifest_sha256': digest_bytes(pins), 'engine': version,
                   'engine_sha256': fingerprint['sha256'], 'addon_sha256': addon_sha256, 'runs': runs}
        if error := receipt_error(receipt, {**fingerprint, 'version': version}, CASES[0], addon_digest(addon)):
            raise ValueError(error)
        if checkout_commit() != commit or MANIFEST.read_bytes() != pins or executable_fingerprint(editor) != fingerprint:
            raise ValueError('native P2P coverage inputs changed during execution')
        (stage / RECEIPT_NAME).write_text(json.dumps(receipt, indent=2) + '\n', encoding='utf-8')
        addon.replace(output / ADDON_NAME)
        (stage / RECEIPT_NAME).replace(output / RECEIPT_NAME)
    print(f'Native P2P coverage: {version}, {len(CASES)}/{len(CASES)} cases in 2 fresh installations')


def main():
    parser = OwnedReceiptParser(description=__doc__, receipt=RECEIPT_NAME)
    parser.add_argument('--godot', required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    try:
        with parser.claim_output(args.output):
            run(args.godot, args.output.resolve())
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        print(f'Native P2P coverage failed: {error}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
