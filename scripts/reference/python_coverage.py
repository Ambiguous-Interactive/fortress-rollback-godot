#!/usr/bin/env python3
"""Run a tracked unittest file in a fresh Python process for coverage certification."""
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import sys
import tempfile
import unittest

from fetch import CACHE, MANIFEST, ROOT, digest
import native_p2p_coverage
from receipt_arguments import OwnedReceiptParser

UNIT_KIND = 'python-unittest'
SPECTATOR_KIND = 'spectator-model'
SPECTATOR_SCRIPT = 'scripts/oracle/spectator_runtime.py'
UNIT_FILE = re.compile(r'scripts/(oracle|reference|tests)/test_[a-zA-Z0-9_]+\.py')
RECEIPT_NAME = 'python-unittest.json'


def mapping_supported(script, case):
    return (UNIT_FILE.fullmatch(script) is not None or (script, case) == (SPECTATOR_SCRIPT, 'check')
            or (script == native_p2p_coverage.SCRIPT and case in native_p2p_coverage.CASES))


def envelope_error(receipt, commit, pins_digest):
    if type(receipt) is not dict or type(receipt.get('format')) is not int or receipt['format'] != 1:
        return 'Python receipt format differs'
    if receipt.get('passed') is not True or receipt.get('complete') is not True:
        return 'Python receipt did not pass complete work'
    if receipt.get('commit') != commit or receipt.get('working_tree_dirty') is not False:
        return 'Python receipt commit or clean checkout differs from the candidate'
    field = 'manifest_sha256' if receipt.get('kind') == SPECTATOR_KIND else 'pin_manifest_sha256'
    if receipt.get(field) != pins_digest:
        return 'Python receipt pin manifest digest differs from this repository'
    return None


def unit_error(receipt, script, case, root, registered):
    if receipt.get('script') != script:
        return 'Python receipt did not execute the mapped test file'
    if receipt.get('source_sha256') != digest(root / script):
        return 'Python receipt source digest differs from the mapped test file'
    if receipt.get('python_version') != python_version() or receipt.get('python_sha256') != digest(Path(sys.executable)):
        return 'Python receipt interpreter differs from the verifying interpreter'
    inventory, verdicts = receipt.get('inventory'), receipt.get('verdicts')
    if (type(inventory) is not list or not inventory or any(type(name) is not str or not name for name in inventory)
            or type(verdicts) is not dict or len(inventory) != len(verdicts) or set(inventory) != set(verdicts)
            or any(verdict not in ('passed', 'skipped') for verdict in verdicts.values())):
        return 'Python test inventory is incomplete or malformed'
    if inventory != registered(script, root):
        return 'Python receipt inventory differs from registered unittest cases'
    if case is not None and verdicts.get(case) != 'passed':
        return f'{case} was not passed in the Python receipt'
    if case is None and any(verdict != 'passed' for verdict in verdicts.values()):
        return 'Python test file did not pass every discovered case'
    return None


def receipt_error(receipt, script, case, root, commit, pins_digest, *, seed, registered, spectator, p2p=None):
    if error := envelope_error(receipt, commit, pins_digest):
        return error
    if seed != 0:
        return 'Python coverage uses seed 0 for deterministic suites and witnesses'
    if receipt.get('kind') == UNIT_KIND and UNIT_FILE.fullmatch(script):
        if type(receipt.get('seed')) is not int or receipt['seed'] != seed:
            return 'Python receipt seed differs from the declared result'
        return unit_error(receipt, script, case, root, registered)
    if receipt.get('kind') == SPECTATOR_KIND and (script, case) == (SPECTATOR_SCRIPT, 'check'):
        return spectator(receipt)
    if receipt.get('kind') == native_p2p_coverage.KIND and script == native_p2p_coverage.SCRIPT and p2p:
        return p2p(receipt, case)
    return 'receipt did not execute the mapped Python script or witness'


class CaseResults(unittest.TextTestResult):
    def __init__(self, *args):
        super().__init__(*args)
        self.verdicts = {}

    def record(self, test, verdict):
        if test.id() in self.verdicts:
            raise ValueError('unittest reported a case twice')
        self.verdicts[test.id()] = verdict

    def addSuccess(self, test):
        super().addSuccess(test)
        self.record(test, 'passed')

    def addSkip(self, test, reason):
        super().addSkip(test, reason)
        self.record(test, 'skipped')

    def addExpectedFailure(self, test, error):
        super().addExpectedFailure(test, error)
        self.record(test, 'skipped')


def suite_ids(suite):
    for test in suite:
        if isinstance(test, unittest.TestSuite):
            yield from suite_ids(test)
        else:
            yield test.id()


def discover_suite(script):
    path = ROOT / script
    top_level = ROOT / 'scripts' if path.parent.name == 'tests' else path.parent
    loader = unittest.TestLoader()
    suite = loader.discover(str(path.parent), pattern=path.name, top_level_dir=str(top_level))
    prefix = '.'.join(path.relative_to(top_level).with_suffix('').parts) + '.'
    names = list(suite_ids(suite))
    if loader.errors or not names or len(names) != len(set(names)) or any(not name.startswith(prefix) for name in names):
        raise ValueError('unittest discovery did not return unique cases from the selected file')
    return suite, prefix, names


def worker(script, observation, list_only=False):
    suite, prefix, names = discover_suite(script)
    inventory = [name.removeprefix(prefix) for name in names]
    if list_only:
        observation.write_text(json.dumps(inventory), encoding='utf-8')
        return 0
    result = unittest.TextTestRunner(verbosity=2, resultclass=CaseResults).run(suite)
    if not result.wasSuccessful() or list(result.verdicts) != names:
        return 1
    observation.write_text(json.dumps({
        'inventory': inventory,
        'verdicts': {name.removeprefix(prefix): verdict for name, verdict in result.verdicts.items()},
    }), encoding='utf-8')
    return 0


def tracked_test_path(value):
    if not UNIT_FILE.fullmatch(value):
        raise ValueError('select a test_*.py file under scripts/oracle, scripts/reference or scripts/tests')
    if (ROOT / value).resolve() != ROOT / value or not (ROOT / value).is_file():
        raise ValueError('the selected unittest file is missing or a symbolic link')
    return value


def python_version():
    return f'{platform.python_implementation()} {platform.python_version()}'


def worker_command(root, script, scratch, mode):
    environment = {name: value for name, value in os.environ.items() if not name.startswith('PYTHON')}
    environment.update(PYTHONHASHSEED='0', PYTHONIOENCODING='utf-8')
    interpreter = Path(sys.executable).resolve()
    path = root / 'scripts/reference/python_coverage.py'
    observed = scratch / 'observed.json'
    command = [str(interpreter), '-s', '-B', '-X', f'pycache_prefix={scratch}', str(path), mode, script, str(observed)]
    return command, environment, observed


def registered_cases(script, root):
    from owned_process import run as run_owned
    scratch = root / '.cache/scratch'
    scratch.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='python-unittest-list-', dir=scratch) as directory:
        command, environment, observed = worker_command(root, script, Path(directory), '--list')
        status, _ = run_owned(command, environment, Path(directory) / 'unittest-list.log', 30, cwd=root)
        if status or not observed.is_file():
            raise ValueError(f'Python case discovery failed for {script}')
        return json.loads(observed.read_text(encoding='utf-8'))


def run(script, output):
    sys.path.insert(0, str(ROOT / 'scripts'))
    from native_source_snapshot import git, inventory, source_paths
    from owned_process import run as run_owned

    command_log = output / 'python-unittest.log'
    receipt = output / RECEIPT_NAME
    receipt.unlink(missing_ok=True)
    command_log.unlink(missing_ok=True)
    script = tracked_test_path(script)
    git(ROOT, 'ls-files', '--error-unmatch', '--', script)
    if git(ROOT, 'status', '--porcelain'):
        raise ValueError('Python coverage requires a clean checkout')

    commit = git(ROOT, 'rev-parse', 'HEAD').strip()
    source = inventory(ROOT, source_paths(ROOT))
    interpreter = Path(sys.executable).resolve()
    interpreter_digest = digest(interpreter)
    with tempfile.TemporaryDirectory(prefix='.python-unittest-', dir=output) as directory:
        scratch = Path(directory)
        command, environment, observation = worker_command(ROOT, script, scratch, '--worker')
        status, detail = run_owned(command, environment, command_log, 300, cwd=ROOT)
        command_log.write_text(detail, encoding='utf-8')
        if status or not observation.is_file():
            raise ValueError(f'bounded unittest run failed or was incomplete (exit {status}); inspect {command_log}')
        if (commit != git(ROOT, 'rev-parse', 'HEAD').strip() or git(ROOT, 'status', '--porcelain')
                or source != inventory(ROOT, source_paths(ROOT)) or interpreter_digest != digest(interpreter)):
            raise ValueError('Python coverage inputs changed during execution')
        observed = json.loads(observation.read_text(encoding='utf-8'))
        passed = sum(verdict == 'passed' for verdict in observed['verdicts'].values())
        report = {'format': 1, 'kind': UNIT_KIND, 'passed': True, 'complete': True, 'commit': commit,
                  'working_tree_dirty': False, 'pin_manifest_sha256': source[MANIFEST.relative_to(ROOT).as_posix()]['sha256'],
                  'python_version': python_version(),
                  'python_sha256': interpreter_digest, 'script': script, 'source_sha256': source[script]['sha256'],
                  'seed': 0, **observed}
        temporary = scratch / RECEIPT_NAME
        temporary.write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
        temporary.replace(receipt)
    print(f'Python coverage: {script}, {passed}/{len(observed["inventory"])} cases passed')
    return 0


def main():
    if len(sys.argv) == 4 and sys.argv[1] in ('--worker', '--list'):
        return worker(tracked_test_path(sys.argv[2]), Path(sys.argv[3]), list_only=sys.argv[1] == '--list')
    parser = OwnedReceiptParser(description=__doc__, receipt=RECEIPT_NAME)
    parser.add_argument('script', help='tracked repository unittest file')
    parser.add_argument('--output', type=Path, default=CACHE / 'results/coverage-python')
    args = parser.parse_args()
    try:
        with parser.claim_output(args.output):
            return run(args.script, args.output.resolve())
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        print(f'Python coverage failed: {error}', file=sys.stderr)
        return 1


if __name__ == '__main__':
    raise SystemExit(main())
