# Retrospective for peer verification

Main started at `7d773c85`. Gate and Devcontainer Verify succeeded, and no
session PR was open.

| Finding | Evidence | Action |
| --- | --- | --- |
| The wide observer spent time copying state it did not report. | The instrumented Godot 4.3 shaped replay spent 8.503 seconds recording. Event and transition drains accounted for about 1.5 seconds in a second sample. A focused metrics read lowered recording to 1.802 seconds and preserved the full trace. | Read only the endpoint timing fields. Compare full case artifacts before changing the qualification claim. Record the method in the [infrastructure evidence guide](../skills/testing/references/infrastructure.md). |
| A completed frame check missed premature publication. | The wrapped LOAD control reported frame seven while a request was outstanding. The stronger test required six and failed at that assertion. Both pinned Godot versions passed the stock case with 145 assertions per repeat. | Check visibility during each request as well as after completion in [rollback fundamentals](../skills/rollback-fundamentals/SKILL.md). |
| A hard workflow timeout can bypass local artifact sealing. | `python3 scripts/oracle/test_nightly_p2p.py -v` killed the runner at a checkpoint. The separate seal verified the partial log and replay instructions. The workflow budget check failed when checkout had no deadline. | Checkpoint before each workload and seal from a separate step. Bound setup, execution, sealing, and upload to 124 minutes inside the 130-minute job. Track hosted upload and replay evidence in #618. |
| Two command builders drifted on offline mode. | The interruption test found `--offline` in the full recorded command and missing from single-workload regeneration. Both commands kept the flag after the repair. | Render both regeneration commands from one builder that retains the player selection and offline mode. |
| A small observer change can expire a reviewed dependency fingerprint. | `make test-llm` reported `unresolved_resource` for `tests/oracle/p2p_trace.gd` after an optional status-read edit. Removing that edit restored the exact reviewed reader. The focused selector and workflow suites passed 31 tests. | Keep the timing change in the lifecycle observer. The file-read review and fail-closed selector still apply. |

The [source inventory](../../docs/reference/INVENTORY.md#scoped-snapshot-and-sync-test-audit)
records the scope limits for the dense ring, snapshot ownership and sync-test
request sequence. The [nightly seed guide](../../docs/oracle-p2p.md) describes
how to replay a saved schedule from the sealed evidence.

Outcome is `findings-acted`.
