#!/usr/bin/env python3
"""Assemble and verify a new coverage bundle from completed launcher outputs."""
import argparse
import ctypes
from dataclasses import dataclass
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile

import coverage
import fetch
import python_coverage
from engine_path import resolve_engine
from inventory import IDENTITY_PATTERN, result_bundle_errors, scoped_decisions
from run_godot_tests import PREFIX, engine_errors, validate_result

sys.path.insert(0, str(coverage.REPO / 'scripts/oracle'))
from spectator_coverage import validated_engine


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + '\n', encoding='utf-8')


def native_cases(receipt, origin, commit, pins, engine, engine_digest, seed):
    if errors := result_bundle_errors(receipt, origin, commit, pins):
        raise ValueError('\n'.join(errors))
    if receipt['engine'] != engine or receipt.get('engine_sha256') != engine_digest or receipt['seed'] != str(seed):
        raise ValueError(f'{origin}: native receipt editor or seed differs')
    runs = receipt['runs']
    if len(runs) != 2 or runs[0].get('result') != runs[1].get('result'):
        raise ValueError(f'{origin}: native receipt requires two matching fresh runs')
    for run in runs:
        merged = validate_result(run.get('result'))
        records = []
        for shard in run['shards']:
            stdout = shard.get('stdout')
            if not isinstance(stdout, str) or engine_errors(stdout) or 'failure' in shard:
                raise ValueError(f'{origin}: native shard output is incomplete or failed')
            markers = [line[len(PREFIX):] for line in stdout.splitlines() if line.startswith(PREFIX)]
            if len(markers) != 1:
                raise ValueError(f'{origin}: native shard requires one completion marker')
            observed = validate_result(coverage.parse_json(markers[0]))
            if not observed['passed'] or observed != shard.get('result'):
                raise ValueError(f'{origin}: native shard completion differs from its result')
            records.extend(observed['records'])
        if 'failure' in run or not merged['passed'] or records != merged['records'] or any(record['seed'] != str(seed) for record in records):
            raise ValueError(f'{origin}: native run records are incomplete or differ from the declared seed')
    return {(record['suite'], record['case']) for record in runs[0]['result']['records']}


def copy_tree(source, target):
    def require_regular(directory, entries):
        for entry in entries:
            path = Path(directory) / entry
            if path.is_symlink() or not (path.is_dir() or path.is_file()):
                raise ValueError(f'evidence tree contains a symbolic link or special file: {path}')
        return ()

    shutil.copytree(source, target, ignore=require_regular)


def copy_receipt(source, target):
    if not source.is_file() or source.is_symlink():
        raise ValueError(f'expected a regular launcher receipt: {source}')
    with target.open('xb') as output, source.open('rb') as receipt:
        shutil.copyfileobj(receipt, output)


@dataclass
class Receipt:
    path: Path
    sha256: str
    seed: int
    matches: set[str]
    command_evidence: dict


def stage_receipts(args, artifacts, identities, commit, pins, editor, engine, engine_digest):
    if args.spectator:
        copy_tree(args.spectator, artifacts)
    else:
        artifacts.mkdir()
    for index, source in enumerate(args.native, 1):
        name = f'native-{index}.json'
        target = artifacts / name
        copy_receipt(source, target)
        evidence = target.read_bytes()
        native = coverage.parse_json(evidence)
        cases = native_cases(native, source, commit, pins, engine, engine_digest, args.seed)
        matches = {identity for identity, match in identities.items() if match.group('suite')
                   and any(suite == 'res://' + match.group('suite') and match.group('case') in (None, case) for suite, case in cases)}
        commands = [[shard['command'] for shard in run['shards']] for run in native['runs']]
        yield Receipt(target, coverage.digest_bytes(evidence), args.seed, matches, {'recorded_runs': commands})

    inputs = [(source, python_coverage.UNIT_KIND, python_coverage.RECEIPT_NAME) for source in args.python]
    if args.spectator:
        inputs.append((args.spectator, python_coverage.SPECTATOR_KIND, 'receipt.json'))

    for index, (source, kind, name) in enumerate(inputs, 1):
        target = artifacts / name
        if kind == python_coverage.UNIT_KIND:
            preserved = artifacts / f'python-{index}'
            copy_tree(source, preserved)
            target = artifacts / f'python-{index}.json'
            copy_receipt(preserved / name, target)
        evidence = target.read_bytes()
        receipt = coverage.parse_json(evidence)
        if problem := python_coverage.envelope_error(receipt, commit, pins):
            raise ValueError(f'{source}: {problem}')
        if receipt['kind'] != kind:
            raise ValueError(f'{source}: expected a {kind} receipt')
        if kind == python_coverage.UNIT_KIND:
            script = receipt['script']
            command = [sys.executable, 'scripts/reference/python_coverage.py', script, '--output', str(source)]
        else:
            script = python_coverage.SPECTATOR_SCRIPT
            command = [sys.executable, 'scripts/oracle/spectator_launch.py', '--godot', str(editor), '--output', str(source)]
        matches = {identity for identity, match in identities.items() if match.group('script') == script}
        yield Receipt(target, coverage.digest_bytes(evidence), 0, matches, {'reproduction': command})


def select_results(receipts, identities, engine):
    matches = {identity: [] for identity in identities}
    for receipt in receipts:
        if not receipt.matches:
            raise ValueError(f'{receipt.path.name}: receipt supplies no declared coverage identities')
        for identity in receipt.matches:
            matches[identity].append(receipt)
    results = []
    for identity, options in matches.items():
        if not options:
            raise ValueError(f'no launcher receipt for {identity}')
        if len(options) != 1:
            raise ValueError(f'conflicting launcher receipts for {identity}: ' + ', '.join(item.path.name for item in options))
        receipt = options[0]
        results.append({'test_id': identity, 'status': 'passed', 'complete': True, 'engine': engine, 'seed': receipt.seed,
                        'artifact': receipt.path.name, 'artifact_sha256': receipt.sha256})
    return results


def publish_directory(stage, output):
    # Plain POSIX rename can replace an empty directory created by another process.
    rename = ctypes.CDLL(None, use_errno=True).renameat2
    rename.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
    at_current_directory, no_replace = -100, 1
    if rename(at_current_directory, os.fsencode(stage), at_current_directory, os.fsencode(output), no_replace) != 0:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error), output)


def produce(args):
    commit = coverage.checkout_commit()
    manifest_bytes = fetch.MANIFEST.read_bytes()
    manifest = fetch.parse_manifest(manifest_bytes)
    pins = coverage.digest_bytes(manifest_bytes)
    editor = resolve_engine(args.godot)
    engine, engine_digest = validated_engine(editor, manifest, args.cache)
    ledger_bytes = args.ledger.read_bytes()
    ledger = coverage.parse_json(ledger_bytes)
    audit_complete = ledger.get('semantic_audit_complete') is True
    if args.release and not audit_complete:
        raise ValueError('incomplete semantic audit blocks release coverage certification')
    inventory = ledger['inventory']
    scopes, errors = scoped_decisions(ledger, inventory, release=audit_complete)
    supported, malformed = coverage.supported_decisions(ledger.get('decisions', {}), scopes, inventory if scopes else None)
    if errors or malformed or not supported:
        raise ValueError(f'ledger has invalid or missing coverage decisions: {errors + malformed}')
    identities = {}
    for identity in sorted({identity for _, mapped in supported for identity in mapped}):
        if problem := coverage.identity_error(identity):
            raise ValueError(problem)
        identities[identity] = IDENTITY_PATTERN.fullmatch(identity)

    output = args.output.absolute()
    if output.exists() or output.is_symlink():
        raise ValueError(f'coverage output already exists: {output}')
    output = output.resolve()
    sources = [*args.python, *([args.spectator] if args.spectator else [])]
    if any(output.is_relative_to(source.resolve()) for source in sources):
        raise ValueError('coverage output must be outside the launcher evidence directories')

    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.coverage-', dir=output.parent) as scratch:
        stage = Path(scratch) / output.name
        stage.mkdir()
        artifacts = stage / 'artifacts'
        receipts = list(stage_receipts(args, artifacts, identities, commit, pins, editor, engine, engine_digest))
        results = select_results(receipts, identities, engine)
        bundle = {'schema_version': 1, 'source_revision': inventory['source']['revision'],
                  'ledger_sha256': coverage.digest_bytes(ledger_bytes), 'run_id': coverage.canonical_results_digest(results),
                  'engine': engine, 'results': results}
        ledger_path, bundle_path = stage / 'ledger.json', stage / 'bundle.json'
        ledger_path.write_bytes(ledger_bytes)
        write_json(bundle_path, bundle)
        verified, reasons, count = coverage.verify(ledger_path, bundle_path, artifacts, cache=args.cache, godot=editor, release=args.release)
        if not verified:
            raise ValueError('\n'.join(reasons))
        commands = {receipt.path.name: receipt.command_evidence for receipt in receipts}
        artifact_digests = {path.relative_to(artifacts).as_posix(): fetch.digest(path)
                            for path in sorted(artifacts.rglob('*')) if path.is_file()}
        verify_command = [sys.executable, 'scripts/reference/coverage.py', '--ledger', str(output / 'ledger.json'),
                          '--bundle', str(output / 'bundle.json'), '--artifacts', str(output / 'artifacts'),
                          '--cache', str(args.cache), '--godot', str(editor)] + (['--release'] if args.release else [])
        write_json(stage / 'provenance.json', {'commit': commit, 'pin_manifest_sha256': pins, 'ledger_sha256': bundle['ledger_sha256'],
                                               'engine': engine, 'engine_sha256': engine_digest, 'native_seed': args.seed,
                                               'bundle_sha256': fetch.digest(bundle_path), 'artifacts': artifact_digests,
                                               'launcher_commands': commands, 'verify_command': verify_command})
        if (coverage.checkout_commit() != commit or fetch.MANIFEST.read_bytes() != manifest_bytes
                or fetch.digest(editor) != engine_digest or args.ledger.read_bytes() != ledger_bytes):
            raise ValueError('coverage inputs changed during assembly')
        publish_directory(stage, output)
    print(coverage.summarize(True, [], sum(len(identities) for _, identities in supported), count, release=args.release))
    print(f'coverage bundle: {output / "bundle.json"} (SHA-256 {fetch.digest(output / "bundle.json")})')


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument('--ledger', required=True, type=Path, help='parity ledger to certify')
    parser.add_argument('--godot', required=True, help='one verified pinned Godot editor')
    parser.add_argument('--seed', type=int, default=1701, help='seed shared by the native receipts')
    parser.add_argument('--native', action='append', default=[], type=Path, help='native launcher receipt JSON (repeatable)')
    parser.add_argument('--python', action='append', default=[], type=Path, help='complete Python unittest evidence directory (repeatable)')
    parser.add_argument('--spectator', type=Path, help='complete spectator model launcher evidence directory')
    parser.add_argument('--cache', type=Path, default=fetch.CACHE, help='cache containing verified source and editor archives')
    parser.add_argument('--output', required=True, type=Path, help='new directory to publish after verification')
    parser.add_argument('--release', action='store_true', help='require complete audited release coverage')
    args = parser.parse_args(argv)
    try:
        produce(args)
    except (ValueError, OSError, KeyError, TypeError, AttributeError, tarfile.TarError, subprocess.SubprocessError) as error:
        print(f'coverage bundle failed: {error}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
