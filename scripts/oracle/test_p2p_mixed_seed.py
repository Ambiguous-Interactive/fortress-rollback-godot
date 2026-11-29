"""A seed selects both input bytes and a full, reproducible directed fault rotation."""

import unittest

from p2p_contract import slots_of
from p2p_mixed import PROGRESS_BOUND, RELEASE, ROUNDS, fault_plan, profile, row


class SeededMixedFaultTests(unittest.TestCase):
    # Value: protects=changing the seed changes sampled content but every route still heals before the tail;
    # fails_when=seed entropy is ignored or a route drops out; why_new=fixed profile tests only use the unseeded order; seam=none
    def test_seeds_change_rows_and_order_without_dropping_routes(self):
        seeds = (7, 40)
        for players in range(2, 9):
            with self.subTest(players=players):
                scenario = profile(f'mesh_{players}_mixed_fault_wrap')
                machines = len(slots_of(scenario))
                routes = {(sender, recipient) for sender in range(machines) for recipient in range(machines) if sender != recipient}
                first, second = (fault_plan(machines, seed) for seed in seeds)
                self.assertNotEqual(first, second)
                for seed, plan in zip(seeds, (first, second), strict=True):
                    self.assertEqual(plan, fault_plan(machines, seed))
                    self.assertEqual(set(plan.values()), routes)
                    self.assertLess(max(plan) + RELEASE + PROGRESS_BOUND, ROUNDS)
                width = scenario['input_width']
                first_row, second_row = (row(0, 0, width, seed) for seed in seeds)
                self.assertNotEqual(first_row, second_row)
                self.assertEqual(len(bytes.fromhex(first_row)), width)
                self.assertEqual(first_row, row(0, 0, width, seeds[0]))
