# Retrospective for delayed rollback qualification

The session started at `2805a978`. Gate and Devcontainer Verify passed
on that revision. The open PR list was empty.

| Finding | Evidence | Action |
| --- | --- | --- |
| A missing startup row can look like an evicted ring tag. | The first delay-two run failed the reused-slot control with `missing confirmed input slot reuse`. The control picked a remote row that had yet to arrive. | Select the old tag and its capacity-offset replacement as a pair. The [oracle verification guidance](../skills/testing/references/oracle-validation.md) now records that check. |
| Runtime traces expose a scheduling domain outside the pinned rollback model. | Both engine pins observed 1,936 advances, 36 stalls, 176 LOADs and 57 projected states. The pinned model requires local input at the current frame. | Keep the scope in the [runtime oracle guide](../../docs/oracle.md#bounded-runtime-prediction-exploration). The formal scheduling follow-up is [#598](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/598). |
| Deep copies can dominate a trace projection that changes only a few fields. | Retained pressure artifacts matched after comparing the old and new projection paths. The omission control still identified operation 17,212. | Copy each projected record and packet and the nested fields that change. Preserve the raw evidence for receipts. [Iteration measurements](../../docs/reference/iteration.md) |
| A late debugger callback can carry an earlier frame. | For a natural Firefox expiry, the exact quality carrier joined Gecko receipt to native admission. This bounded 15 subsequent frame arrivals before expiry, assuming the documented clock error limit. Two directly calibrated controls agreed with the causal bounds. | Preserve the anchor and the clock assumptions when describing the first unobserved stage. [Archived room evidence](../../docs/native-backend-migration.md) |

Both pins produced byte-identical delayed traces. The two zero-delay
traces match the previous baseline byte for byte.
The six delayed controls cover the scheduled frame, local and remote prefill,
the reused snapshot slot and both evicted input tags.

The oracle guide now lists the tested delay-two scope. Its previous
zero-delay-only description is obsolete. The existing formal checks
still accept the complete 43- and 58-transition traces and reject the
three changed transitions on both pins.

Outcome is `findings-acted`.
