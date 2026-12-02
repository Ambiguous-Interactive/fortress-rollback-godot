# Retrospective for join, routing and process cleanup

The session used exported Chromium rooms, deterministic unit controls and a
fixed-CPU measurement to verify production admission and routing changes. It
also addressed a missing diagnosis from a previous merge-group cleanup failure.

| Finding | Evidence | Action |
| --- | --- | --- |
| An SDK poll can accept a room after its deadline. | In Chromium 156.0.8078.4, both baseline editors accepted a real buffered `RoomJoined` at deadline equality and one microsecond late. Both repaired exports reported failure on those turns and closed signaling afterward. Both still joined one microsecond early. | Move connection and join expiry before the SDK and mesh polls. Record the live boundary method in [transport development facts](../knowledge/transport-tooling.md). |
| Queue ordering repeated identity scans in three transports. | The full eight-player queue took 500,556 to 66,468 µs on Godot 4.3 and 433,426 to 60,614 µs on Godot 4.7.2 over 256 turns. Four paired comparisons alternated execution order. Each sample matched the original packet-order digest. [Method and results](../../docs/experiments/session-hot-path-performance.md#frozen-destination-lookup-under-pressure) | Keep the collision-checked membership index and share it across the outgoing routes. Retain raw timings in execution order. |
| The stock WebSocket has a stricter send limit than SignalFish. | The original 4.3 Chromium sender stalled while draining a real socket and the SDK rejected the send as out of memory. Both repaired exports retained the original head, sent it after release, and confirmed the expected play history. [Browser qualification](../../docs/oracle-replay.md#physical-relay-socket-pressure) | Admit relay and spectator packets below all applicable limits. Track the SDK peer-level repair in [SignalFish #595](https://github.com/Ambiguous-Interactive/signal-fish-client-godot/issues/595). |
| A failure in either browser or Godot can trigger teardown before the other layer publishes its evidence. | The browser-first deadline after socket refusal originally lost the proxy samples and relay FIFO. The Godot-first sender timeout also lost its phase and terminal cause. Focused exported controls observed both failure orders. | Capture proxy state in the browser failure handler and freeze the Godot queue and terminal phase before detaching. Keep the failed verdict. [Browser qualification](../../docs/oracle-replay.md#physical-relay-socket-pressure) |
| A failed cleanup signal could be reported as termination. | Both mocked `EPERM` cases originally reached the escaped-child verdict with false termination evidence. An accepted signal that leaves a child running also needs a separate outcome. [Fixture](../../scripts/reference/test_ownership_rejection_diagnosis.py) | Replace generic send wording in [infrastructure evidence](../skills/testing/references/infrastructure.md) with separate signal and retirement observations. Preserve process identity, ownership guards and deadlines. |
| A late cancellation could omit a child from the process summary. | The full reference run recorded a runnable PID in the detailed log. The cancellation control detected its absence from the summary and passed five consecutive runs after correction. A separate pinless control reproduced a signal error suppressing the successfully stopped sibling. | Keep accepted but unconfirmed PIDs in the once-only summary with their own status. Publish successful partial results even when another signal fails. [Summary controls](../../scripts/reference/test_owned_process.py) |
| Full witnesses bind the test source from start to finish. | An early concurrent reference run rejected edited input as `source_changed`. Its focused controls are useful for diagnosis. Clean-head receipts supply delivery evidence. | Keep the existing immutable-checkout rule and run implementation branches in separate worktrees. |
| A focused test can pass before its case is registered in the exported ownership suite. | The first combined reference run named `web_socket_budget` as missing from both selected suite inventories. | Register each case with the existing [ownership inventory](../../scripts/reference/ownership_probes.py). Follow the existing [case registration guidance](../skills/testing/references/infrastructure.md). |
| The new fixture assumed an exported path and host shape. | The Web exports passed. The native Gate first could not find the sibling preload and then could not read the observer from a native capture host. Both pinned editors passed the capture suite after the sibling preload and observer ownership were corrected. | Resolve the sibling relative to the fixture. Keep the observer with the workload that uses it. [Infrastructure evidence](../skills/testing/references/infrastructure.md) |

The [Linux process-state manual](https://man7.org/linux/man-pages/man5/proc_pid_stat.5.html)
defines `t` as a live tracing stop and `x` as a historical dead state. The cleanup
controls cover both. The [pidfd manual](https://man7.org/linux/man-pages/man2/pidfd_send_signal.2.html)
documents syscall results and a separate missing target error. The tests
preserve the difference between a missing process before the send and a signal
that observes its target has gone.

The new cleanup guidance replaces the earlier generic description of a
successful send. The plan records the remaining relay-only and lifecycle
qualification after the mixed-room pressure witness.

Outcome is `findings-acted`.
