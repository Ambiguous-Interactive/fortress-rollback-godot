#!/usr/bin/env python3
"""Serialize pinned editor exports that publish through one fixed temp file.

Godot 4.7.2 resolves the export configuration file from
`EditorPaths::get_temp_dir()` (`editor/export/editor_export_platform.cpp`,
`get_temp_dir().path_join("tmp" + config_file)`), and that directory is
`OS::get_singleton()->get_temp_path()`
(`editor/file_system/editor_paths.cpp`). `OS_Unix::get_temp_path()` returns
the literal `/tmp` on every Unix host (`drivers/unix/os_unix.cpp`), so it
ignores `TMPDIR` and every `XDG_*` variable.

Two editor exports therefore publish the same `/tmp/tmpproject.binary`: each
renames its own temporary file onto that path, reads it back and removes it.
The window is about a millisecond. When two exports overlap, the second export
removes a file the first already removed
(`ERROR: Cannot remove non-existent file or directory: '/tmp/tmpproject.binary'`)
or reads the other project's settings into its own package (issue #674).

Godot 4.3 is unaffected in this harness because it resolves the same file from
`EditorPaths::get_cache_dir()`, and every reference export gives its project
its own `XDG_CACHE_HOME`. The lock still covers 4.3: one export at a time is
correct for both pins, and the cost is a few seconds of wall time.

The lock ends with its owner: the kernel releases a held lock when the process
that owns it dies, so a crashed export never blocks the next one. Continuous
integration runs one job per machine, so the lock is free there unless a lane
runs several exports at once, which is exactly the collision this removes.

The lock directory defaults to a per-account path, like the host-capacity
lease, so one account's exports cannot fail because another account owns a
lock file it may not open. Two accounts that share `/tmp/tmpproject.binary`
still need one directory: set `FORTRESS_EDITOR_TEMP_DIR` to an absolute path
whose mode lets every exporter open it (for example a shared group directory).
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
# Godot 4.7.2 adds `--export-patch`, which saves through `save_pack` and so
# exports the same `project.binary`; 4.3 has no patch export.
EXPORT_FLAGS = ('--export-release', '--export-debug', '--export-pack', '--export-patch')
# The kernel releases the lock when its owner dies; this only bounds a wave.
DEFAULT_TIMEOUT_SECONDS = 600.0


class ExportLockTimeout(RuntimeError):
    """Another export held the shared temp file for the whole wait budget."""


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


def _claim_lock_file(path: Path) -> None:
    """Create the lock file readable and writable by every exporter.

    The usual umask makes a new file `0644`, which is unwritable for another
    account that shares `FORTRESS_EDITOR_TEMP_DIR`. A fresh file is opened
    exclusively and then set to `0666`, so every configured exporter can open
    it. An existing file's mode is left alone: its owner already chose those
    permissions, and a silent chmod would surprise a shared installation.
    """
    try:
        descriptor = os.open(path, os.O_CREAT | os.O_EXCL | os.O_RDWR, 0o666)
    except FileExistsError:
        return
    try:
        os.fchmod(descriptor, 0o666)
    finally:
        os.close(descriptor)


@contextmanager
def exclusive(*, command=None, cancel=None, timeout: float = DEFAULT_TIMEOUT_SECONDS):
    """Hold the one editor-export temp file for the whole call.

    Raises `ExportLockTimeout` when the wait budget runs out; that type is a
    `RuntimeError`, so a caller already handling a failed command handles it
    too.
    """
    directory = _lock_directory()
    directory.mkdir(parents=True, exist_ok=True)
    path = directory / 'export.lock'
    _claim_lock_file(path)
    handle = path.open('a+')
    held_by: str | None = None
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
            held_by = held_by or _holder(path)
            if time.monotonic() >= deadline:
                raise ExportLockTimeout(
                    f'the editor export temp file stayed held: {held_by}. '
                    'Another export runs on this machine; wait for it or stop it.'
                )
            time.sleep(0.05)
        # Record after the lock is held and before yield, so a waiter that
        # reads during the write never sees an empty file for long.
        recorded = ' '.join(command) if command else ' '.join(sys.argv)
        handle.seek(0)
        handle.truncate()
        handle.write(json.dumps({'pid': os.getpid(), 'command': recorded}, sort_keys=True) + '\n')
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
    with exclusive(command=command, cancel=cancel, timeout=timeout):
        yield
