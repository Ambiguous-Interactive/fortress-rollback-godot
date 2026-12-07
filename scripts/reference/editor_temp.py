#!/usr/bin/env python3
"""Serialize pinned editor exports that publish through one fixed temp file.

Godot 4.7.2 resolves the export configuration file from
`EditorPaths::get_temp_dir()` (`editor/export/editor_export_platform.cpp`,
`get_temp_dir().path_join("tmp" + config_file)`), and that directory is
`OS::get_singleton()->get_temp_path()`
(`editor/file_system/editor_paths.cpp`). `OS_Unix::get_temp_path()` returns
the literal `/tmp` on every Unix host (`drivers/unix/os_unix.cpp`), so it
ignores `TMPDIR` and every `XDG_*` variable.

Two editor exports on one machine therefore publish the same
`/tmp/tmpproject.binary`: each renames its own temporary file onto that path,
reads it back and removes it. The window is about a millisecond. When two
exports overlap, the second export removes a file the first already removed
(`ERROR: Cannot remove non-existent file or directory: '/tmp/tmpproject.binary'`)
or reads the other project's settings into its own package (issue #674).

Godot 4.3 is unaffected in this harness because it resolves the same file from
`EditorPaths::get_cache_dir()`, and every reference export gives its project
its own `XDG_CACHE_HOME`. The lock still covers 4.3: one host-wide export at a
time is correct for both pins, and the cost is a few seconds of wall time.

The lock ends with its owner: the kernel releases a held lock when the process
that owns it dies, so a crashed export never blocks the next one. Continuous
integration runs one job per machine, so the lock is free there unless a lane
runs several exports at once, which is exactly the collision this removes.
"""

from __future__ import annotations

import errno
import fcntl
import json
import os
import sys
import time
from contextlib import contextmanager
from pathlib import Path

# Every pinned editor flag that writes the export configuration temp file.
EXPORT_FLAGS = ('--export-release', '--export-debug', '--export-pack')
# The kernel releases the lock when its owner dies; this only bounds a wave.
DEFAULT_TIMEOUT_SECONDS = 600.0


def _lock_directory() -> Path:
    configured = os.environ.get('FORTRESS_EDITOR_TEMP_DIR')
    if configured is None:
        return Path('/tmp') / f'fortress-rollback-editor-temp-{os.getuid()}'
    if not configured.strip() or not Path(configured).is_absolute():
        raise ValueError('FORTRESS_EDITOR_TEMP_DIR must be a nonempty absolute directory')
    return Path(configured).resolve()


def exporting(command) -> bool:
    """True when this command runs a pinned editor export."""
    return any(flag in command for flag in EXPORT_FLAGS)


def _holder(path: Path) -> str:
    try:
        record = json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return 'the holder did not record itself'
    if not isinstance(record, dict):
        return 'the holder did not record itself'
    return f"process {record.get('pid', 'unknown')} running \"{record.get('command', 'unknown command')}\""


@contextmanager
def exclusive(*, cancel=None, timeout: float = DEFAULT_TIMEOUT_SECONDS):
    """Hold the host's one editor-export temp file for the whole call."""
    directory = _lock_directory()
    directory.mkdir(parents=True, exist_ok=True)
    path = directory / 'export.lock'
    handle = path.open('a+')
    deadline = time.monotonic() + max(0.0, timeout)
    try:
        while True:
            if cancel is not None:
                cancel.refuse_cancelled()
            try:
                fcntl.flock(handle.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except OSError as error:
                if error.errno not in (errno.EACCES, errno.EAGAIN):
                    raise
            if time.monotonic() >= deadline:
                raise ValueError(
                    f'the editor export temp file stayed held: {_holder(path)}. '
                    'Another export runs on this machine; wait for it or stop it.'
                )
            time.sleep(0.05)
        handle.seek(0)
        handle.truncate()
        handle.write(json.dumps({'pid': os.getpid(), 'command': ' '.join(sys.argv)}, sort_keys=True) + '\n')
        handle.flush()
        yield
    finally:
        handle.close()


@contextmanager
def serialized(command, *, cancel=None, timeout: float = DEFAULT_TIMEOUT_SECONDS):
    """Serialize only the commands that write the shared export temp file."""
    if not exporting(command):
        yield
        return
    with exclusive(cancel=cancel, timeout=timeout):
        yield
