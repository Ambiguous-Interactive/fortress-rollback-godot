# Check the observed timeout and retry in TLC

The [timeout launcher case](../../docs/oracle-handshake.md#executed-cases-and-evidence)
already compared the timeout notification with pinned upstream, but the bounded
model covered only matching and mismatching peers. The case needed its own
observed sequence because Godot reports the timeout and sends the retry inside
one ordinary poll.

## Findings and actions

| Finding | Change | Evidence |
| --- | --- | --- |
| The state-machine refinement was untested for the timeout path even though the runtime differential existed. | Add `timeout_report_retry` and project its six rows to TLC. | The receipt's `formal.timeout` block records both trace digests, the pinned scheduler digest and the reported 1200ms. |
| The pinned timeout trace omits the sends Godot performs in `begin` and in the retrying poll. | Add `SendSyncRequest` rows for each observed request identity and reuse only the pinned `TickTimeout`/`ReportSyncTimeout` rows. | The trace binds three raw tokens to bounded identities 1..3 and TLC consumes all six rows. |
| The model has no clock, so `TickTimeout` must stand for the deadline crossing. | Place the report row after every pre-deadline send and before the reporting poll's retry. | A trace with a send between the tick and the report is rejected; the accepted trace has `timeout_sent` false for pre-deadline sends and true for the retry. |
| The event count is the boundary a control should break. | Zero only p1's `timeoutEventCount` at the report row and require `EventuallyTraceConsumed` to fail there. | The counterexample consumed `traceIndex = 1..4` and stopped at the report. |

The [harness note](../knowledge/harness-tooling.md) records the projection
contract. The [projection section](../../docs/oracle-handshake.md#bounded-model-projection)
now describes the timeout case alongside matching and mismatch.

The remaining wide-room investigation is tracked in
[#685](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/685).
