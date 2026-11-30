# Retrospective for delayed input and exported spectators

The session started at `ac771186`. Gate 46325585398 and Devcontainer
Verify 46325585502 succeeded on that head. The open PR list was empty.

| Finding | Evidence | Action |
| --- | --- | --- |
| The last cursor change can make a staged input eligible after the last observed operation. | The first delay-two projection omitted stamps 19 and 20. The repaired pin replay accepted 136 transitions and installed stamp 19. Its only deferred row was local stamp 20 with byte `01`. | [Oracle validation](../skills/testing/references/oracle-validation.md) now requires the exact terminal buffer. The [model scope](../../docs/oracle.md#delay-two-scheduling-and-ring-reuse) distinguishes exhaustive exploration, runtime transitions and pinned projection. |
| A queue case can pass after the affected bytes or retained range change. | Both pins passed the old assertions with three mutations. The new assertions reject the early side-slot write, the wrong first gap byte and the one-past-end retained range independently. | Map the specific assertions in the [rollback-floor applicability audit](../../docs/input-queue.md#pinned-rollback-floor-applicability). Both pins reject a receipt that omits the mapped `global_floor` result. |
| A workflow can log a requested flag while launching the job without it. | The first test still passed when a receive tracing flag was printed in setup. The revised test fails that mutation and captures the complete launcher arguments. | Validate dispatch inputs before building and assert the executed argument list. [Workflow tests](../../scripts/tests/test_workflow_tiers.py) |
| A browser can complete registration while a host rejects a valid HTTP pending response. | The host waited on `/viewer` with status 202 while the viewer registered. Both engine pins printed `status type=3 equality=true membership=false` for parsed HTTP status. | [GDScript runtime facts](../knowledge/gdscript-runtime.md) records the numeric distinction. The [spectator room guide](../../docs/reference/spectator-relay-qualification.md#exported-chromium-spectator-room) replaces the native-seat description. |

The browser review found a receipt that copied its planned departure frame.
The revised controller waits for the host and paused viewer, and the host
records the first successful post-departure step. The injected seated send
refusal failed the old witness with `seated relay poll 9 (peer 0)`. On both
pins the revised witness retried that exact packet and the frame-zero
spectator row. Both observed departure and resumption at frame 20.

The editor, formatter and linter already specified 180 columns. A probe
using the formatter's default 100-column width reported
`1 file would be reformatted`. With the tracked root `gdformatrc`, it
reported `1 file would be left unchanged`. The style skill now points
to the tracked configuration.

The focused delay-two traces matched byte for byte on both pins. The two
scheduling mutations failed at transitions 1 and 57. The 16 local relay
cells passed without a natural expiry. The verified archive phases still
require a matching live expiry for direct browser-clock attribution.

Same-room replacement and late exported SDK events stay in
[#600](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/600).
The broader pinned source audit remains open.

Outcome is `findings-acted`.
