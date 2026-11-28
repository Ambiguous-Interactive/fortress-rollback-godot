"""Value: protects current TLC failure evidence; lost logs hide the failing transition; seam=tool process."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from queue_formal import run_tlc


class QueueFormalToolTests(unittest.TestCase):
    def test_tool_failures_preserve_current_log(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            log = directory / 'tlc.log'
            cases = (
                ('timeout', [sys.executable, '-c', 'import time; print("started", flush=True); time.sleep(30)'],
                 subprocess.TimeoutExpired, b'started\n', b'TIMEOUT:'),
                ('spawn', [str(directory / 'missing-tool')], FileNotFoundError, b'COMMAND_STARTED:', b'TOOL_FAILURE:'),
                ('decode', [sys.executable, '-c', 'import os; os.write(1, bytes([255]))'],
                 ValueError, b'\xff', b'TOOL_FAILURE: invalid UTF-8'),
            )
            for label, command, error, partial, diagnostic in cases:
                with self.subTest(label=label):
                    log.write_bytes(b'Previous successful run')
                    with self.assertRaises(error):
                        run_tlc(command, directory, log, timeout=1)
                    actual = log.read_bytes()
                    self.assertTrue(actual.startswith(b'COMMAND_STARTED:'))
                    self.assertIn(partial, actual)
                    self.assertIn(diagnostic, actual)
                    self.assertNotIn(b'Previous successful run', actual)


if __name__ == '__main__':
    unittest.main()
