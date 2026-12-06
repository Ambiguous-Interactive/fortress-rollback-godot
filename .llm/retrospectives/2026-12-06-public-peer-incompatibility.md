# Verify the public peer incompatibility event

The [fixed-roster case](../../docs/reference/INVENTORY.md#raw-peer-incompatibility)
now checks the first public mismatch, including the remote identity and
both negotiated values. A combined FPS and capacity difference makes the
first-field assertion sensitive to comparison order.

Fresh review found that replaying the incompatible request left a fresh
compatible request untested. It also found that rejecting a nested
`reason` key could allow the values under separate keys. The revised case
delivers a fresh compatible request from the remote peer's outbox and
compares the complete sanitized diagnostic. Re-review found both gaps
closed.

The focused `request_mismatch` case at seed 1701 completed with 99 passing
assertions in each repeat on Godot 4.3 and 4.7.2. Removing the public
remote ID or reason separately produced exit 1 and the corresponding
public assertion on both pins. Adding the two negotiation values as
top-level diagnostic fields also exited 1 with
`retained mismatch contains only sanitized diagnostics`.

The [harness note](../knowledge/harness-tooling.md) replaces the generic
public-payload reminder with separate checks for the payload and the
sanitized report. [PIT's empty-return mutation](https://pitest.org/quickstart/mutators/#empty-returns-mutator-empty_returns)
informed the controls that remove one value at a time.
