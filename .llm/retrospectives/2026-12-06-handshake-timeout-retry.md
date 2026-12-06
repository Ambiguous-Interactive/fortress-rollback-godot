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
| The model has no clock, so `TickTimeout` must stand for the deadline crossing. | Derive the whole transition schedule from the submitted poll times and the harness's pinned retry interval and timeout, and require every record to match before projecting the tick. | The projection rejects an early report, a report at the deadline, a missing retry, an extra send, and an elapsed value that disagrees with the begin-to-poll time. |
| A time-only check does not prove the reported elapsed value came from the observed poll. | Require `elapsed_ms == (final_poll_us - begin_us) // 1000`. | A report and event that both claim 0ms while the poll is at 1.2s is rejected. |
| A projection that ignores unmodeled fields accepts wrong observations as pinned ones. | Check every request's config against the first send, require each record's packet count to equal its send count, and refuse to project when the harness clock drifts. | Each guard has a named failing case, and deleting the guard makes that case pass, so the tests are load-bearing. |
| The event count is the boundary a control should break. | Zero only p1's `timeoutEventCount` at the report row and require `EventuallyTraceConsumed` to fail there. | The counterexample consumed `traceIndex = 1..4` and stopped at the report. |

The [harness note](../knowledge/harness-tooling.md) records the projection
contract. The [projection section](../../docs/oracle-handshake.md#bounded-model-projection)
now describes the timeout case alongside matching and mismatch.

## Review lessons

- **A "check" that only cross-checks two observation fields is not a check.**
  The first projection verified that the report and the event agreed with each
  other, so a mutually consistent pair of wrong values passed. Bind every
  derived value to an independent input.
- **Ask what a permissive branch admits.** Allowing an empty interior record
  made a missing retry indistinguishable from a quiet poll. Deriving the whole
  schedule from inputs is simpler than enumerating the shapes to reject.
- **A failing test is not evidence it pins the named rule.** The reuse case
  failed on a packet-identity lookup, not on the freshness guard. Re-run each
  case with its guard deleted; if it still fails, the test does not cover it.
- **Check log-slicing assumptions against real output.** Two rounds of confusing
  the checker's `PASS` line with its counterexample block came from not reading
  three adjacent lines of the log. The measured prefix lengths settled it.
- **Watch for the follow-up PR race.** The merge queue landed the PR while a
  follow-up commit was being pushed. The follow-up improvements to the same code
  became [#706](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/706)
  instead of growing this session.

The remaining wide-room investigation is tracked in
[#685](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/685).
