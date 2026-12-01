"""Check nightly evidence after the workload runner loses its process."""
import hashlib
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import unittest

from nightly_p2p import ROOT


class NightlyEvidenceTests(unittest.TestCase):
    def test_sigkill_preserves_checkpoint_for_later_seal(self):
        # Value: protects=artifacts after the workload watchdog; fails_when=summary depends on finally or resealing hashes itself; why_new=normal exits run finally; seam=none
        child = """
import signal
import sys
import nightly_p2p as nightly

def suspend(_command, _environment, log, _timeout, **_options):
    log.write_text('partial seeded workload log')
    signal.pause()

nightly.git_identity = lambda: {'commit': 'a' * 40, 'working_tree_dirty': False}
nightly.prepare_editor = lambda *_: nightly.ROOT / 'fixture-editor'
nightly.capture = suspend
sys.argv = ['nightly_p2p.py', '--version', '4.3', '--players', '2', '--output', sys.argv[1], '--offline', '--defer-seal']
sys.exit(nightly.main())
"""
        scratch = ROOT / '.cache/scratch'
        scratch.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=scratch) as tmp:
            output = Path(tmp) / 'artifact'
            launch_log = output / 'players-2' / 'launch.log'
            env = dict(os.environ, PYTHONPATH=str(Path(__file__).parent))
            env.pop('GITHUB_STEP_SUMMARY', None)
            process = subprocess.Popen([sys.executable, '-c', child, str(output)], cwd=ROOT, env=env)
            try:
                deadline = time.monotonic() + 10
                while process.poll() is None and time.monotonic() < deadline:
                    if launch_log.is_file() and launch_log.stat().st_size:
                        break
                    time.sleep(0.02)
                self.assertEqual(launch_log.read_text(), 'partial seeded workload log')
            finally:
                process.kill()
                self.assertEqual(process.wait(timeout=5), -signal.SIGKILL)

            self.assertFalse((output / 'SHA256SUMS').exists())
            self.assertFalse((output / 'players-2' / 'receipt.json').exists())
            summary = (output / 'summary.md').read_text()
            self.assertIn('2 players, seed 3', summary)
            self.assertIn('--players 2', summary)
            regenerate = [line for line in summary.splitlines() if line.startswith('python3 scripts/oracle/nightly_p2p.py')]
            self.assertEqual(len(regenerate), 2)
            self.assertTrue(all('--offline' in line for line in regenerate), regenerate)
            self.assertIn('--scenario "$artifact/players-2/mesh_2_mixed_fault_wrap-scenario.json"', summary)
            self.assertIn('Workload started.', summary)
            self.assertNotIn('Passed on both fresh', summary)

            (output / '.oracle-output.lock').touch()
            job_summary = Path(tmp) / 'job-summary.md'
            seal = [sys.executable, 'scripts/oracle/nightly_p2p.py', '--seal-only', '--output', str(output)]
            publication = dict(env, GITHUB_STEP_SUMMARY=str(job_summary))
            subprocess.run(seal, cwd=ROOT, env=publication, check=True, timeout=10)
            sums = (output / 'SHA256SUMS').read_bytes()
            actual = {path: value for value, path in (line.split('  ', 1) for line in sums.decode().splitlines())}
            expected = {name: hashlib.sha256((output / name).read_bytes()).hexdigest()
                        for name in ('summary.md', 'players-2/launch.log')}
            self.assertEqual(actual, expected)
            summary_text = job_summary.read_text()
            self.assertEqual(summary_text.count('## Nightly rotating-loss P2P'), 1)
            self.assertIn(hashlib.sha256(sums).hexdigest(), summary_text)

            subprocess.run(seal, cwd=ROOT, env=env, check=True, timeout=10)
            self.assertEqual((output / 'SHA256SUMS').read_bytes(), sums)


if __name__ == '__main__':
    unittest.main()
