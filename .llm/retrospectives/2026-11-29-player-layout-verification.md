# Retrospective for player layout verification

The work started at `02becf09`. The [P2P guide](../../docs/oracle-p2p.md#first-divergence-shrinking),
[model guide](../../docs/oracle.md#bounded-rollback-model-projection) and
[reference guide](../../docs/reference/README.md#coverage-certification) give
the commands and acceptance boundaries.

| Finding | Evidence | Action |
| --- | --- | --- |
| A roster reduction can make a retained slot send from an earlier operation. | The rejected `[1, 2, 1]` projection keeps a valid numeric delivery ID. The unchecked Godot trace still reports `operation 3: confirmed_frame mismatch`. The pinned source guard reports `operation 3: projected delivery packet origin changed`. | Project emissions in original order and compare the mapped origin before starting Godot. |
| Identical diagnostic text can refer to a different operation after a reduction or fresh replay. | The roster regression expected `(0, 1, 2)` and received `(1, 2)`. The operation-only regression accepted `operation 1` in place of `operation 2`. A fresh-source fixture reassigned a diagnostic packet to a different producer. | Compare indexed diagnostics through the retained operation map in both reduction passes and before final confirmation. |
| A coverage extension can reorder an existing test. | Fresh review found that the exact-window fixture moved a remote receive before local submit. After restoring the sequence, the original 43 transitions and wrong-LOAD control at transition 33 still pass. The added recovery fixture consumes 58 transitions, with early resume rejected at 19. | Verify the original authored operations when extending a deterministic case generator. |
| A digest of a test receipt cannot show that the receipt contains the claimed test. | A real Godot 4.7.2 receipt covered `ownership`. Rebinding the same receipt to `loss_ack` failed with `was not executed and passed in the native receipt`. | Match a coverage claim to its executed case, engine, seed, revision and pins. Derive the expected audited family inventory independently from the verified archive. |
| A second launch can rebuild a shared oracle while the first comparison is running. | The overlapping Godot 4.3 warmup ended at `p2p_launch.py` with `evidence identity changed: Rust oracle executable; rerun`. Both sequential pairs passed with identical case and trace hashes. [Lifecycle measurements](../../docs/reference/iteration.md#november-29-wrap-and-lifecycle-case-workers) | Serialize Cargo-backed comparison waves by canonical target binary. |
| Parallel case execution can preserve the first failing case. | Two workers cut case replay from 179.4 to 92.5 seconds on Godot 4.3 and from 169.9 to 87.7 seconds on 4.7.2. Both layouts preserved 23 ordered cases, 407 controls and the same minimized report after two injected failures. The 4.3 lane comparison used warm builds. [Lifecycle measurements](../../docs/reference/iteration.md#november-29-wrap-and-lifecycle-case-workers) | Keep the worker limit and assert ordered failure reporting when comparing layouts. |
| The inventory needs archive bytes and relative names. | A test with the original Python 3.11 extraction signature failed on an unexpected `filter` keyword. Streaming the verified archive matches the pinned ledger across 741 files and 401 source families. [Python extraction API](https://docs.python.org/3.11/library/tarfile.html#tarfile.TarFile.extractall) | Read and classify regular archive entries directly. |

The [transport tooling note](../knowledge/transport-tooling.md) now includes
projected send order and indexed diagnostics. Testing used original-step and
raw runtime evidence because syntax alone cannot preserve a game delivery's
provenance. Related prior work uses semantic reconstruction to reduce valid
programs. We applied its dependency-checking principle to roster projection.
[DRReduce preprint](https://arxiv.org/abs/2605.19412v1)

The [workspace hygiene skill](../skills/workspace-hygiene/SKILL.md) replaces
checkout-based isolation guidance with the canonical binary boundary.

The plan now points to #588 for input-value reduction. The remaining audit and
model work stays tracked by #13 and #20.

Outcome is `findings-acted`.
