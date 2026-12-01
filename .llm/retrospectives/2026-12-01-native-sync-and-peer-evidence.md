# Retrospective for packaged sync tests and peer evidence

Main Gate 46729851095 and Devcontainer Verify 46729851100 passed at
`6f2035b6`. The open PR list was empty.

| Finding | Evidence | Action |
| --- | --- | --- |
| A native addon can implement a raw test session without exposing its results through the game driver. | Both pins reported `Native sync driver setup is unavailable` with the old package. The revised package reported the earliest saved frame with a mismatch for both omitted-state controls, and reported the exact LOAD frame and kind for callback failure. | Exercise the installed driver and its typed failures in the [package qualification](../../docs/native-backend-migration.md#session-boundary). |
| Equal canonical game state can conceal changed input. | Different 64-byte slot samples folded to 66224715 after the input ring wrapped. The old oracle still certified all 150 rows. The revised gate rejects that change on correction and on a later rewrite of the same confirmed frame. | Require exact original rows alongside canonical state in the [oracle validation guide](../skills/testing/references/oracle-validation.md). |
| A valid signed maximum and an empty fold require different checks. | The real continued match reported `-2147483648` after the last remote left. Two genuine negative estimates truncated to `-4` and `-7`. An alternative zero floor incorrectly reported zero. The pinned TimeSync TLA+ model floors negative fractions under its Euclidean division rule. | Document both boundary tests and the model difference in the [source inventory](../../docs/reference/INVENTORY.md). |
| Adding a reservation to an unbounded setter input can wrap before rejection. | The expert and driver returned `INPUT_FAILED` for the largest signed integer. The same accepted delay and next scheduled row survive when the setter compares against a bounded maximum. | Check derived limits before passing user-sized inputs into queue operations. [Rollback fundamentals](../skills/rollback-fundamentals/SKILL.md#raw-queue-and-session-boundaries) |
| A signal delivered to a worker can leave the main thread blocked in a join. | An unlimited join waited 3.519 seconds while both control children exited naturally. The bounded join delivered cancellation to both. The final browser run exited 143, closed six listening ports and left zero live children. | Cancel while two real browser cells are active. Register relay cleanup before waiting for readiness and hash the receipt under its output claim. [Testing infrastructure](../skills/testing/references/infrastructure.md) |
| Warm fixtures miss interruption during cold acquisition. | The old launcher outlasted the two-second control while its SDK response was withheld. With foreground download preparation, standalone and qualification each exited 143 before the server released the response. Both published a failed receipt and left no lease or partial download. | Verify inputs before worker startup and make worker acquisition offline. [Testing infrastructure](../skills/testing/references/infrastructure.md) |

The first peer-drop witness did not read pacing until after sixteen new
steps. The review control drove a real positive quality estimate and then
retired the peer in a poll. Both status gauges showed `500` until the fix.
They now report zero before the next gameplay frame.

The source audit replaced six pending family decisions. The complete audit and
release certification still require the remaining inventories. The installed
addon test supersedes relying on the low-level native sync benchmark for
driver acceptance. The older benchmark remains the reference for its own
timing and checksum-disabled workload.

Exported native sync tests are tracked by
[#627](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/627).
The runtime pacing projection is tracked by
[#628](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/628).
The [spectator timing receipts](../../docs/reference/jobs.md#serial-and-paired-spectator-cells)
showed a faster passing paired layout on both hosted editors after a
4.3 paired membership timeout on the first run. The default remains serial.
[#629](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/629)
owns the missing membership trace.

Outcome is `findings-acted`.
