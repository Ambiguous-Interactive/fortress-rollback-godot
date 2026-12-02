# Retrospective for relay match restart

Main started at `6b50607f` with no open PRs.
[Gate 46960842315](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46960842315)
and [Devcontainer Verify 46960842041](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46960842041)
had passed.

The [pinned browser launcher](../../docs/signalfish-relay.md#browser-reconnect-qualification)
with `--relay-reconnect --offline` returned
`{"passed": true, "engines": ["4.3", "4.7.2"], "runs": 2}`.
The source-bound receipt has SHA-256
`a3f363a0f3c80442e83e45e19b270c170ce9be20cc25110ed060b08d11d122d1`.

| Observation | Evidence and action |
| --- | --- |
| Later retries can repair the predicted frame before a test has proved which delivery caused it. | Keep later inputs held and observe a restore and its same-frame save before reopening delivery. Each pin records one restore per player while the gate is held. Record the sequence in [transport tooling](../knowledge/transport-tooling.md). |
| A reconnecting SDK and a fresh rollback match have separate lifetimes. | The same room and player return at server epoch 2 after sending at epoch 1. The old match stays at confirmed frame 34 on 4.3 and 50 on 4.7.2. The interrupt clears 16 and 31 retained sends, respectively. The fresh match rejects the captured delivery in one isolated SDK poll, then confirms original inputs. All five sockets close on each pin. |
| The launch can render successful games while its source record is invalid. | The first 4.3 browser flow passed, but its launcher rejected source changes during execution. Start the next qualification from a fixed source inventory and preserve the checks. |

The [plan](../../PLAN.md#open-work) now points to the wider relay restart
cases in #36. The physical-pressure guide links to the reconnect witness.
The broader route recovery and release gates remain in their owning issues.

Outcome is `findings-acted`.
