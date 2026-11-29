"""Project differential game schedules onto smaller fixed rosters."""
from collections import defaultdict
from dataclasses import dataclass

from p2p_contract import slots_of
from p2p_shrink import failure_key, original_diagnostic_position, packet_origins


@dataclass(frozen=True)
class Projection:
    scenario: dict
    slots: dict
    endpoints: dict
    positions: tuple
    origins: dict

    def check(self, trace):
        observed = packet_origins(trace, self.positions)
        for index, operation in enumerate(self.scenario['operations']):
            if operation['kind'] == 'deliver' and observed[operation['packet']] != self.origins[operation['packet']]:
                raise ValueError(f'operation {index}: projected delivery packet origin changed')


def project(scenario, origins, removed):
    groups = slots_of(scenario)
    live = {endpoint: [slot for slot in slots if slot not in removed] for endpoint, slots in enumerate(groups)}
    live = {endpoint: slots for endpoint, slots in live.items() if slots}
    divergent = scenario.get('lifecycle', {}).get('divergent_peer', -1)
    if len(live) < 2 or (divergent >= 0 and divergent not in live):
        return None

    owners = {slot: endpoint for endpoint, slots in enumerate(groups) for slot in slots}
    retained_slots = [slot for group in live.values() for slot in group]
    slots = {slot: index for index, slot in enumerate(retained_slots)}
    endpoints = {endpoint: index for index, endpoint in enumerate(live)}
    emissions = defaultdict(list)
    for packet, (producer, _, sender, recipient, kind) in origins.items():
        if sender in endpoints and recipient in endpoints:
            emissions[producer].append((packet, endpoints[sender], endpoints[recipient], kind))

    projected = dict(scenario, players=len(slots), operations=[])
    if 'layout' in scenario:
        projected['layout'] = [len(slots) for slots in live.values()]
    if 'delays' in scenario:
        projected['delays'] = [scenario['delays'][endpoint] for endpoint in live]
    if divergent >= 0:
        projected['lifecycle'] = dict(scenario['lifecycle'], divergent_peer=endpoints[divergent])
    positions, projected_origins, packet_ids = [], {}, {}
    for index, operation in enumerate(scenario['operations']):
        if operation['kind'] == 'deliver':
            packet = operation['packet']
            if packet not in packet_ids:
                continue
            rewritten = dict(operation, packet=packet_ids[packet])
        else:
            slot = operation['peer']
            if slot not in slots:
                group = live.get(owners[slot])
                if operation['kind'] != 'poll' or not group:
                    continue
                slot = group[0]
            rewritten = dict(operation, peer=slots[slot])
        positions.append(index)
        projected['operations'].append(rewritten)
        for ordinal, (packet, sender, recipient, kind) in enumerate(emissions.get(index, ())):
            projected_id = len(packet_ids)
            packet_ids[packet] = projected_id
            projected_origins[projected_id] = (index, ordinal, sender, recipient, kind)
    return Projection(projected, slots, endpoints, tuple(positions), projected_origins)


def minimize_topology(scenario, trace, origins, failure, probe, budget):
    """Try dropping endpoints and individual local slots against one original reference."""
    groups = [frozenset(group) for group in slots_of(scenario)]
    removals = groups + [frozenset({slot}) for group in groups if len(group) > 1 for slot in sorted(group)]
    best = project(scenario, origins, set())
    message, probes = failure, 0
    diagnosis = failure_key(failure)
    failure_position = original_diagnostic_position(failure, trace, best.positions)
    tried = set()
    while probes < budget:
        dropped = set(range(scenario['players'])) - best.slots.keys()
        for removal in removals:
            trial = frozenset(dropped | removal)
            if trial == dropped or trial in tried:
                continue
            tried.add(trial)
            candidate = project(scenario, origins, trial)
            if candidate is None:
                continue
            probes += 1
            observed, observed_trace = probe(candidate)
            if (observed is not None and failure_key(observed) == diagnosis
                    and original_diagnostic_position(observed, observed_trace, candidate.positions) == failure_position):
                best, trace, message = candidate, observed_trace, observed
                break
            if probes == budget:
                break
        else:
            break
    return best, trace, message, probes
