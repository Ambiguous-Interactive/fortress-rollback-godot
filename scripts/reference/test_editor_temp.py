"""Self-test: the pinned editors' one shared export temp file has one owner.

Godot 4.7.2 resolves the export configuration file from
`OS::get_temp_path()`, which is the literal `/tmp` on Unix, so every editor
export on one machine writes, reads and removes `/tmp/tmpproject.binary`
(`editor/export/editor_export_platform.cpp`, `editor/file_system/editor_paths.cpp`,
`drivers/unix/os_unix.cpp`). Two overlapping exports corrupt or fail each other
(#674). These tests pin the host-wide ownership that removes that window:

* an export command holds the export lock for its whole run;
* a second export waits instead of entering, and says who holds it;
* a non-export editor command is not serialized;
* the lock ends with its owner, so a crashed export never blocks the next one;
* a cancellation request stops a waiting export before it starts.
"""

import os
from pathlib import Path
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
        for flag in ('--export-release', '--export-debug', '--export-pack'):
            with self.subTest(flag=flag):
                self.assertTrue(editor_temp.exporting(['/editor', flag, 'Web', '/out']))

    def test_non_export_commands_are_not_serialized(self):
        for command in (['/editor', '--headless', '--path', '/project'],
                        ['/editor', '--editor', '--quit'],
                        ['/editor', '--version']):
            with self.subTest(command=command):
                self.assertFalse(editor_temp.exporting(command))

    def test_an_export_holds_the_lock_for_its_whole_run(self):
        seen = []
        with editor_temp.serialized(EXPORT):
            holder = Path(self.directory.name) / 'export.lock'
            self.assertTrue(holder.exists())
            # Another process cannot take the lock while this one holds it.
            with self.assertRaises(ValueError):
                with editor_temp.exclusive(timeout=0.0):
                    seen.append('entered')
        self.assertEqual(seen, [])

    def test_a_non_export_command_does_not_wait_for_an_export(self):
        started = time.time()
        with editor_temp.serialized(EXPORT):
            with editor_temp.serialized(['/editor', '--version']):
                pass
        self.assertLess(time.time() - started, 5)

    def test_a_second_export_waits_and_reports_the_holder(self):
        held = threading.Event()
        released = threading.Event()

        def first():
            with editor_temp.exclusive():
                held.set()
                released.wait(timeout=10)

        worker = threading.Thread(target=first)
        worker.start()
        try:
            self.assertTrue(held.wait(timeout=10))
            with self.assertRaises(ValueError) as raised:
                with editor_temp.exclusive(timeout=0.3):
                    pass
            self.assertIn('stayed held', str(raised.exception))
        finally:
            released.set()
            worker.join(timeout=10)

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

    def test_the_reference_runner_serializes_exports_and_not_other_runs(self):
        """The lane's one editor entry point holds the lock for an export."""
        started = threading.Event()
        finished = threading.Event()
        order = []

        def capture(command, environment, log, timeout=180, *, cancel=None):
            order.append(('enter', editor_temp.exporting(command)))
            if editor_temp.exporting(command):
                started.set()
                finished.wait(timeout=10)
            order.append(('exit', editor_temp.exporting(command)))
            return 0, ''

        def first_export():
            godot_smoke.run(EXPORT, {}, Path(self.directory.name) / 'first.log')

        worker = None
        with mock.patch.object(godot_smoke, 'capture', side_effect=capture):
            worker = threading.Thread(target=first_export)
            worker.start()
            try:
                self.assertTrue(started.wait(timeout=10))
                with self.assertRaises(ValueError):
                    with editor_temp.exclusive(timeout=0.2):
                        pass
                # A non-export command never waits for the export lock.
                godot_smoke.run(['/editor', '--version'], {}, Path(self.directory.name) / 'version.log')
            finally:
                finished.set()
                if worker is not None:
                    worker.join(timeout=10)
        self.assertEqual(order, [('enter', True), ('enter', False), ('exit', False), ('exit', True)])


if __name__ == '__main__':
    unittest.main()
