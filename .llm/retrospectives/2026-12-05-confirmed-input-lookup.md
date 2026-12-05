# Verify confirmed input lookup

The launch queue's mixed-browser investigation awaited a scheduled run.
The source audit had a ready slice after the installed native driver review.
The GDScript peer already enforced its finalized input contract, so the
change adds verification and an inventory decision.

The case observes an actual confirmed frontier while the game still needs
repair. Removing the production repair guard made the focused Godot 4.3
run exit 1 with `confirmed input row stays private during pending repair`.
Waiting until both peers report confirmed state after recovery would miss
this interval.

## Prune ledger

The [coverage recipe](../../docs/reference/README.md#coverage-certification)
now includes the complete peer suite. The old selection would omit the
new case. Record that dependency in
[harness tooling](../knowledge/harness-tooling.md). The existing ownership
case registration now lists all three added peer cases in one place.
Keep the broad source audit in the plan until its other gates have evidence.
