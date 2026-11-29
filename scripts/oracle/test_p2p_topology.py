"""Exercise roster reduction and delivery provenance over game schedules."""
import unittest
from unittest.mock import Mock

from p2p_contract import validate_scenario
from p2p_topology import minimize_topology, project


class TopologyProjectionTests(unittest.TestCase):
    # Value: protects slot-to-endpoint mapping and source emission provenance when renumbering a game roster.
    def test_preserves_owning_endpoint_and_reranks_only_retained_emissions(self):
        scenario = dict(format=1, players=4, layout=[1, 2, 1], input_delay=0, max_prediction=4, delays=[2, 0, 1], operations=[
            dict(kind='poll', peer=1, now_us=1),
            dict(kind='step', peer=0, now_us=2, bytes='11000000'),
            dict(kind='step', peer=2, now_us=3, bytes='22000000'),
            dict(kind='deliver', packet=3, now_us=4),
            dict(kind='deliver', packet=2, now_us=5),
        ])
        origins = {
            0: (1, 0, 0, 1, 'input'),
            1: (1, 1, 0, 2, 'input'),
            2: (2, 0, 1, 0, 'input'),
            3: (2, 1, 1, 2, 'input'),
        }
        projected = project(scenario, origins, {0, 1})
        self.assertEqual(projected.slots, {2: 0, 3: 1})
        self.assertEqual(projected.endpoints, {1: 0, 2: 1})
        self.assertEqual(projected.positions, (0, 2, 3))
        self.assertEqual(projected.origins, {0: (2, 0, 0, 1, 'input')})
        self.assertEqual(projected.scenario, dict(scenario, players=2, layout=[1, 1], delays=[0, 1], operations=[
            dict(kind='poll', peer=0, now_us=1),
            dict(kind='step', peer=0, now_us=3, bytes='22000000'),
            dict(kind='deliver', packet=0, now_us=4),
        ]))
        validate_scenario(projected.scenario)

    def test_removing_route_cascades_through_delivery_producers(self):
        operations = [dict(kind='step', peer=0, now_us=1, bytes='11000000')]
        operations.extend(dict(kind='deliver', packet=index, now_us=index + 2) for index in (0, 1, 2))
        scenario = dict(format=1, players=3, input_delay=0, max_prediction=4, operations=operations)
        origins = {0: (0, 0, 0, 2, 'input'), 1: (1, 0, 1, 0, 'input_ack'), 2: (2, 0, 0, 1, 'input')}
        projected = project(scenario, origins, {2})
        self.assertEqual(projected.positions, (0,))
        self.assertEqual(projected.origins, {})

    def test_topology_probes_stop_at_shared_budget(self):
        source = dict(format=1, players=4, input_delay=0, max_prediction=4, operations=[dict(kind='poll', peer=1, now_us=1)])
        rejection = Mock(return_value=(None, None))
        failure = 'operation 0: confirmed_frame mismatch'
        projected, trace, diagnostic, used = minimize_topology(source, {}, {}, failure, rejection, 2)
        self.assertEqual(projected.scenario, source)
        self.assertEqual((trace, diagnostic, used), ({}, failure, 2))
        self.assertEqual([list(call.args[0].endpoints) for call in rejection.call_args_list], [[1, 2, 3], [0, 2, 3]])


if __name__ == '__main__':
    unittest.main()
