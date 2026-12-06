# Check the observed handshake mismatch in TLC

The [handshake launcher](../../docs/oracle-handshake.md#bounded-model-projection)
already observed a player-count mismatch in the reply differential. The
4.3 baseline completed all 26 cases, but the TLC log contained only
`PASS godot-observed-matching` and `PASS godot-observed-duplicate-decrement`.
Reusing the two-record mismatch prefix kept the differential case inventory
and the runtime fixture intact.

## Findings and actions

| Finding | Change | Evidence |
| --- | --- | --- |
| An incompatible handler still reports the internal `synchronizing` phase. | Use the sticky reason and the drained event to project `Failed`. Check early state against the schedule and retain raw echo identity. | The `reply_num_players` record reports two remaining rounds and one oriented `player_count` event with ours 2 and theirs 3. |
| An accepted/rejected summary leaves the rejection location implicit. | Check the consumed prefix in the pinned checker's TLC counterexample. | The zero-event control violates `EventuallyTraceConsumed` and stutters with `traceIndex = 3`, before the reply. |

The [harness note](../knowledge/harness-tooling.md) records the distinction
between an internal phase and a modeled terminal state. The
[projection contract](../../docs/oracle-handshake.md#bounded-model-projection)
now describes both observed paths and the modeled remote actions.

The remaining wide-room investigation is tracked in
[#685](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/685).
