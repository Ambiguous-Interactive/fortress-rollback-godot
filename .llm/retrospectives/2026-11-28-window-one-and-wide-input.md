# Retrospective for P2P admission and wider inputs

| Finding | Evidence | Action |
| --- | --- | --- |
| The receipt fold can rise during local staging. | The withheld-input replay fails at operation 12 before the fix. Both runtimes report confirmation 1, while the pinned source uses frame 0 for admission and saves the repaired frame 1. | Compare both frontiers and the ordered repair. Verify a changed retry is rejected and an empty expert retry consumes the retained buttons. |
| The same roster set can arrive in different declaration order. | The first packing change failed the reversed-local-order retry control at byte 0. The original runtime and the corrected packer emit `0a00000015000000`. | Use the peer's negotiated order for packed rows. Preserve the permutation in the wire assertion. |
| A compressed length has different units from a receive allowance. | A 768-byte decoded source flight uses 778 compressed bytes with varying samples and 48 with held inputs. A four-row Godot packet uses 859 encoded bytes in both cases. | Record row, decoded, compressed and encoded sizes. Compare predicted and repaired game bytes against an equivalent run without the refused flight. |
| The local unit gate and the native/Web ownership probe select different inventories. | Hosted reference controls rejected the omitted `window_one_repair` inventory entry after the local unit gate had passed. The focused inventory test reproduced the missing entry. | Register the new case for both ownership paths and run the existing reference controls before the next push. |

The [oracle guidance](../skills/testing/references/oracle-validation.md) now
states these checks. It previously described every repeated cap attempt as
holding the same frame. The [profile report](../../docs/reference/p2p-profiles.md)
now includes the resolved window-one case and the measured 64-byte scope.
Issue [#574](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/574)
tracks more rotating-fault populations.

Outcome is `findings-acted`.
