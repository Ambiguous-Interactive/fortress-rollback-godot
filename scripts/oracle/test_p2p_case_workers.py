"""Check case collection through actual spawned Python workers."""

from concurrent.futures import ThreadPoolExecutor
from multiprocessing import get_context
import os
import unittest

from p2p_launch import qualify_cases


def observe(case):
    name, outcome = case
    if outcome:
        raise ValueError(outcome)
    return name, os.getpid()


def observe_out_of_order(case):
    name, (release_first, third_started) = case
    if name == 'first' and not release_first.wait(30):
        raise RuntimeError('first case was never released')
    if name == 'third':
        third_started.set()
    return name, os.getpid()


class P2PCaseWorkerTests(unittest.TestCase):
    def test_workers_preserve_case_order_and_inventory(self):
        names = ('first', 'second', 'third')
        serial = list(qualify_cases(observe, dict.fromkeys(names), 1))
        self.assertEqual(serial, [(name, os.getpid()) for name in names])
        with get_context('spawn').Manager() as events, ThreadPoolExecutor(max_workers=1) as collector:
            release_first, third_started = events.Event(), events.Event()
            cases = dict.fromkeys(names, (release_first, third_started))
            results = collector.submit(list, qualify_cases(observe_out_of_order, cases, 2))
            try:
                self.assertTrue(third_started.wait(30), 'the second worker did not finish its first case')
                self.assertFalse(results.done())
            finally:
                release_first.set()
            parallel = results.result(timeout=30)
        self.assertEqual([name for name, _pid in parallel], list(cases))
        self.assertEqual(len({pid for _name, pid in parallel}), 2)
        self.assertTrue(all(pid != os.getpid() for _name, pid in parallel))

    def test_workers_propagate_first_failure_in_case_order(self):
        cases = {'valid': None, 'first': 'first disagreement', 'second': 'second disagreement'}
        for jobs in (1, 2):
            with self.subTest(jobs=jobs):
                results = qualify_cases(observe, cases, jobs)
                self.assertEqual(next(results)[0], 'valid')
                with self.assertRaisesRegex(ValueError, '^first disagreement$'):
                    next(results)
