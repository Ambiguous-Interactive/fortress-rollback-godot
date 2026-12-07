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

The lock file sits beside the contended file, in the same directory the editor
writes the configuration through, so every process that shares
`tmpproject.binary` also shares one lock name. Deriving the path from the
account id would instead give two accounts two locks over one file. The lock
file opens no-follow and is set to `0666` on creation, because the usual `022`
umask leaves `0644` and a second account could not open it. `sticky /tmp`
keeps other accounts from removing or renaming that file; it does not block
the open and lock this needs. `FORTRESS_EDITOR_TEMP_DIR` overrides the
directory for a host whose editors use a different temp path.
"""

from __future__ import annotations

import errno
import fcntl
import json
import os
import stat
import sys
import tempfile
import time
from contextlib import contextmanager
from pathlib import Path

# Every pinned editor flag that writes the export configuration temp file.
# Godot 4.7.2 adds `--export-patch`, which saves through `save_pack` and so
# exports the same `project.binary`; 4.3 has no patch export.
EXPORT_FLAGS = ('--export-release', '--export-debug', '--export-pack', '--export-patch')
# The kernel releases the lock when its owner dies; this only bounds a wave.
DEFAULT_TIMEOUT_SECONDS = 600.0
# A killed creator leaves its scratch file; sweep only ones this old.
STALE_SCRATCH_SECONDS = 3600.0
# The name Godot gives the shared file, and so the stem its lock uses.
TEMP_FILE = 'tmpproject.binary'
LOCK_NAME = TEMP_FILE + '.lock'


class ExportLockTimeout(RuntimeError):
    """Another export held the shared temp file for the whole wait budget."""


def _lock_directory() -> Path:
    configured = os.environ.get('FORTRESS_EDITOR_TEMP_DIR')
    if configured is None:
        # The editors resolve this from OS::get_temp_path(), the literal /tmp.
        return Path('/tmp')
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


def _open_lock(path: Path) -> tuple[int, bool]:
    """Open the shared lock file without following a planted symlink.

    A predictable name in a shared directory can be replaced by a symlink to a
    file the caller may write. `O_NOFOLLOW` refuses that, and only a regular
    file is accepted.

    A new lock file is published atomically at mode `0666`: the usual `022`
    umask would otherwise leave `0644`, and a second account could neither
    open it nor wait for it. Preparing the file beside the target and linking
    it into place means no account can ever see the half-made file, and a
    creator that dies leaves at most an unreferenced scratch file. An existing
    lock file keeps the mode its owner chose.

    A lock file this module did not create may be readable but not writable to
    the caller. `flock` works on a read-only descriptor, so such a file still
    excludes correctly; only the holder record is skipped, because writing it
    needs write access.
    """
    options = os.O_NOFOLLOW | os.O_CLOEXEC
    writable = True
    try:
        descriptor = os.open(path, options | os.O_RDWR)
    except FileNotFoundError:
        descriptor = _publish_lock(path, options | os.O_RDWR)
    except PermissionError:
        # `O_NONBLOCK` matters: a FIFO planted at this name would otherwise
        # block this open forever, before any wait budget exists. The
        # regular-file check below refuses it immediately.
        descriptor = os.open(path, options | os.O_RDONLY | os.O_NONBLOCK)
        writable = False
    if not stat.S_ISREG(os.fstat(descriptor).st_mode):
        os.close(descriptor)
        raise ValueError(f'the editor export lock is not a regular file: {path}')
    return descriptor, writable


def _publish_lock(path: Path, options: int) -> int:
    """Create the lock file at `0666` and link it into place in one step.

    A creator killed between the scratch `mkstemp` and its unlink leaves that
    scratch file behind. It is inert (not the lock name) but untidy, so the
    next publish sweeps stale siblings older than `STALE_SCRATCH_SECONDS`.
    """
    descriptor, staged = tempfile.mkstemp(prefix=path.name + '.', dir=path.parent)
    try:
        os.fchmod(descriptor, 0o666)
        try:
            os.link(staged, path)
        except FileExistsError:
            # Another account published first; its file is already complete.
            pass
    finally:
        os.unlink(staged)
        os.close(descriptor)
    _sweep_scratch(path)
    return os.open(path, options)


def _sweep_scratch(path: Path) -> None:
    """Remove scratch files a killed creator left; never touch a live one."""
    cutoff = time.time() - STALE_SCRATCH_SECONDS
    for candidate in path.parent.glob(path.name + '.*'):
        try:
            if candidate.is_file() and candidate.stat().st_mtime < cutoff:
                candidate.unlink()
        except OSError:
            # Another creator may already have swept it, or it is not ours.
            continue


@contextmanager
def exclusive(*, command=None, cancel=None, timeout: float = DEFAULT_TIMEOUT_SECONDS):
    """Hold the one editor-export temp file for the whole call.

    Yields the lock descriptor. Passing it to the editor child keeps the lock
    held until every process that can write the shared file exits, because a
    `flock` belongs to the open file description both processes share. Without
    that, a harness that dies would release the lock while its editor keeps
    writing.

    Raises `ExportLockTimeout` when the wait budget runs out; that type is a
    `RuntimeError`, so a caller already handling a failed command handles it
    too.
    """
    directory = _lock_directory()
    directory.mkdir(parents=True, exist_ok=True)
    path = directory / LOCK_NAME
    descriptor, writable = _open_lock(path)
    handle = os.fdopen(descriptor, 'r+' if writable else 'r')
    deadline = time.monotonic() + max(0.0, timeout)
    try:
        while True:
            if cancel is not None:
                cancel.refuse_cancelled()
            try:
                fcntl.flock(handle.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError as error:
                if error.errno not in (errno.EACCES, errno.EAGAIN):
                    raise
            else:
                # Another actor can remove the path between our open and our
                # lock, leaving us holding an inode nobody else will open. A
                # `tmp` cleaner or an `rm` is enough. Re-check through the path
                # and only enter when it names this very file.
                try:
                    if os.stat(path).st_ino == os.fstat(handle.fileno()).st_ino:
                        break
                except FileNotFoundError:
                    pass
                handle.close()
                descriptor, writable = _open_lock(path)
                handle = os.fdopen(descriptor, 'r+' if writable else 'r')
            if time.monotonic() >= deadline:
                # The record is best-effort. Another account can hold the lock
                # after refreshing the file read-only, and a read-only waiter
                # cannot refresh it at all, so name it as the last record
                # rather than claiming to know the current owner.
                raise ExportLockTimeout(
                    f'the editor export temp file stayed held. Last recorded holder: {_holder(path)}. '
                    'Another export runs on this machine; wait for it or stop it.'
                )
            time.sleep(0.05)
        # Record after the lock is held and before the caller runs, so a waiter
        # that reads during the write never sees an empty file for long. A
        # read-only file still excludes; only this diagnostic is skipped.
        if writable:
            recorded = ' '.join(command) if command else ' '.join(sys.argv)
            handle.seek(0)
            handle.truncate()
            handle.write(json.dumps({'pid': os.getpid(), 'command': recorded}, sort_keys=True) + '\n')
            handle.flush()
        yield handle.fileno()
    finally:
        handle.close()


@contextmanager
def serialized(command, *, cancel=None, timeout: float = DEFAULT_TIMEOUT_SECONDS):
    """Serialize only the commands that write the shared export temp file.

    Yields the held lock descriptor for an export and `None` otherwise, so the
    caller can pass it to the child it starts.
    """
    if not exporting(command):
        yield None
        return
    with exclusive(command=command, cancel=cancel, timeout=timeout) as lock:
        yield lock
