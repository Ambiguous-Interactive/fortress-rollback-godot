"""Control the host's independent comparison with the native checksums."""

from copy import deepcopy
from pathlib import Path
import unittest

from session_benchmark import NATIVE, ROOT, ROWS, SAMPLES, native_checksums, validate_measurement


class SessionBenchmarkControls(unittest.TestCase):
    def setUp(self):
        self.checksums = native_checksums((ROOT / NATIVE).read_bytes())
        self.log = Path('benchmark.log')
        self.result = {
            'frames': 400, 'window': 8, 'state_bytes': 4096, 'samples': SAMPLES, 'warmups': 1,
            'initial_wasm_capacity_bytes': 32 * 65536,
            'wasm_capacity_control': [65536, 131072],
            'reports': [
                {
                    'players': players, 'workload': workload, 'checksum': self.checksums[players, workload],
                    'samples_us': [100] * SAMPLES, 'iterations': 400, 'p50_us': 100, 'p95_us': 100, 'p99_us': 100, 'min_us': 100, 'max_us': 100,
                    'wasm_capacity_bytes': [32 * 65536] * (SAMPLES + 1),
                }
                for players, workload in ROWS
            ],
        }

    # Value: protects=each Web repeat is compared with native checksums; fails_when=equal bogus repeats pass; why_new=Web controls fail inside the export; seam=none
    def test_each_repeated_measurement_must_match_the_native_baseline(self):
        validate_measurement(self.result, self.checksums, self.log)
        bogus = deepcopy(self.result)
        bogus['reports'][-1]['checksum'] = '123'
        for repeat in range(2):
            with self.subTest(repeat=repeat), self.assertRaisesRegex(ValueError, r"\(8, 'rollback'\) checksum differs from the native baseline"):
                validate_measurement(deepcopy(bogus), self.checksums, self.log)

    # Value: protects=each workload reports elapsed time; fails_when=zero samples pass with a correct checksum; why_new=export controls reject work before timing; seam=none
    def test_zero_duration_fails_with_the_correct_checksum(self):
        row = self.result['reports'][0]
        row['samples_us'] = [0] * SAMPLES
        row.update(p50_us=0, p95_us=0, p99_us=0, min_us=0, max_us=0)
        with self.assertRaisesRegex(ValueError, 'missing or invalid time measurements'):
            validate_measurement(self.result, self.checksums, self.log)

    # Value: protects=capacity samples track completed runs; fails_when=malformed observations pass; why_new=timing controls do not exercise capacity; seam=none
    def test_capacity_must_be_observable_at_every_completed_run(self):
        for samples in ([], [1] * (SAMPLES + 1), [65536] * (SAMPLES + 1)):
            with self.subTest(samples=samples), self.assertRaisesRegex(ValueError, 'invalid WebAssembly capacity observations'):
                malformed = deepcopy(self.result)
                malformed['reports'][0]['wasm_capacity_bytes'] = samples
                validate_measurement(malformed, self.checksums, self.log)

    # Value: protects=known browser memory growth is detected; fails_when=observer accepts unchanged capacity; why_new=flat capacity is valid for a workload; seam=none
    def test_control_must_observe_exact_page_growth(self):
        self.result['wasm_capacity_control'] = [65536, 65536]
        with self.assertRaisesRegex(ValueError, 'WebAssembly capacity control did not observe one page of growth'):
            validate_measurement(self.result, self.checksums, self.log)
