# Retrospective for rotating P2P faults

| Finding | Evidence | Action |
| --- | --- | --- |
| Delayed startup pads the original prefix before the first transmitted sample. | The four-player source trace first delivers delay-two input at operation 4 with start frame 2. At operation 23 the receiver confirms frame zero. A wire-only receipt ledger rejects this valid confirmation. | Count the agreed padding when the first stamped sample arrives. The [oracle guidance](../skills/testing/references/oracle-validation.md) now names this boundary. |
| A LOAD at the affected frame can occur before a fault heals. | The first review found that the witness accepted LOADs during the hold. The measured four-player post-wrap flight arrives at operation 2081. Its repair follows at operation 2086. | Require the exact delivery before the repair. Reconcile unaffected flights and check the saved bytes during the restore. The whole comparison also rejects a jointly corrupted SAVE and LOAD at operation 2055, even with recomputed checksums. |
| Per-slot input width and flight-row width have different bounds. | The eight-player case carries three 32-byte samples in one 96-byte row. The largest compressed flight is 393 bytes against the 4,096-byte validator cap. | Replace the ambiguous width exclusion in the [profile inventory](../../docs/reference/p2p-profiles.md) with separate per-slot and combined widths. |

Outcome is `findings-acted`.
