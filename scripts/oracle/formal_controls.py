#!/usr/bin/env python3
"""Execute the four registered upstream TLA+ controls and require their named counterexamples.

`docs/reference/INVENTORY.md` registers four expected-failure configurations and
names the property each must break. Nothing executed them, so a renamed module,
a neutralized configuration or a silently passing control was invisible. This
launcher runs each configuration against its own pinned module with the pinned
TLC jar and fails unless TLC reports exactly the registered counterexample.

A control cannot pass by crashing: every entry also model-checks its positive
companion to the complete state graph, so a parse error, wrong jar or exhausted
heap fails every case instead of masquerading as a rejection. Separate
registered positive models must also complete a clean, non-empty state graph.
"""
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts/reference'))

from fetch import CACHE, digest, parse_manifest, sources  # noqa: E402
from launch import git_identity, require_unchanged  # noqa: E402
from receipt_arguments import OwnedReceiptParser  # noqa: E402
from tlc_artifact import ARTIFACT, ensure_jar  # noqa: E402

# The registered controls, exactly as `docs/reference/INVENTORY.md` names them.
# `counterexample` is the precise TLC line; any other failure does not count.
CONTROLS = (
    {'config': 'SyncHandshakeV1_HandlersDisabled.cfg', 'module': 'SyncHandshakeV1.tla',
     'counterexample': 'Error: Temporal property EventuallyBothSynced was violated.',
     'positive': 'SyncHandshakeV1Fair.cfg'},
    {'config': 'ChecksumBasis_BasisBlind.cfg', 'module': 'ChecksumBasis.tla',
     'counterexample': 'Error: Invariant NoPermanentFalseNegative is violated.',
     'positive': 'ChecksumBasis.cfg'},
    {'config': 'CoordinatedPeerDrop_ImmediateMin.cfg', 'module': 'CoordinatedPeerDrop.tla',
     'counterexample': 'Error: Invariant ConfirmedHistoryImmutable is violated.',
     'positive': 'CoordinatedPeerDrop.cfg'},
    {'config': 'CoordinatedReadyDigest_ProvisionalCounts.cfg', 'module': 'CoordinatedReadyDigest.tla',
     'counterexample': 'Error: Invariant LockedDigestAuthorized is violated.',
     'positive': 'CoordinatedReadyDigest.cfg'},
)

# Positive models that must verify without a counterexample. A clean, non-empty,
# fully exhausted state graph proves each bounded configuration rather than only
# replaying a trace. Standalone models run against their base module, not a
# wrapper filename.
POSITIVE_MODELS = (
    {'config': 'SyncHandshakeV1Mismatch.cfg', 'module': 'SyncHandshakeV1.tla'},
    {'config': 'TimeSync.cfg', 'module': 'TimeSync.tla'},
    {'config': 'InputQueue.cfg', 'module': 'InputQueue.tla'},
    {'config': 'Rollback.cfg', 'module': 'Rollback.tla'},
)

COMPLETE = 'Model checking completed. No error has been found.'
# TLC prints the completion line at column zero. Matching the whole line keeps a
# counterexample dump that merely quotes the sentence from reading as a verified
# run, and keeps such a dump from rejecting a legitimate negative log.
COMPLETION = re.compile(r'^Model checking completed\. No error has been found\.$', re.MULTILINE)
SUMMARY = re.compile(r'^([0-9][0-9,]*) states generated, ([0-9][0-9,]*) distinct states found, ([0-9][0-9,]*) states left on queue\.\s*$',
                     re.MULTILINE)
VIOLATION = re.compile(r'^(Error: (?:Temporal property|Invariant) \w+ (?:is|was) violated\.)$', re.MULTILINE)
ERROR_LINE = re.compile(r'^Error:.*$', re.MULTILINE)
# TLC prints one of these column-zero banners before dumping a violation trace.
COUNTEREXAMPLE_BANNER = re.compile(
    r'^Error: (?:The behavior up to this point is:|The following behavior constitutes a counter-example:)$',
    re.MULTILINE,
)


def summary(log, label):
    """The single final TLC summary line, parsed rather than substring-matched.

    A substring test for `0 states left on queue` also matches `10 states left
    on queue`, so the queued count is read as an integer and must be exactly
    zero. TLC prints the same shape in progress lines, so a completed run has
    exactly one summary and an early stop cannot supply it.
    """
    rows = SUMMARY.findall(log)
    if len(rows) != 1:
        raise ValueError(f'{label}: expected one final TLC summary, found {len(rows)}')
    generated, distinct, queued = (int(value.replace(',', '')) for value in rows[0])
    return {'generated': generated, 'distinct': distinct, 'queued': queued}


def outcome(returncode, log, label, *, expected):
    """Read one TLC run, accepting only the registered verdict for this label.

    `returncode` 12 is an invariant violation and 13 a temporal-property
    violation; TLC exits 0 only when the whole state graph is clean. An
    expected counterexample must be the run's *only* column-zero violation,
    printed at the start of its own line, with the matching exit code; the log
    must not contain a parse or analysis failure or any other column-zero
    `Error:` line except TLC's counterexample banner. Requiring exactly one
    violation keeps a second, unrelated failure (or the expected text quoted
    inside another case's counterexample dump) from satisfying the expectation.
    A positive companion must have verified and left exactly zero states
    queued: a violation legitimately stops the breadth-first search early, so
    only the companion proves the model was exercisable. The same rules apply
    to each standalone registered positive model.
    """
    if 'Parsing or semantic analysis failed' in log or 'TLC threw' in log:
        raise ValueError(f'{label}: TLC failed to analyse the pinned module')
    if 'TIMEOUT:' in log or 'TOOL_FAILURE:' in log:
        raise ValueError(f'{label}: TLC tool or timeout failure')
    violations = VIOLATION.findall(log)
    error_lines = ERROR_LINE.findall(log)
    if expected is None:
        if returncode != 0 or not COMPLETION.search(log):
            raise ValueError(f'{label}: positive companion did not verify')
        if violations:
            raise ValueError(f'{label}: positive companion reported a violation: {violations}')
        if error_lines:
            raise ValueError(f'{label}: positive companion reported an error: {error_lines}')
        counts = summary(log, label)
        if counts['queued'] != 0:
            raise ValueError(f'{label}: positive companion did not exhaust the state graph')
        # An unsatisfiable `Init` produces a clean run over zero states, which TLC
        # reports as `0 states generated ... 0 states left on queue`. That is a
        # vacuous companion, not evidence that the model is exercisable.
        if counts['distinct'] == 0:
            raise ValueError(f'{label}: positive companion explored no states')
    else:
        if COMPLETION.search(log):
            raise ValueError(f'{label}: reported a counterexample and a clean completion')
        # Compare the whole violation line, not only the property name: the
        # category (invariant versus temporal property) and `is` versus `was`
        # are part of the contract, so a contradictory shape must not satisfy a
        # registered expectation that differs from it.
        if violations != [expected]:
            raise ValueError(f'{label}: expected exactly one violation {expected!r}, found {violations}')
        unexpected = [line for line in error_lines
                      if line != expected and not COUNTEREXAMPLE_BANNER.fullmatch(line)]
        if unexpected:
            raise ValueError(f'{label}: expected only the registered column-zero error line {expected!r}, found {unexpected}')
        kind = 'Temporal property' if expected.startswith('Error: Temporal property') else 'Invariant'
        if returncode != (13 if kind == 'Temporal property' else 12):
            raise ValueError(f'{label}: reported {kind} violation with an unexpected exit code')
    return {'returncode': returncode, 'distinct_states': summary(log, label)['distinct'],
            'counterexample': expected, 'log_sha256': None}


def run_tlc(jar, directory, spec, config):
    """Run TLC once, returning its transcript; the caller records the digest.

    Each run gets its own metadir. The companion and the control share a module
    and neither run's state directory is cleaned, so a shared metadir would let
    the control's independence from the companion rest on TLC's internal
    directory naming rather than on this launcher.
    """
    command = ['java', '-XX:+UseParallelGC', '-jar', str(jar.resolve()), '-config', str(config.resolve()),
               '-workers', 'auto', '-deadlock', '-lncheck', 'final',
               '-metadir', str((directory / (config.stem + '-states')).resolve()), str(spec.resolve())]
    with (directory / 'tlc.log').open('wb') as stream:
        stream.write(f'COMMAND_STARTED: {command!r}\n'.encode('utf-8'))
        stream.flush()
        try:
            result = subprocess.run(command, cwd=directory, stdout=stream, stderr=subprocess.STDOUT, timeout=900)
        except subprocess.TimeoutExpired:
            stream.write(b'\nTIMEOUT: TLC exceeded 900 seconds\n')
            raise ValueError('TLC exceeded its 900 second bound') from None
        except OSError as error:
            stream.write(f'\nTOOL_FAILURE: {error}\n'.encode('utf-8', 'backslashreplace'))
            raise ValueError(f'TLC could not start: {error}') from None
    return result.returncode, (directory / 'tlc.log').read_text(encoding='utf-8')


LEDGER = ROOT / 'docs/reference/parity-ledger.json'


def reviewed_digests(names):
    """The reviewed digest for each named pinned file, from the parity ledger.

    `docs/reference/parity-ledger.json#inventory.files` records the digest of the
    exact upstream bytes a review approved. Comparing the files this gate runs
    against it is what makes "the documented configuration bytes" true: a
    mutated `FIX_MODE` that still fails its property would otherwise pass.
    Unknown names and unreadable entries fail closed.
    """
    inventory = json.loads(LEDGER.read_text(encoding='utf-8'))['inventory']['files']
    if not isinstance(inventory, dict) or not inventory:
        raise ValueError('parity ledger has no reviewed file digests')
    missing = sorted(name for name in names if inventory.get(f'specs/tla/{name}') is None)
    if missing:
        raise ValueError('parity ledger has no reviewed digest for: ' + ', '.join(missing))
    return {name: inventory[f'specs/tla/{name}'] for name in names}


def check(output, jar, manifest, *, offline):
    """Run every registered control, its non-vacuity companion and positive models.

    TLC writes exploration artefacts next to the module it runs, so each case
    executes a scratch copy of the pinned `specs/tla` modules; the verified
    upstream tree stays byte-identical. Every control and standalone positive
    model owns its own output directory and metadir.
    """
    tree = sources(manifest, offline=offline)['fortress'] / 'specs/tla'
    names = {control[key] for control in CONTROLS for key in ('module', 'config', 'positive')}
    names.update(model[key] for model in POSITIVE_MODELS for key in ('module', 'config'))
    output_directories = [control['config'].removesuffix('.cfg') for control in CONTROLS]
    output_directories += [model['config'].removesuffix('.cfg') for model in POSITIVE_MODELS]
    if len(output_directories) != len(set(output_directories)):
        raise ValueError('registered configs share an output directory')
    metadirs = output_directories + [control['positive'].removesuffix('.cfg') for control in CONTROLS]
    if len(metadirs) != len(set(metadirs)):
        raise ValueError('registered configs share a metadir')
    reviewed = reviewed_digests(names)
    missing_inputs = sorted(name for name in names if not (tree / name).is_file())
    if missing_inputs:
        raise ValueError('registered specs/tla inputs missing: ' + ', '.join(missing_inputs))
    # Track the whole pinned tree, not only the registered names: a TLC artefact
    # written next to any other module must fail the run too.
    before = {path: digest(path) for path in sorted(tree.glob('*.tla')) + sorted(tree.glob('*.cfg'))}
    for name in sorted(names):
        if before[tree / name] != reviewed[name]:
            raise ValueError(f'registered specs/tla/{name} differs from the reviewed parity-ledger bytes')
    models = output / 'models'
    models.mkdir(parents=True, exist_ok=True)
    for path in before:
        (models / path.name).write_bytes(path.read_bytes())
    rows = []
    for control in CONTROLS:
        module, config = models / control['module'], models / control['config']
        positive = models / control['positive']
        for path in (module, config, positive):
            if not path.is_file():
                raise ValueError(f'registered control input missing: {path.name}')
        directory = output / config.stem
        directory.mkdir(parents=True, exist_ok=True)
        # Positive first: it proves the jar and module reach a complete search,
        # so a negative result below cannot be an analyse-and-die artefact.
        code, log = run_tlc(jar, directory, module, positive)
        verified = outcome(code, log, config.stem + ':positive', expected=None)
        (directory / 'positive.log').write_text(log, encoding='utf-8')
        code, log = run_tlc(jar, directory, module, config)
        rejected = outcome(code, log, config.stem, expected=control['counterexample'])
        rows.append({'config': control['config'], 'module': control['module'], 'positive_config': control['positive'],
                     'config_sha256': before[tree / control['config']], 'positive_sha256': before[tree / control['positive']],
                     'counterexample': rejected['counterexample'], 'positive_exit': verified['returncode'],
                     'positive_states': verified['distinct_states'], 'exit': rejected['returncode'],
                     'control_states': rejected['distinct_states'],
                     'log_sha256': digest(directory / 'tlc.log')})
        print(f'{config.stem}: rejected as required ({rejected["counterexample"]!r}, '
              f'positive {verified["distinct_states"]} distinct states)', flush=True)
    model_rows = []
    for model in POSITIVE_MODELS:
        module, config = models / model['module'], models / model['config']
        for path in (module, config):
            if not path.is_file():
                raise ValueError(f'registered positive model input missing: {path.name}')
        directory = output / config.stem
        directory.mkdir(parents=True, exist_ok=True)
        code, log = run_tlc(jar, directory, module, config)
        verified = outcome(code, log, config.stem + ':model', expected=None)
        model_rows.append({'config': model['config'], 'module': model['module'], 'verdict': 'verified',
                           'exit': verified['returncode'], 'distinct_states': verified['distinct_states'],
                           'config_sha256': before[tree / model['config']],
                           'module_sha256': before[tree / model['module']],
                           'log_sha256': digest(directory / 'tlc.log')})
        print(f'{config.stem}: verified ({verified["distinct_states"]} distinct states)', flush=True)
    require_unchanged('pinned TLA sources', before,
                      {path: digest(path) for path in sorted(tree.glob('*.tla')) + sorted(tree.glob('*.cfg'))})
    return rows, model_rows


def main():
    parser = OwnedReceiptParser(description=__doc__, receipt='receipt.json')
    parser.add_argument('--tlc-jar', type=Path, default=CACHE / 'tla2tools.jar')
    parser.add_argument('--offline', action='store_true')
    parser.add_argument('--output', type=Path, default=CACHE / 'results/formal-controls')
    args = parser.parse_args()
    with parser.claim_output(args.output):
        return run(args)


def run(args):
    args.output.mkdir(parents=True, exist_ok=True)
    receipt = args.output / 'receipt.json'
    receipt.unlink(missing_ok=True)
    identity = git_identity()
    manifest_bytes = (ROOT / 'docs/reference/pins.json').read_bytes()
    manifest = parse_manifest(manifest_bytes)
    artifact = manifest['artifacts'][ARTIFACT]
    jar_source, jar_digest = ROOT / artifact['repository_path'], artifact['digest']
    ensure_jar(args.tlc_jar, jar_source, jar_digest)
    probe = subprocess.run(['java', '-version'], capture_output=True, text=True, encoding='utf-8', timeout=20)
    if probe.returncode:
        raise ValueError('Java version probe failed')
    controls, positive_models = check(args.output, args.tlc_jar.resolve(), manifest, offline=args.offline)
    require_unchanged('pin manifest', manifest_bytes, (ROOT / 'docs/reference/pins.json').read_bytes())
    require_unchanged('repository identity', identity, git_identity())
    receipt.write_text(json.dumps({
        'format': 1, 'complete': True, 'passed': True,
        'upstream_revision': manifest['sources']['fortress']['revision'],
        'manifest_sha256': digest(ROOT / 'docs/reference/pins.json'),
        'commit': identity['commit'], 'working_tree_dirty': identity['working_tree_dirty'],
        'java_version': (probe.stdout + probe.stderr).strip(), 'TLC_sha256': jar_digest,
        'controls': controls, 'positive_models': positive_models}, indent=2) + '\n')
    print(f'formal controls: {len(controls)} registered counterexamples reproduced, '
          f'{len(positive_models)} positive models verified', flush=True)


if __name__ == '__main__':
    main()
