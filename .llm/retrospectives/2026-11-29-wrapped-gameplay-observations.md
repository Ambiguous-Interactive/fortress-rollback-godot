# Retrospective for wrapped gameplay observations

The session started at `e7cab716`. The exact main Gate and Devcontainer
Verify completed successfully. No PR was open.

| Finding | Evidence | Action |
| --- | --- | --- |
| A later delivery can hide the first observed gameplay failure. | Skipping the frame-128 restore in the full schedule produced `FORTRESS_P2P_ERROR unobserved packet`. The unchanged prefix through operation 775 captured the empty callback inventory and the game refusing a callback at the wrong frame. | Keep the full clean witness. Replay the unchanged prefix through each altered run's failing operation and verify the earlier records and packet origins. The [oracle guide](../skills/testing/references/oracle-validation.md) records the procedure. |
| A slot probe before a later prediction cut misses the refilled slot. | The initial wrapped exploration read frame zero and frame nine before the cut at eleven. Fresh review identified a late-arrival coverage gap. | Read the aliased frames five and fourteen after the delayed refill. Keep a control that replaces the evicted read with the newer byte. [Bounded exploration](../../docs/oracle.md#bounded-runtime-prediction-exploration) |
| A successful browser join and a missing trace record cannot prove where relay service stalled. | The focused receipt fixture previously labeled retained arrays complete even when records from the selected direction were evicted. It failed with `actual 'retained', expected 'partial'`. | Track the latest evicted timestamp by link and browser receive stage. Report partial coverage when the page trace no longer covers the needed interval. [Browser migration contract](../../docs/native-backend-migration.md) |
| npm reports a wrapper archive separately from its E404 code and masks its password. | A real npm 11.20.0 loopback registry with a credential-bearing archive returned one failed request on the prior installer. The updated installer took two requests and installed 2.4.3. A second control with an unterminated error line previously retried and now stops. | Keep the URL internal. Compare the full diagnostic identity with only the password mask allowed. Require complete, unambiguous evidence before reusing the existing retry budget. [Installer guide](../../.devcontainer/README.md#native-cli-install-timeouts) |

The old plan entry for production fault checks after wrap is superseded by
the [reproducible lifecycle witness](../../docs/oracle-p2p.md#lifecycle-observations).
The formal scope still depends on #13. The live relay issues still require a
natural expiry. The [hosted timing report](../../docs/reference/iteration.md#november-29-wide-input-candidate)
identifies the qualification phase that still exceeds the latency budget.

Outcome is `findings-acted`.
