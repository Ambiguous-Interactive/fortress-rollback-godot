import unittest

from browser.phase_timings import browser_walls, summarize


class BrowserPhaseTimingsTest(unittest.TestCase):
    # Value: protects=qualification cost keeps concurrent labels separate from room elapsed time; fails_when=room phases are missing or double-counted;
    # why_new=existing receipts only time the whole label; seam=none
    def test_rooms_are_counted_once_and_parallel_labels_can_overlap(self):
        first = {'page_startup_us': 5, 'session_setup_us': 1, 'gameplay_us': 11, 'teardown_us': 2}
        second = {**first, 'gameplay_us': 4}
        timings = {'browser_launch_us': 3, 'browser_close_us': 1, 'rooms': [first, second]}
        self.assertEqual(browser_walls(timings, 2), (35, 31))
        self.assertEqual(summarize(50, [(37, 31), (33, 24)]),
                         {'wall_us': 50, 'summed_label_us': 70, 'summed_room_us': 55})
        self.assertEqual(summarize(50, [(37, 31), (33, None)]),
                         {'wall_us': 50, 'summed_label_us': 70, 'summed_room_us': 31})
        self.assertEqual(summarize(50, [(33, None)]),
                         {'wall_us': 50, 'summed_label_us': 33, 'summed_room_us': None})
        with self.assertRaisesRegex(ValueError, 'phase room count differs'):
            browser_walls(timings, 3)
        for invalid in ({}, {**first, 'export_us': 29}, {**first, 'teardown_us': -1}, {**first, 'teardown_us': True}):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                browser_walls({**timings, 'rooms': [invalid, second]}, 2)
        for labels in [[(10, 11)], [(55, 25)]]:
            with self.subTest(labels=labels), self.assertRaisesRegex(ValueError, 'walls are inconsistent'):
                summarize(50, labels)


if __name__ == '__main__':
    unittest.main()
