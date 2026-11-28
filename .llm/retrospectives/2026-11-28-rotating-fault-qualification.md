# Retrospective for rotating fault qualification

| Finding | Evidence | Action |
| --- | --- | --- |
| A byte-matching LOAD can earn repair credit out of order. | The baseline accepts the real four-player trace after moving its LOAD to the end of operation 2086. The new witness reports `operation 2086: mixed fault LOAD lacks immediate replay of frame 128` and accepts the unchanged trace with 20 recoveries. | Require a same-frame ADVANCE immediately after the LOAD and compare the resulting state with independent replay. |
| An input emitted by the final poll can escape round accounting. | A synthetic extra input in the preserved four-player trace is rejected with `operation 2446: mixed fault input emitted outside step`. | Reject input outside step emissions, check both delivered frame bounds, and carry the exact lost original row in the release receipt. |
| An advance can expose a newer confirmation than its checksum pass uses. | The three-player baseline reported a checksum early at operation 427. The 288-operation minimization reproduced the mismatch at operation 287. Both pins now compare all 1,070 original operations and 612 packets. | Capture the pre-submission fold capped at the starting frame. Publish that frontier after accepted callback completion. |
| A linked checkout can relink the shared Rust executable after another launcher samples its identity. | Both broad mesh runs printed 74 successful comparisons and ended with `evidence identity changed: Rust oracle executable; rerun`. The final focused and lifecycle receipts verified unchanged identities. | Document shared-build ownership and direct replay in workspace hygiene. Keep the aggregate identity guard. |
| Stock compositor updates can accompany a WebGL error. | Six unmodified WebKit templates displayed red then blue and logged 16 framebuffer self-blit errors each. Chromium and both pinned WebKit implicit-swap controls logged zero errors. | Keep the pixel and error gates. Record the stock Godot 4.8 RC 1 results with the existing browser fixture. |
| The worked verification example retained a stale abort verdict. | Both pinned editors returned `failure=case_aborted count=1 passed=False complete=True`. The merged baseline ran 31 runner controls successfully on each editor. | Update the reproduction commands and verdict. Keep release certification tied to the separate semantic inventory audit. |
| A historical run can support the wrong case inventory after a coverage change. | Run 44165871602 passed at `0468c849`, whose oracle tree has no rotating-fault cases. The current local receipts contain all four new cases. | Name which checkout each published run covers. Link local receipts for new cases and use their merge candidate for public CI evidence. |

The [oracle guidance](../skills/testing/references/oracle-validation.md) replaces
the earlier rule that gave credit for a matching LOAD anywhere after release.
The [verification policy](../../docs/verification-policy.md) now uses the current
runner verdict and keeps local session logs outside tracked source.
The [roadmap](../../PLAN.md) points to partition healing after queue wrap.
The [WebKit report](../../docs/signalfish-webrtc.md) records the current stock
template result and keeps the full room acceptance linked to its issue.

Outcome is `findings-acted`.
