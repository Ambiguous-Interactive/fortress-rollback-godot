# Retrospective for Python coverage evidence

The session started at `975618eb`. The scoped verifier covers the unittest
and Godot-backed spectator mappings. The wider semantic inventory remains
under [B2](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/13).

| Finding | Evidence | Action |
| --- | --- | --- |
| Changing the shape of an executable identity affected a second launcher. | The complete 4.3 spectator comparison returned `spectator engine changed during observation`. The focused production entry point passed with the pre-regression helper and with the repair. | Recheck the full fingerprint at the spectator boundary. Publish its SHA-256 in the receipt. |
| An artifact can omit a registered test and still be internally consistent. | A scoped coverage control removed every case but one and recomputed the artifact and bundle digests. The verifier rejects the shortened inventory. | List the selected file again using the same Python interpreter. Compare registered cases and require individual passing verdicts. |
| A formal result needs the projection and logs it claims to check. | On both editor pins, the persisted projections match the reconstructed original observations. Accepted steps consume every projected state. Rejected steps retain their expected deadlock cursor. | Keep the original files beside the receipt and bind them by digest. The 4.3 receipt fell from 15 MiB with copied observations to 49 KiB with sidecars. |

The [testing guidance](../skills/testing/references/infrastructure.md)
now records independent case inventory checks and executable identity sweeps.
The [coverage guide](../../docs/reference/README.md#coverage-certification)
owns the evidence layout. The scoped result establishes the recorded local
execution and retains reproducible input files for an independent rerun.

Outcome is `findings-acted`.
