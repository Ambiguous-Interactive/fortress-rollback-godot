"""Run and validate an indexed TLC trace over an unchanged pinned model."""
import re
import subprocess
from tempfile import TemporaryDirectory

from launch import digest


def run_tlc(command, directory, log, *, timeout=60):
    with log.open('wb') as stream:
        stream.write(f'COMMAND_STARTED: {command!r}\n'.encode('utf-8'))
        stream.flush()
        try:
            result = subprocess.run(command, cwd=directory, stdout=stream, stderr=subprocess.STDOUT, timeout=timeout)
        except subprocess.TimeoutExpired:
            stream.write(f'\nTIMEOUT: TLC exceeded {timeout} seconds\n'.encode('utf-8'))
            raise
        except OSError as error:
            stream.write(f'\nTOOL_FAILURE: {error}\n'.encode('utf-8', errors='backslashreplace'))
            raise
    try:
        return result.returncode, log.read_text(encoding='utf-8')
    except UnicodeDecodeError as error:
        with log.open('ab') as stream:
            stream.write(b'\nTOOL_FAILURE: invalid UTF-8 in TLC output\n')
        raise ValueError(f'TLC output is not valid UTF-8, see {log}') from error


def run_model(directory, jar, module):
    log = directory / 'tlc.log'
    with TemporaryDirectory(dir=directory.resolve()) as temporary:
        command = ['java', '-XX:+UseParallelGC', f'-Djava.io.tmpdir={temporary}', '-cp', str(jar), 'tlc2.TLC',
                   '-workers', '1', '-seed', '0', '-fp', '0', '-noGenerateSpecTE', '-metadir', temporary, module]
        returncode, output = run_tlc(command, directory, log)
    return returncode, output


def check_trace(directory, jar, upstream_model, adapter, rows, config, *, consumed, blocked=False, dependencies=()):
    directory.mkdir(exist_ok=True)
    for module in (adapter, upstream_model, *dependencies):
        (directory / module.name).write_bytes(module.read_bytes())
    name, contents = rows
    row_module = directory / name
    row_module.write_text(contents)
    configuration = directory / adapter.with_suffix('.cfg').name
    configuration.write_text(config)
    log = directory / 'tlc.log'
    returncode, output = run_model(directory, jar, adapter.stem)
    if blocked:
        indices = [int(value) for value in re.findall(r'^/\\ traceIndex = (\d+)$', output, re.MULTILINE)]
        if returncode != 11 or 'Error: Deadlock reached.' not in output or indices != list(range(consumed + 1)):
            raise ValueError(f'model trace did not reject transition {consumed + 1}, see {log}')
    elif returncode != 0 or 'Model checking completed. No error has been found.' not in output:
        raise ValueError(f'observed trace failed TLC, see {log}')
    generated, distinct = complete_state_counts(output, log)
    if distinct != consumed + 1:
        raise ValueError(f'incomplete TLC trace, see {log}')
    return {'distinct_states': distinct, 'consumed_transitions': consumed, 'generated_states': generated,
            'exit_code': returncode, 'rows_sha256': digest(row_module), 'config_sha256': digest(configuration),
            'log_sha256': digest(log)}


def complete_state_counts(output, log):
    states = re.findall(r'(\d+) states generated, (\d+) distinct states found, (\d+) states left on queue\.', output)
    if len(states) != 1 or int(states[0][2]) != 0:
        raise ValueError(f'incomplete TLC state counts, see {log}')
    return tuple(map(int, states[0][:2]))
