#!/usr/bin/env python3
"""Verify that ledger coverage claims are bound to executed port-test evidence.

Task #55 owns the evidence boundary between source-family discovery and
executable coverage certification. This tool takes the parity ledger and a
result bundle produced by one actual test execution and checks that every
declared supported behavior is backed by a passing, complete result that
executed at the ledger's pinned source revision, on the bundle's declared
engine gate, with an integer seed, and with its named artifact present under
the given evidence directory and byte-identical to its recorded digest. The
artifact must contain a launcher receipt for the candidate commit and
checkout pins. Two matching fresh native runs must include the mapped case.
A status flag or a nonempty `port_test_ids` list alone is never coverage: forged
identities, stale revisions, partial completions and missing artifacts fail
for their specific reasons. With `semantic_audit_complete` set, regenerate the
source inventory from the digest-verified Fortress archive. Each discovered
family requires a decision reviewed against the pinned revision. Verified
results must cover exactly the supported test set.

Result bundle (schema 1) — produced by the engineer running the port suite:

    {
      "schema_version": 1,
      "source_revision": "<40-hex commit the suite executed at>",
      "ledger_sha256": "<sha256 of the exact parity-ledger.json certified>",
      "run_id": "<opaque identity of the one execution>",
      "engine": "<engine version the declared gate runs on>",
      "results": [{"test_id": "...", "suite": "...", "status": "passed",
                   "complete": true, "engine": "<same gate>", "seed": 1234,
                   "artifact": "<name under the evidence directory>",
                   "artifact_sha256": "<sha256>"}]
    }

`run_id` binds the bundle against post-hoc edits: it must equal the SHA-256 of
the canonical results array, so editing any result without recomputing the
identity fails. The digest is unkeyed — recomputing it is not authentication,
and the bundle's provenance rests on the operator producing it from a real
execution. Each test identity carries exactly one result entry — a second
entry (the stale success JSON a failed rerun leaves behind) is a named conflicting-results
failure. The seed must be an integer. Godot mappings must name a repository
test suite or case listed by the checkout's runner on the declared engine.
A whole-suite mapping requires every listed case in its cited receipt.
Python mappings name a completed unittest file, an exact passed unittest
case, or a supported integration witness. Python unit tests are independent
of Godot. They use seed 0, as does the deterministic spectator model witness
that runs on the declared engine. A missing evidence directory is a tooling error.

Usage:
    python3 scripts/reference/coverage.py --ledger docs/reference/parity-ledger.json \
        --bundle BUNDLE.json --artifacts EVIDENCE_DIR --godot GODOT

Exit codes: 0 every declared coverage claim verified, 1 verification failed
(reasons listed), 2 tooling/input failure.
"""
import argparse
from functools import cache as memoize
import hashlib
import io
import json
from pathlib import Path, PurePosixPath
import subprocess
import sys
import tarfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import fetch
import native_p2p_coverage
import python_coverage
from engine_path import executable_fingerprint, resolve_engine
from inventory import (
    IDENTITY_PATTERN, REPO, checkout_commit, executed_suite_cases, identity_error, inventory_matches, missing_native_cases, parse_json, registered_suite_cases,
    release_decision_errors, result_bundle_errors, scan_contents, scoped_decisions,
)

sys.path.insert(0, str(REPO / 'scripts'))
from run_godot_tests import discover


def digest_bytes(data):
    return hashlib.sha256(data).hexdigest()


def load_json(path):
    return parse_json(Path(path).read_bytes())


def canonical_results_digest(results):
    return digest_bytes(json.dumps(results, sort_keys=True, separators=(',', ':')).encode('utf-8'))


def supported_decisions(decisions, scopes, scoped_inventory):
    """The ledger decisions that claim executable coverage.

    A decision claiming `covered` without `supported` applicability, without a
    list of non-empty string port-test identities, or without any identity at
    all, fails certification. Any `supported` decision also needs `covered`
    status to be verified.
    """
    if scoped_inventory is not None:
        families = {record['id'] for record in scoped_inventory['records']}
        decisions = {key: decision for key, decision in decisions.items() if key in families}
    supported, malformed = [], []
    for key, decision in (decisions | scopes).items():
        if not isinstance(decision, dict):
            continue
        status, applicability = decision.get('status'), decision.get('applicability')
        if status != 'covered' and applicability != 'supported':
            continue
        identities = decision.get('port_test_ids')
        well_formed = isinstance(identities, list) and bool(identities) \
            and all(isinstance(identity, str) and identity for identity in identities)
        if status == 'covered' and applicability == 'supported' and well_formed:
            supported.append((key, identities))
        else:
            malformed.append(key)
    return supported, malformed


def pinned_inventory(cache, pin):
    """Classify the exact verified archive bytes for the checkout's Fortress pin."""
    archive = cache / 'downloads' / 'fortress.tar.gz'
    archive_bytes = archive.read_bytes()
    expected = pin['archive']
    if hashlib.new(expected['algorithm'], archive_bytes).hexdigest() != expected['digest']:
        raise ValueError('Fortress source archive digest differs from the checkout pin')
    with tarfile.open(fileobj=io.BytesIO(archive_bytes)) as source:
        return scan_contents(archive_contents(source, pin['root']), pin)


def archive_contents(source, root):
    entries = {}
    for member in source:
        parts = member.name.split('/')
        if parts[0] != root or any(part in ('', '.', '..') for part in parts):
            raise ValueError('Fortress source archive member is outside the pinned root')
        path = PurePosixPath(*parts[1:])
        if path in entries or not (member.isdir() or (member.isfile() and len(parts) > 1)):
            raise ValueError(f'Unsupported or duplicate Fortress source archive member: {member.name}')
        entries[path] = member
    if not any(member.isfile() for member in entries.values()):
        raise ValueError('Fortress source archive contains no files')
    for path, member in sorted(entries.items()):
        if any(parent in entries and entries[parent].isfile() for parent in path.parents):
            raise ValueError(f'Fortress source archive member has a file parent: {member.name}')
        if member.isdir():
            continue
        with source.extractfile(member) as stream:
            yield path.as_posix(), stream.read()


def resolve_mappings(supported, godot, gate_engine, manifest, cache):
    identities = {identity for _, ids in supported for identity in ids}
    if not identities:
        return {}, None, {}
    known_suites = {suite for category in ('unit', 'determinism', 'integration') for suite in discover(category)}
    errors, targets = {}, {}
    for identity in sorted(identities):
        if problem := identity_error(identity):
            errors[identity] = problem
            continue
        match = IDENTITY_PATTERN.fullmatch(identity)
        if match.group('script'):
            if not python_coverage.mapping_supported(match.group('script'), match.group('qualname')):
                errors[identity] = f'{identity} has no implemented receipt binding for this Python mapping'
            continue
        suite = 'res://' + match.group('suite')
        if suite not in known_suites:
            errors[identity] = f'{identity} does not name a repository test suite'
            continue
        targets[identity] = (suite, match.group('case'))
    native_cases = {}
    engine_digest = None
    if targets:
        editor = resolve_engine(godot)
        version, fingerprint = pinned_editor(editor, manifest, cache)
        if version != gate_engine:
            raise ValueError('pinned editor version differs from the bundle engine gate')
        listed = registered_suite_cases(sorted({suite for suite, _ in targets.values()}), editor, gate_engine)
        if executable_fingerprint(editor) != fingerprint:
            raise ValueError('pinned editor changed during native case discovery')
        engine_digest = fingerprint['sha256']
        for identity, (suite, case) in targets.items():
            cases = listed.get(suite)
            if not cases or (case is not None and case not in cases):
                errors[identity] = f'{identity} is absent from the repository test suite case listing'
            else:
                native_cases[identity] = (suite, cases if case is None else [case])
    return native_cases, engine_digest, errors


def pinned_editor(godot, manifest, cache):
    original_path = sys.path[:]
    sys.path.insert(0, str(REPO / 'scripts/oracle'))
    try:
        from replay_launch import pinned_editor as probe
        return probe(godot, manifest, cache)
    finally:
        sys.path[:] = original_path


def receipt_errors(artifact_bytes, origin, identity, commit, pins_digest, engine, seed, *, native_cases, engine_digest, registered, spectator, p2p=None):
    try:
        receipt = parse_json(artifact_bytes)
    except ValueError as error:
        return [f'{origin}: artifact is not an unambiguous launcher receipt: {error}']
    match = IDENTITY_PATTERN.fullmatch(identity)
    if script := match.group('script'):
        error = python_coverage.receipt_error(receipt, script, match.group('qualname'), REPO, commit, pins_digest,
                                              seed=seed, registered=registered, spectator=spectator, p2p=p2p)
        return [f'{origin}: {error}'] if error else []
    errors = result_bundle_errors(receipt, origin, commit, pins_digest)
    if errors:
        return errors
    if receipt['engine'] != engine or receipt['seed'] != str(seed):
        return [f'{origin}: native receipt engine or seed differs from the declared result']
    if receipt.get('engine_sha256') != engine_digest:
        return [f'{origin}: native receipt editor digest differs from the verified pinned executable']
    executed, errors = executed_suite_cases(receipt, origin)
    if errors:
        return errors
    suite, required = native_cases[identity]
    if missing := missing_native_cases(executed, suite, required):
        errors.append(f'{origin}: {identity} was not executed and passed in the native receipt (missing: {", ".join(missing)})')
    return errors


def verify(ledger_path, bundle_path, artifacts_dir, *, cache=fetch.CACHE, godot='godot', release=False):
    """Check one bundle against one ledger; return (verified, reasons, verified count)."""
    commit = checkout_commit()
    manifest_bytes = fetch.MANIFEST.read_bytes()
    manifest = fetch.parse_manifest(manifest_bytes)
    pin = manifest['sources']['fortress']
    pins_digest = digest_bytes(manifest_bytes)
    ledger_bytes = Path(ledger_path).read_bytes()
    if not Path(artifacts_dir).is_dir():
        raise ValueError(f'evidence directory is missing or not a directory: {artifacts_dir}')
    bundle = load_json(bundle_path)
    if bundle.get('schema_version') != 1:
        raise ValueError('unsupported result bundle schema')
    if not isinstance(bundle.get('run_id'), str) or not bundle['run_id']:
        raise ValueError('result bundle lacks a run identity')
    if bundle.get('results') is None or not isinstance(bundle['results'], list):
        raise ValueError('result bundle lacks a results array')
    reasons = []
    if bundle.get('ledger_sha256') != digest_bytes(ledger_bytes):
        reasons.append('bundle certifies a different parity ledger '
                       f'(expected {digest_bytes(ledger_bytes)}, got {bundle.get("ledger_sha256")})')
    ledger = parse_json(ledger_bytes)
    source = (ledger.get('inventory') or {}).get('source') or {}
    revision = source.get('revision') if isinstance(source, dict) else None
    if not revision:
        raise ValueError('parity ledger does not record a pinned source revision')
    if revision != pin['revision']:
        reasons.append('parity ledger source revision differs from the checkout pin manifest')
    if bundle.get('source_revision') != revision:
        reasons.append(f'bundle executed at {bundle.get("source_revision")!r}, '
                       f'ledger pins {revision!r}')
    if canonical_results_digest(bundle['results']) != bundle['run_id']:
        reasons.append('run identity does not match the results array')
    results = {}
    for entry in bundle['results']:
        if not isinstance(entry, dict):
            raise ValueError('result entry is not an object')
        test_id = entry.get('test_id')
        if not isinstance(test_id, str) or not test_id:
            raise ValueError('result entry without a test identity')
        results.setdefault(test_id, []).append(entry)
    gate_engine = bundle.get('engine')
    if not isinstance(gate_engine, str) or not gate_engine:
        raise ValueError('result bundle lacks a declared engine gate')
    decisions = ledger.get('decisions', {})
    audit_complete = ledger.get('semantic_audit_complete') is True
    if release and not audit_complete:
        return False, reasons + ['incomplete semantic audit blocks release coverage certification'], 0
    archive_inventory = memoize(lambda: pinned_inventory(cache, pin))
    scopes, scope_errors = scoped_decisions(ledger, ledger['inventory'], release=audit_complete)
    reasons.extend(scope_errors)
    scoped_inventory = archive_inventory() if scopes or scope_errors else None
    if (scoped_inventory is not None or audit_complete) and not inventory_matches(ledger['inventory'], archive_inventory()):
        reasons.append('Ledger differs from the pinned inventory regenerated from the verified archive')
        scopes = {}
    supported, malformed = supported_decisions(decisions, scopes, scoped_inventory)
    for key in malformed:
        reasons.append(f'coverage decision without applicable port-test identities: {key}')
    if not supported and not malformed:
        reasons.append('ledger has no supported coverage claims')
    native_cases, engine_digest, invalid_mappings = resolve_mappings(supported, godot, gate_engine, manifest, cache)
    registered = memoize(python_coverage.registered_cases)

    @memoize
    def p2p_context():
        version, fingerprint = pinned_editor(resolve_engine(godot), manifest, cache)
        if version != gate_engine:
            raise ValueError('pinned editor version differs from the bundle engine gate')
        addon = Path(artifacts_dir) / native_p2p_coverage.ADDON_NAME
        addon_digest = fetch.digest(addon) if addon.is_file() and not addon.is_symlink() else None
        return {**fingerprint, 'version': version}, addon_digest

    def p2p(receipt, case):
        editor, addon_digest = p2p_context()
        return native_p2p_coverage.receipt_error(receipt, editor, case, addon_digest)

    spectator_results = {}
    verified = set()
    for key, identities in supported:
        for identity in identities:
            if problem := invalid_mappings.get(identity):
                reasons.append(f'{key}: {problem}')
                continue
            entries = results.get(identity)
            if not entries:
                reasons.append(f'{key}: no executed result for {identity}')
                continue
            if len(entries) > 1:
                # One identity, one verdict: extra entries mean a rerun whose
                # outcome disagrees with the surviving success, so a stale
                # success JSON can never certify beside a failed rerun.
                reasons.append(f'{key}: {identity} has conflicting results '
                               f'({len(entries)} entries for one identity)')
                continue
            entry = entries[0]
            if entry.get('status') != 'passed' or entry.get('complete') is not True:
                reasons.append(f'{key}: {identity} never completed with a passing result')
                continue
            if entry.get('engine') != gate_engine:
                reasons.append(f'{key}: {identity} executed on {entry.get("engine")!r}, '
                               f'gate declares {gate_engine!r}')
                continue
            if not isinstance(entry.get('seed'), int) or isinstance(entry.get('seed'), bool):
                reasons.append(f'{key}: {identity} lacks seed evidence')
                continue
            name, recorded = entry.get('artifact'), entry.get('artifact_sha256')
            contained = isinstance(name, str) and name and '/' not in name and name not in ('.', '..') \
                and (Path(artifacts_dir) / name).resolve().parent == Path(artifacts_dir).resolve()
            if not contained or not isinstance(recorded, str):
                # A cited artifact must be a bare file inside the evidence
                # directory: `../` escapes and planted symlinks are exactly the
                # "missing artifact" control satisfied by any readable file.
                reasons.append(f'{key}: {identity} lacks artifact evidence')
                continue
            artifact = Path(artifacts_dir) / name
            try:
                artifact_bytes = artifact.read_bytes()
                actual = digest_bytes(artifact_bytes)
            except OSError:
                reasons.append(f'{key}: {identity} cites missing artifact {name}')
                continue
            if actual != recorded:
                reasons.append(f'{key}: {identity} artifact {name} digest drift '
                               f'(recorded {recorded}, actual {actual})')
                continue
            def spectator(receipt):
                if actual not in spectator_results:
                    original_path = sys.path[:]
                    sys.path.insert(0, str(REPO / 'scripts/oracle'))
                    try:
                        from spectator_coverage import receipt_error
                        spectator_results[actual] = receipt_error(receipt, REPO, manifest, archive_inventory()['files'],
                                                                  godot, gate_engine, cache, Path(artifacts_dir).resolve() / 'runtime')
                    finally:
                        sys.path[:] = original_path
                return spectator_results[actual]

            receipt_failures = receipt_errors(artifact_bytes, f'{key}: {name}', identity, commit, pins_digest, gate_engine, entry['seed'],
                                              native_cases=native_cases, engine_digest=engine_digest, registered=registered, spectator=spectator, p2p=p2p)
            if receipt_failures:
                reasons.extend(receipt_failures)
                continue
            verified.add((key, identity))
    unverified_keys = sorted({key for key, identities in supported if any((key, identity) not in verified for identity in identities)})
    if audit_complete:
        if unverified_keys:
            reasons.append('audit-complete flag set with unverified coverage: ' + ', '.join(unverified_keys))
        claimed = {identity for _, identities in supported for identity in identities}
        for identity in sorted(set(results) - claimed):
            reasons.append(f'audit-complete flag set with results outside the supported set: {identity}')
        canonical = archive_inventory()
        if set(decisions) != {record['id'] for record in canonical['records']}:
            reasons.append('Decision identities differ from discovered source families')
        for identity, decision in decisions.items():
            reasons.extend(release_decision_errors(identity, decision, canonical['source']['revision']))
        if all(isinstance(decision, dict) and decision.get('status') == 'pending' for decision in decisions.values()):
            reasons.append('audit-complete flag set with an entirely pending ledger')
    elif unverified_keys:
        reasons.append('unverified supported decisions: ' + ', '.join(unverified_keys))
    if checkout_commit() != commit:
        raise ValueError('the checkout changed during coverage verification')
    return not reasons, reasons, len(verified)


def summarize(verified, reasons, supported_count, verified_count, *, release=False):
    scope = 'release coverage' if release else 'coverage'
    header = (f'{scope} verified: {verified_count}/{supported_count} supported identities'
              if verified else f'coverage failed with {len(reasons)} reason(s)')
    return '\n'.join([header] + [f'  - {reason}' for reason in reasons])


def main_with_args(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--ledger', required=True, help='parity-ledger.json')
    parser.add_argument('--bundle', required=True, help='the executed result bundle (schema 1)')
    parser.add_argument('--artifacts', required=True, help='directory holding the cited artifacts')
    parser.add_argument('--cache', type=Path, default=fetch.CACHE, help='reference cache containing the pinned Fortress archive')
    parser.add_argument('--godot', default='godot', help='Godot executable matching the bundle engine gate')
    parser.add_argument('--release', action='store_true', help='Require a complete semantic audit and its executed evidence')
    args = parser.parse_args(argv)
    total = 0
    try:
        verified, reasons, verified_count = verify(args.ledger, args.bundle, args.artifacts, cache=args.cache, godot=args.godot, release=args.release)
        ledger = load_json(args.ledger)
        scopes, scope_errors = scoped_decisions(ledger, ledger['inventory'])
        scoped_inventory = ledger['inventory'] if scopes or scope_errors else None
        supported, _ = supported_decisions(ledger.get('decisions', {}), scopes, scoped_inventory)
        total = sum(len(identities) for _, identities in supported)
    except (ValueError, OSError, KeyError, TypeError, AttributeError, tarfile.TarError, subprocess.SubprocessError) as failure:
        print(f'coverage tooling failed: {failure}', file=sys.stderr)
        return 2
    print(summarize(verified, reasons, total, verified_count, release=args.release))
    return 0 if verified else 1


def main():
    return main_with_args(sys.argv[1:])


if __name__ == '__main__':
    raise SystemExit(main())
