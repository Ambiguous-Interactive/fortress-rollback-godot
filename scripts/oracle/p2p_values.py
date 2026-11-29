"""Reduce retained staged inputs without changing their source frame or slot."""
from collections import defaultdict

from p2p_contract import scenario_delays


def sample_positions(scenario, trace):
    """Group submissions by slot, observed simulation cursor and active delay."""
    groups = defaultdict(list)
    delays = scenario_delays(scenario)
    for index, (op, record) in enumerate(zip(scenario['operations'], trace['records'], strict=True)):
        if op['kind'] == 'step':
            slot = op['peer']
            groups[slot, record['frame_before'], delays[slot]].append(index)
        elif op['kind'] == 'delay' and record['error'] is None:
            delays[op['peer']] = op['delay']
    return dict(groups)


def minimize_values(scenario, groups, message, probe, budget):
    """Clear ranges of bits, dividing a rejected range until it reaches one bit."""
    operations = list(scenario['operations'])
    probes = changed = 0
    for positions in groups.values():
        value = int(operations[positions[0]]['bytes'], 16)
        original = value
        width = len(operations[positions[0]]['bytes'])
        ranges = [(0, value.bit_length())]
        attempted = set()
        while ranges:
            start, stop = ranges.pop()
            smaller = value & ~(((1 << (stop - start)) - 1) << start)
            if smaller == value:
                continue
            if smaller not in attempted:
                if probes == budget:
                    return dict(scenario, operations=operations), message, probes, changed + (value != original), True
                attempted.add(smaller)
                trial = operations.copy()
                for position in positions:
                    trial[position] = dict(trial[position], bytes=format(smaller, f'0{width}x'))
                probes += 1
                if (diagnostic := probe(dict(scenario, operations=trial))) is not None:
                    operations, value, message = trial, smaller, diagnostic
                    continue
            if stop - start > 1:
                split = (start + stop) // 2
                ranges.extend(((start, split), (split, stop)))
        changed += value != original
    return dict(scenario, operations=operations), message, probes, changed, False
