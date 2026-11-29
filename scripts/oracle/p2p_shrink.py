"""Bounded first-divergence shrinking for a failing P2P differential comparison.

When the P2P differential disagrees, this module reduces the submitted schedule
to a minimal failing scenario: it truncates at the operation the comparison
names, then greedily removes remaining operations while the differential keeps
reproducing the original diagnostic. Deliveries stay anchored to the operation that produced their
packet, so removing a producer also removes the deliveries that reference it,
and every surviving reference is re-ranked against the shortened schedule. All
candidates are built from the original operations and the original packet
counts — one entry per operation, taken from a validated run — so a probe
failure always means the candidate itself was wrong, never that earlier
bookkeeping drifted. The core never runs engines: a probe callable decides
whether a candidate still reproduces the disagreement, which keeps the loop
testable without Rust or Godot processes.
"""
import re

DEFAULT_BUDGET = 200
_OPERATION = re.compile(r'operation (\d+):')
_PACKET = re.compile(r'packet (\d+):')
_POSITION = re.compile(r'^(operation|packet) (\d+):')
_STATE_DETAIL = re.compile(r'^(operation: (?:canonical callback state|lifecycle pre state|canonical post-operation state)) \[detail: .*\]$')


def failure_key(message):
    """Ignore renumbering and attached state bytes that can change during valid replay reduction."""
    return _STATE_DETAIL.sub(r'\1', _POSITION.sub(r'\1:', message))


def producer_op(packet_id, counts):
    """Operation index that produced the packet with this id, from per-operation outgoing counts."""
    produced = 0
    for index, count in enumerate(counts):
        if packet_id < produced + count:
            return index
        produced += count
    return None


def divergence_op(message, counts):
    """Operation index a comparison failure names; packet failures resolve through their producer."""
    match = _OPERATION.search(message)
    if match:
        return int(match.group(1))
    match = _PACKET.search(message)
    if match:
        return producer_op(int(match.group(1)), counts)
    return None


def original_diagnostic_position(message, trace, positions):
    match = _POSITION.match(message) if message is not None else None
    if match is None:
        return None
    position = int(match[2])
    if match[1] == 'packet':
        position = producer_op(position, (len(record['outgoing']) for record in trace['records']))
    if position is None or position >= len(positions):
        raise ValueError('diagnostic outside the submitted source trace')
    return positions[position]


def with_cascades(operations, counts, removed):
    """Expand a removal set with deliveries anchored on removed producers, transitively.

    `counts` must have one entry per operation, taken from the outgoing packet
    counts of a validated run, so every delivery id resolves to a producer.
    A delivery whose id resolves to no producer is left in place; `rewrite`
    then refuses the candidate before any probe runs.
    """
    removed = set(removed)
    changed = True
    while changed:
        changed = False
        for index, op in enumerate(operations):
            if index in removed or op['kind'] != 'deliver':
                continue
            producer = producer_op(op['packet'], counts)
            if producer is not None and producer in removed:
                removed.add(index)
                changed = True
    return removed


def rewrite(operations, counts, removed):
    """Schedule without the removed operations, with surviving delivery ids re-ranked.

    Returns None when a delivery would still reference a packet whose producer
    was removed or resolves to no producer at all; callers cascade first, so
    this only fires on malformed input.
    """
    dropped_before = {}
    dropped_packets = 0
    for index in range(len(operations)):
        dropped_before[index] = dropped_packets
        if index in removed:
            dropped_packets += counts[index]
    schedule = []
    for index, op in enumerate(operations):
        if index in removed:
            continue
        if op['kind'] == 'deliver':
            producer = producer_op(op['packet'], counts)
            if producer is None or producer in removed:
                return None
            op = dict(op, packet=op['packet'] - dropped_before[producer])
        schedule.append(op)
    return schedule


def candidate(scenario, counts, removed):
    """Candidate scenario with the named operations removed, or None when malformed.

    `counts` must have one entry per operation, taken from the outgoing packet
    counts of a validated run of the original scenario.
    """
    schedule = rewrite(scenario['operations'], counts, with_cascades(scenario['operations'], counts, removed))
    if schedule is None:
        return None
    return dict(scenario, operations=schedule)


def schedule_signature(operations):
    """Injective identity of a candidate schedule, so distinct scenarios never share a memo slot."""
    return tuple(tuple(sorted(op.items())) for op in operations)


def packet_origins(trace, positions):
    """Index validated packet IDs by original producer, send ordinal, route and kind."""
    packets = trace['packets']
    return {
        packet_id: (original, ordinal, packets[packet_id]['from'], packets[packet_id]['to'], packets[packet_id]['semantic']['kind'])
        for original, record in zip(positions, trace['records'], strict=True)
        for ordinal, packet_id in enumerate(record['outgoing'])
    }


def require_delivery_origins(original, operations, kept, expected, trace):
    """Reject a valid numeric delivery ID when it now leads to a different packet."""
    observed = packet_origins(trace, kept)
    for index, (operation, position) in enumerate(zip(operations, kept, strict=True)):
        if operation['kind'] == 'deliver' and observed[operation['packet']] != expected[original[position]['packet']]:
            raise ValueError(f'operation {index}: reduced delivery packet origin changed')


def minimize(scenario, counts, failure, probe, budget=DEFAULT_BUDGET):
    """Reduce a failing scenario while a probe keeps reporting a disagreement.

    `probe(candidate, kept)` returns the fresh failure message when the differential
    still disagrees, or None when the candidate passes or cannot execute.
    `kept` maps each candidate operation to its position in the original schedule.
    A different diagnostic does not reproduce the original disagreement.
    `counts` must have one entry per operation, taken from the outgoing packet
    counts of a validated run of the original scenario. Rejected candidates are
    remembered by schedule and retained lineage so repeated passes never re-run
    the same probe, and no probe runs beyond the budget. Returns the best scenario, its
    original positions, failure message and shrink statistics.
    """
    operations = scenario['operations']
    removed = set()
    best, message = scenario, failure
    original = failure_key(failure)
    stats = {'probes': 0, 'removed': 0, 'original_operations': len(operations), 'budget_exhausted': False}
    rejected = set()
    index = divergence_op(failure, counts)
    if index is not None and 0 <= index < len(operations) - 1:
        trial_removed = with_cascades(operations, counts, set(range(index + 1, len(operations))))
        trial = candidate(scenario, counts, trial_removed)
        kept = kept_positions(operations, trial_removed)
        if trial is not None:
            if stats['probes'] >= budget:
                stats['budget_exhausted'] = True
            else:
                stats['probes'] += 1
                observed = probe(trial, kept)
                if observed is None or failure_key(observed) != original:
                    rejected.add((schedule_signature(trial['operations']), kept))
                else:
                    removed = trial_removed
                    best, message = trial, observed
    while True:
        progressed = False
        for position in range(len(operations)):
            if position in removed:
                continue
            if stats['probes'] >= budget:
                stats['budget_exhausted'] = True
                break
            trial_removed = with_cascades(operations, counts, removed | {position})
            trial = candidate(scenario, counts, trial_removed)
            if trial is None:
                continue
            kept = kept_positions(operations, trial_removed)
            mark = (schedule_signature(trial['operations']), kept)
            if mark in rejected:
                continue
            stats['probes'] += 1
            observed = probe(trial, kept)
            if observed is None or failure_key(observed) != original:
                rejected.add(mark)
                continue
            removed = trial_removed
            best, message = trial, observed
            progressed = True
        if not progressed or stats['budget_exhausted']:
            break
    stats['removed'] = len(removed)
    stats['final_operations'] = len(best['operations'])
    return best, kept_positions(operations, removed), message, stats


def kept_positions(operations, removed):
    return tuple(index for index in range(len(operations)) if index not in removed)
