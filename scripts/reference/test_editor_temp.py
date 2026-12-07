"""Self-test: the pinned editors' one shared export temp file has one owner.

Godot 4.7.2 resolves the export configuration file from
`OS::get_temp_path()`, which is the literal `/tmp` on Unix, so every editor
export publishes, reads and removes `/tmp/tmpproject.binary`
(`editor/export/editor_export_platform.cpp`, `editor/file_system/editor_paths.cpp`,
`drivers/unix/os_unix.cpp`). Two overlapping exports corrupt or fail each other
(#674). These tests pin the exclusive ownership that removes that window:

* an export command holds the export lock for its whole run;
* a second export waits instead of entering, and names the export it waits for;
* a non-export editor command is not serialized;
* the lock sits beside the contended file, so every sharing process uses it;
* the lock ends with its owner, so a crashed export never blocks the next one;
* a wait that runs out is a command failure, not a setup error;
* a fresh lock file is published complete at `0666`, keeps an existing mode,
  survives a creator that dies and refuses a planted symlink;
* a cancellation request stops a waiting export before it starts.
"""

import contextlib
import fcntl
import os
from pathlib import Path
import platform
import re
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))

import editor_temp
import godot_smoke

EXPORT = ['/editor', '--headless', '--path', '/project', '--export-release', 'Web', '/out/index.html']


class EditorTempTest(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.previous = os.environ.get('FORTRESS_EDITOR_TEMP_DIR')
        os.environ['FORTRESS_EDITOR_TEMP_DIR'] = self.directory.name

    def tearDown(self):
        if self.previous is None:
            os.environ.pop('FORTRESS_EDITOR_TEMP_DIR', None)
        else:
            os.environ['FORTRESS_EDITOR_TEMP_DIR'] = self.previous
        self.directory.cleanup()

    def hold_in_subprocess(self):
        """Start a process that takes the export lock and keeps it."""
        ready = Path(self.directory.name) / 'ready'
        script = (
            'import os, sys, time, pathlib\n'
            f'sys.path.insert(0, {str(Path(__file__).resolve().parent)!r})\n'
            'import editor_temp\n'
            f'os.environ["FORTRESS_EDITOR_TEMP_DIR"] = {self.directory.name!r}\n'
            'with editor_temp.exclusive():\n'
            f'    pathlib.Path({str(ready)!r}).write_text("held")\n'
            '    time.sleep(30)\n'
        )
        process = subprocess.Popen([sys.executable, '-c', script])
        deadline = time.time() + 10
        while not ready.exists() and time.time() < deadline:
            time.sleep(0.05)
        self.assertTrue(ready.exists(), 'the other export did not take the lock')
        return process

    def test_export_flags_are_recognized(self):
        for flag in ('--export-release', '--export-debug', '--export-pack', '--export-patch'):
            with self.subTest(flag=flag):
                self.assertTrue(editor_temp.exporting(['/editor', flag, 'Web', '/out']))

    def test_every_pinned_export_flag_is_covered(self):
        """The pinned editors' own help text names the flags the lock must cover."""
        arch = {'aarch64': 'arm64', 'arm64': 'arm64', 'x86_64': 'x86_64', 'amd64': 'x86_64'}.get(platform.machine().lower())
        if arch is None:
            self.skipTest(f'unsupported host architecture: {platform.machine()}')
        for version, expected in (('4.3', {'--export-release', '--export-debug', '--export-pack'}),
                                  ('4.7.2', {'--export-release', '--export-debug', '--export-pack', '--export-patch'})):
            with self.subTest(version=version):
                editor = Path(__file__).resolve().parents[2] / '.cache/reference/editors' / version / f'Godot_v{version}-stable_linux.{arch}'
                if not editor.is_file():
                    self.skipTest(f'pinned {version} editor is not installed')
                help_text = subprocess.run([str(editor), '--help'], capture_output=True, text=True, timeout=120).stdout
                offered = set(re.findall(r'--export-[a-z]+', help_text))
                self.assertEqual(offered, expected, version)
                self.assertTrue(offered <= set(editor_temp.EXPORT_FLAGS), f'{version} offers an unlocked export flag')

    def test_non_export_commands_are_not_serialized(self):
        for command in (['/editor', '--headless', '--path', '/project'],
                        ['/editor', '--editor', '--quit'],
                        ['/editor', '--version']):
            with self.subTest(command=command):
                self.assertFalse(editor_temp.exporting(command))

    def test_an_export_holds_the_lock_for_its_whole_run(self):
        seen = []
        with editor_temp.serialized(EXPORT):
            holder = Path(self.directory.name) / editor_temp.LOCK_NAME
            self.assertTrue(holder.exists())
            # Another process cannot take the lock while this one holds it.
            with self.assertRaises(editor_temp.ExportLockTimeout):
                with editor_temp.exclusive(timeout=0.0):
                    seen.append('entered')
        self.assertEqual(seen, [])

    def test_a_non_export_command_does_not_wait_for_an_export(self):
        started = time.time()
        with editor_temp.serialized(EXPORT):
            with editor_temp.serialized(['/editor', '--version']):
                pass
        self.assertLess(time.time() - started, 5)

    def test_a_second_export_waits_and_names_the_one_it_waits_for(self):
        held = threading.Event()
        released = threading.Event()

        def first():
            with editor_temp.exclusive(command=EXPORT):
                held.set()
                released.wait(timeout=10)

        worker = threading.Thread(target=first)
        worker.start()
        try:
            self.assertTrue(held.wait(timeout=10))
            with self.assertRaises(editor_temp.ExportLockTimeout) as raised:
                with editor_temp.exclusive(timeout=0.3):
                    pass
            message = str(raised.exception)
            self.assertIn('stayed held', message)
            # The record names the waiting export, not this test process.
            self.assertIn('--export-release', message)
            self.assertIn(f'process {os.getpid()}', message)
        finally:
            released.set()
            worker.join(timeout=10)

    def test_a_lock_wait_timeout_is_a_command_failure(self):
        """A queued export must reach callers that handle RuntimeError."""
        self.assertTrue(issubclass(editor_temp.ExportLockTimeout, RuntimeError))

    def test_the_default_lock_sits_beside_the_contended_file(self):
        """Every process that shares the temp file must also share one lock."""
        previous = os.environ.pop('FORTRESS_EDITOR_TEMP_DIR', None)
        try:
            directory = editor_temp._lock_directory()
        finally:
            if previous is not None:
                os.environ['FORTRESS_EDITOR_TEMP_DIR'] = previous
        # The editors resolve OS::get_temp_path(), the literal /tmp.
        self.assertEqual(directory, Path('/tmp'))
        self.assertEqual(editor_temp.LOCK_NAME, editor_temp.TEMP_FILE + '.lock')

    def test_a_shared_directory_must_be_absolute(self):
        for value in ('', '   ', 'relative/locks'):
            with self.subTest(value=value):
                os.environ['FORTRESS_EDITOR_TEMP_DIR'] = value
                with self.assertRaises(ValueError):
                    editor_temp._lock_directory()

    def test_a_fresh_shared_lock_file_is_writable_by_every_exporter(self):
        """Another account must be able to open the file, not fail on 0644."""
        with editor_temp.exclusive():
            path = Path(self.directory.name) / editor_temp.LOCK_NAME
            mode = path.stat().st_mode & 0o777
            self.assertEqual(mode & 0o222, 0o222, f'lock file is {oct(mode)}')

    def test_an_existing_lock_file_keeps_its_mode(self):
        path = Path(self.directory.name) / editor_temp.LOCK_NAME
        path.write_text('{}\n')
        path.chmod(0o600)
        with editor_temp.exclusive():
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)

    def test_a_foreign_read_only_lock_still_excludes(self):
        """A lock file this module did not make may be writable by its owner only."""
        path = Path(self.directory.name) / editor_temp.LOCK_NAME
        path.write_text('{"pid": 1, "command": "another account"}\n')
        path.chmod(0o400)
        real_open = os.open

        def read_only(target, flags, *arguments, **keywords):
            # A foreign 0400 file: read/write fails the way another account sees it.
            if os.fspath(target) == os.fspath(path) and flags & os.O_RDWR == os.O_RDWR:
                raise PermissionError(13, 'Permission denied', str(path))
            return real_open(target, flags, *arguments, **keywords)

        with mock.patch.object(editor_temp.os, 'open', side_effect=read_only):
            with editor_temp.exclusive(timeout=2.0):
                pass
        # The read-only foreign file is left exactly as its owner wrote it.
        self.assertEqual(path.read_text(), '{"pid": 1, "command": "another account"}\n')
        path.chmod(0o600)

    def test_a_removal_during_acquisition_is_retried(self):
        """A path removed between our open and our lock must not be entered.

        Without the inode recheck, the acquisition locks an inode nobody else
        will ever open, so the next export creates a fresh file at that path
        and runs beside this one.
        """
        os.environ['FORTRESS_EDITOR_TEMP_DIR'] = self.directory.name
        path = Path(self.directory.name) / editor_temp.LOCK_NAME
        real_flock = fcntl.flock
        calls = []

        def racing_flock(descriptor, operation):
            calls.append(operation)
            if len(calls) == 1:
                # The removal lands inside the acquisition window.
                path.unlink(missing_ok=True)
            return real_flock(descriptor, operation)

        with mock.patch.object(editor_temp.fcntl, 'flock', side_effect=racing_flock):
            with editor_temp.exclusive(command=EXPORT, timeout=5.0):
                held = os.stat(path).st_ino
                self.assertEqual(held, os.fstat(os.open(path, os.O_RDONLY)).st_ino)
        self.assertGreaterEqual(len(calls), 2, 'the shifted inode was not re-checked')

    def test_a_fifo_at_the_lock_name_cannot_block_creation(self):
        """A hostile FIFO must fail fast, not hang before any budget exists."""
        path = Path(self.directory.name) / editor_temp.LOCK_NAME
        os.mkfifo(path)
        path.chmod(0o400)  # forces the read-only fallback the hang needed
        started = time.monotonic()
        with self.assertRaises(ValueError) as raised:
            with editor_temp.exclusive(timeout=5.0):
                self.fail('a FIFO was accepted as the export lock')
        self.assertIn('not a regular file', str(raised.exception))
        self.assertLess(time.monotonic() - started, 5, 'the FIFO blocked the open')

    def test_a_paused_creator_is_never_swept(self):
        """An old scratch file belongs to a creator that may still be paused."""
        path = Path(self.directory.name) / editor_temp.LOCK_NAME
        paused = Path(self.directory.name) / (editor_temp.LOCK_NAME + '.paused01')
        paused.write_text('')
        paused.chmod(0o600)
        old = time.time() - 7200
        os.utime(paused, (old, old))
        path.unlink(missing_ok=True)
        with editor_temp.exclusive():
            pass
        self.assertTrue(paused.exists(), 'a paused creator lost its staged file')

    def test_each_publish_removes_its_own_scratch_file(self):
        path = Path(self.directory.name) / editor_temp.LOCK_NAME
        path.unlink(missing_ok=True)
        with editor_temp.exclusive():
            pass
        leftovers = [p for p in Path(self.directory.name).iterdir() if p.name.startswith(editor_temp.LOCK_NAME + '.')]
        self.assertEqual(leftovers, [], f'scratch files were left behind: {leftovers}')

    def test_a_missing_shared_directory_is_created(self):
        """A nested override directory must be created, not crash mkstemp."""
        target = Path(self.directory.name) / 'one' / 'two'
        os.environ['FORTRESS_EDITOR_TEMP_DIR'] = str(target)
        with editor_temp.exclusive():
            self.assertTrue((target / editor_temp.LOCK_NAME).is_file())

    def test_a_read_only_lock_excludes_across_processes(self):
        """A `0400` lock file must still exclude in a real process experiment.

        `flock` honours an exclusive lock on a descriptor opened `O_RDONLY`;
        the access mode only forbids writing the file's contents.
        """
        path = Path(self.directory.name) / editor_temp.LOCK_NAME
        path.write_text('{}\n')
        path.chmod(0o400)
        holder = subprocess.Popen([sys.executable, '-c', (
            'import fcntl, os, sys, time\n'
            f'fd = os.open({str(path)!r}, os.O_RDONLY)\n'
            'fcntl.flock(fd, fcntl.LOCK_EX)\n'
            'print("held", flush=True)\n'
            'time.sleep(20)\n')], stdout=subprocess.PIPE, text=True)
        try:
            self.assertEqual(holder.stdout.readline().strip(), 'held')
            probe = subprocess.run([sys.executable, '-c', (
                'import fcntl, os, sys\n'
                f'fd = os.open({str(path)!r}, os.O_RDONLY)\n'
                'try:\n'
                '    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)\n'
                '    print("acquired")\n'
                'except OSError as error:\n'
                '    print("blocked", error.errno)\n')], capture_output=True, text=True, timeout=30)
            self.assertEqual(probe.stdout.strip(), 'blocked 11', 'a read-only lock did not exclude')
        finally:
            holder.kill()
            holder.wait(timeout=10)
            holder.stdout.close()
            path.chmod(0o600)

    def test_a_read_only_holder_is_reported_as_the_last_record(self):
        """A waiter must not present a stale name as the current owner."""
        path = Path(self.directory.name) / editor_temp.LOCK_NAME
        record = '{"pid": 1, "command": "an export that already finished"}'
        path.write_text(record + '\n')
        path.chmod(0o400)
        real_open = os.open

        def read_only(target, flags, *arguments, **keywords):
            if os.fspath(target) == os.fspath(path) and flags & os.O_RDWR == os.O_RDWR:
                raise PermissionError(13, 'Permission denied', os.fspath(path))
            return real_open(target, flags, *arguments, **keywords)

        # The holder is a separate process that opens the file read-only, so it
        # cannot rewrite the record whatever the test runs as.
        holder = subprocess.Popen([sys.executable, '-c', (
            'import fcntl, os, sys, time\n'
            f'fd = os.open({str(path)!r}, os.O_RDONLY)\n'
            'fcntl.flock(fd, fcntl.LOCK_EX)\n'
            'print("held", flush=True)\n'
            'time.sleep(20)\n')], stdout=subprocess.PIPE, text=True)
        try:
            self.assertEqual(holder.stdout.readline().strip(), 'held')
            with mock.patch.object(editor_temp.os, 'open', side_effect=read_only):
                with self.assertRaises(editor_temp.ExportLockTimeout) as raised:
                    with editor_temp.exclusive(timeout=0.3):
                        pass
            message = str(raised.exception)
            # The name is labelled as a record, never as the current owner, and
            # the read-only holder left the fixture bytes untouched.
            self.assertIn('Last recorded holder: process 1 running "an export that already finished"', message)
            self.assertIn('stayed held', message)
            self.assertEqual(path.read_text(), record + '\n')
        finally:
            holder.kill()
            holder.wait(timeout=10)
            holder.stdout.close()
            path.chmod(0o600)

    def test_a_planted_symlink_is_refused(self):
        """A predictable name in a shared directory must not follow a link."""
        target = Path(self.directory.name) / 'victim.txt'
        target.write_text('do not touch\n')
        link = Path(self.directory.name) / editor_temp.LOCK_NAME
        link.symlink_to(target)
        with self.assertRaises(OSError):
            with editor_temp.exclusive():
                pass
        self.assertEqual(target.read_text(), 'do not touch\n')

    def test_a_creator_that_dies_leaves_no_partial_lock(self):
        """Kill a creator at the publish boundary; the lock stays usable."""
        path = Path(self.directory.name) / editor_temp.LOCK_NAME
        # The creator pauses after making its scratch file writable and before
        # linking it into place, so the kill lands inside the real publish.
        script = (
            'import os, sys, time\n'
            f'sys.path.insert(0, {str(Path(__file__).resolve().parent)!r})\n'
            'import editor_temp\n'
            'real_link = os.link\n'
            'def paused_link(source, target, *arguments, **keywords):\n'
            '    print("ready", flush=True)\n'
            '    time.sleep(30)\n'
            'os.link = paused_link\n'
            f'os.environ["FORTRESS_EDITOR_TEMP_DIR"] = {self.directory.name!r}\n'
            'with editor_temp.exclusive():\n'
            '    pass\n'
        )
        creator = subprocess.Popen([sys.executable, '-c', script], stdout=subprocess.PIPE, text=True)
        try:
            self.assertEqual(creator.stdout.readline().strip(), 'ready')
            creator.kill()
            creator.wait(timeout=10)
            # The published name never appeared, so no account inherits a
            # half-made lock; the next export creates a complete one.
            self.assertFalse(path.exists(), 'a killed creator published a partial lock')
            with editor_temp.exclusive():
                self.assertEqual(path.stat().st_mode & 0o777, 0o666)
        finally:
            creator.stdout.close()
            if creator.poll() is None:
                creator.kill()
                creator.wait(timeout=10)
            for scratch in Path(self.directory.name).glob(editor_temp.LOCK_NAME + '.*'):
                scratch.unlink()

    def test_two_processes_never_hold_the_lock_at_once(self):
        """A real cross-process conflict, from an empty directory."""
        trace = Path(self.directory.name) / 'trace.log'
        script = (
            'import os, sys, time, pathlib\n'
            f'sys.path.insert(0, {str(Path(__file__).resolve().parent)!r})\n'
            'import editor_temp\n'
            f'os.environ["FORTRESS_EDITOR_TEMP_DIR"] = {self.directory.name!r}\n'
            'label = sys.argv[1]\n'
            'with editor_temp.exclusive(command=["--export-release", label]):\n'
            f'    path = pathlib.Path({str(trace)!r})\n'
            '    with path.open("a") as stream:\n'
            '        stream.write(f"enter {label} {time.monotonic()}\\n")\n'
            '    time.sleep(0.4)\n'
            '    with path.open("a") as stream:\n'
            '        stream.write(f"exit {label} {time.monotonic()}\\n")\n'
        )
        workers = [subprocess.Popen([sys.executable, '-c', script, f'w{index}']) for index in range(3)]
        for worker in workers:
            self.assertEqual(worker.wait(timeout=30), 0)
        events = [line.split() for line in trace.read_text().splitlines()]
        path = Path(self.directory.name) / editor_temp.LOCK_NAME
        self.assertTrue(path.exists())
        self.assertEqual([kind for kind, _, _ in events].count('enter'), 3)
        active = 0
        for kind, _, _ in events:
            if kind == 'enter':
                active += 1
                self.assertEqual(active, 1, f'two exports overlapped: {events}')
            else:
                active -= 1
                self.assertEqual(active, 0, f'an exit did not follow its enter: {events}')

    def test_the_lock_ends_with_its_owner(self):
        owner = self.hold_in_subprocess()
        owner.terminate()
        owner.wait(timeout=10)
        started = time.time()
        with editor_temp.exclusive(timeout=5.0):
            pass
        self.assertLess(time.time() - started, 5, 'a dead export still held the lock')

    def test_a_cancelled_export_does_not_start(self):
        class Cancelled:
            def refuse_cancelled(self):
                raise ValueError('this handle already cancelled its run')

        with self.assertRaises(ValueError):
            with editor_temp.serialized(EXPORT, cancel=Cancelled()):
                pass

    def test_the_lock_outlives_a_harness_that_dies_with_its_children(self):
        """The editor child keeps the lock, not only the Python parent.

        A `flock` belongs to the open file description, so passing the
        descriptor keeps the lock held while the editor still writes. Without
        the pass-through, the harness dying would release the lock and let a
        second export overlap a running one.
        """
        script = (
            'import fcntl, os, subprocess, sys, time\n'
            f'sys.path.insert(0, {str(Path(__file__).resolve().parent)!r})\n'
            'import editor_temp\n'
            f'os.environ["FORTRESS_EDITOR_TEMP_DIR"] = {self.directory.name!r}\n'
            'with editor_temp.exclusive(command=["--export-release"]) as lock:\n'
            '    child = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(20)"],\n'
            '                             pass_fds=(lock,))\n'
            '    print(child.pid, flush=True)\n'
            '    time.sleep(20)\n'
        )
        parent = subprocess.Popen([sys.executable, '-c', script], stdout=subprocess.PIPE, text=True)
        child_pid = None
        try:
            child_pid = int(parent.stdout.readline().strip())
            parent.kill()
            parent.wait(timeout=10)
            # The surviving child still owns the lock's open file description.
            with self.assertRaises(editor_temp.ExportLockTimeout):
                with editor_temp.exclusive(timeout=0.5):
                    pass
        finally:
            parent.stdout.close()
            if parent.poll() is None:
                parent.kill()
                parent.wait(timeout=10)
            if child_pid is not None:
                subprocess.run(['kill', '-9', str(child_pid)], capture_output=True)
            deadline = time.time() + 10
            while time.time() < deadline:
                try:
                    with editor_temp.exclusive(timeout=0.2):
                        break
                except editor_temp.ExportLockTimeout:
                    time.sleep(0.1)

    def test_the_reference_runner_passes_the_lock_to_the_editor(self):
        """The lane's runner must hand the held lock to the command it starts."""
        seen = {}

        def capture(command, environment, log, timeout=180, *, cancel=None, pass_fds=()):
            seen['pass_fds'] = tuple(pass_fds)
            seen['timeout'] = timeout
            return 0, ''

        with mock.patch.object(godot_smoke, 'capture', side_effect=capture):
            godot_smoke.run(EXPORT, {}, Path(self.directory.name) / 'export.log')
        self.assertEqual(len(seen['pass_fds']), 1, 'the export lock was not passed to the editor')
        self.assertLessEqual(seen['timeout'], 180)
        self.assertGreater(seen['timeout'], 179)
        with mock.patch.object(godot_smoke, 'capture', side_effect=capture):
            godot_smoke.run(['/editor', '--version'], {}, Path(self.directory.name) / 'version.log')
        self.assertEqual(seen['pass_fds'], (), 'a non-export command received a lock descriptor')
        self.assertEqual(seen['timeout'], 180)

    def test_the_lock_wait_spends_the_command_timeout(self):
        """A queued export must not outlast the caller's deadline."""
        seen = []
        held = threading.Event()
        released = threading.Event()

        def holder():
            with editor_temp.exclusive(command=EXPORT):
                held.set()
                released.wait(timeout=15)

        def capture(command, environment, log, timeout=180, *, cancel=None, pass_fds=()):
            seen.append(timeout)
            return 0, ''

        worker = threading.Thread(target=holder)
        worker.start()
        try:
            self.assertTrue(held.wait(timeout=10))
            threading.Timer(0.6, released.set).start()
            with mock.patch.object(godot_smoke, 'capture', side_effect=capture):
                godot_smoke.run(EXPORT, {}, Path(self.directory.name) / 'export.log', timeout=4.0)
            self.assertEqual(len(seen), 1, 'the export never ran after the lock freed')
            self.assertLess(seen[0], 4.0, 'the lock wait was not charged to the command')
            self.assertGreater(seen[0], 2.0, 'the command lost more time than the lock wait took')
        finally:
            released.set()
            worker.join(timeout=15)

    def test_a_wait_past_the_whole_budget_fails_as_a_command_failure(self):
        held = threading.Event()
        released = threading.Event()

        def holder():
            with editor_temp.exclusive(command=EXPORT):
                held.set()
                released.wait(timeout=15)

        def capture(*_arguments, **_keywords):
            self.fail('the command ran after its budget was spent waiting')

        worker = threading.Thread(target=holder)
        worker.start()
        log = Path(self.directory.name) / 'export.log'
        try:
            self.assertTrue(held.wait(timeout=10))
            with mock.patch.object(godot_smoke, 'capture', side_effect=capture):
                with self.assertRaises(editor_temp.ExportLockTimeout):
                    godot_smoke.run(EXPORT, {}, log, timeout=0.4)
            # A lock-wait failure leaves evidence in the export log.
            self.assertIn('LOCK_TIMEOUT', log.read_text())
        finally:
            released.set()
            worker.join(timeout=15)

    def test_an_exhausted_budget_after_the_lock_is_refused(self):
        """A lock granted at the deadline must not launch the editor."""
        log = Path(self.directory.name) / 'export.log'

        def capture(*_arguments, **_keywords):
            self.fail('the editor launched with no budget left')

        real_serialized = editor_temp.serialized

        @contextlib.contextmanager
        def slow_lock(command, *, cancel=None, timeout=600.0):
            # Burn the whole budget, then grant the lock.
            time.sleep(0.3)
            with real_serialized(command, cancel=cancel, timeout=1.0) as lock:
                yield lock

        with mock.patch.object(godot_smoke, 'serialized', side_effect=slow_lock), \
                mock.patch.object(godot_smoke, 'capture', side_effect=capture):
            with self.assertRaises(RuntimeError) as raised:
                godot_smoke.run(EXPORT, {}, log, timeout=0.2)
        self.assertIn('spent waiting for the export lock', str(raised.exception))
        self.assertIn('LOCK_TIMEOUT', log.read_text())
        """The lane's one editor entry point holds the lock for an export."""
        started = threading.Event()
        finished = threading.Event()
        order = []

        def capture(command, environment, log, timeout=180, *, cancel=None, pass_fds=()):
            order.append(('enter', editor_temp.exporting(command), ' '.join(command)))
            if editor_temp.exporting(command):
                started.set()
                finished.wait(timeout=10)
            order.append(('exit', editor_temp.exporting(command), ' '.join(command)))
            return 0, ''

        def first_export():
            godot_smoke.run(EXPORT, {}, Path(self.directory.name) / 'first.log')

        worker = None
        with mock.patch.object(godot_smoke, 'capture', side_effect=capture):
            worker = threading.Thread(target=first_export)
            worker.start()
            try:
                self.assertTrue(started.wait(timeout=10))
                with self.assertRaises(editor_temp.ExportLockTimeout) as raised:
                    with editor_temp.exclusive(timeout=0.2):
                        pass
                # The refused waiter names the Godot export it waited on, not
                # the Python harness process.
                self.assertIn('--export-release', str(raised.exception))
                # A non-export command never waits for the export lock.
                godot_smoke.run(['/editor', '--version'], {}, Path(self.directory.name) / 'version.log')
            finally:
                finished.set()
                if worker is not None:
                    worker.join(timeout=10)
        self.assertEqual([(kind, wired) for kind, wired, _ in order],
                         [('enter', True), ('enter', False), ('exit', False), ('exit', True)])


if __name__ == '__main__':
    unittest.main()
