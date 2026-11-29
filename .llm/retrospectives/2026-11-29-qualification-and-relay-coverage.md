# Retrospective for qualification and relay coverage

The session started on `da98c6a9`. Gate and Devcontainer Verify passed on
that revision. The open PR list was empty.

| Finding | Evidence | Action |
| --- | --- | --- |
| Wide-input qualification spends most of its time executing independent Godot witnesses. | In the 4.3 serial run six Godot processes took 193.830 seconds. Four planner runs took 33.985 seconds. The original hosted oracle launcher ran for 523.0 seconds on 4.3 and 371.9 seconds on 4.7.2. | Reuse the bounded process workers with separate files for each profile. Compare both confirmed histories before writing the shared receipt. [Local measurements](../../docs/reference/iteration.md) |
| Aggregate omissions can hide complete evidence for a focused relay direction. | A headed Firefox control produced 58 exact carriers before expiry. The unchanged receipt classified all 58 as `decoder_capture` before the change and as `relay_decode` afterward. | Require a valid focused cutoff and the exact sender's raw eviction watermark. The proxy tests cover timestamps, missing scope metadata, and unmatched carriers. [Relay migration evidence](../../docs/native-backend-migration.md) |
| Python equality can conflate altered scalar types in archive evidence. | Changing a recorded line number to `true` or `1.0` passed the initial scope verifier. A colliding top-level alias could also contribute to the verified tally. | Compare the regenerated inventory as typed JSON values and restrict scope claims to verified source identities. The coverage controls also reject a receipt missing an executed ownership case. [Inventory contract](../../docs/reference/INVENTORY.md) |

The complete oracle suite exposed a stale schedule-hint fingerprint after
the launcher changed. The old fingerprint covered the full module,
including worker orchestration. Replay the prior hints through the
verified Rust observer and compare the generated payload before
refreshing the fingerprint. The schedule-hint test checks the fingerprint
and case inventory.

CodeRabbit found that a focused sync stream has an aggregate omission
count and no sender watermark. The focused sync control failed with
`actual null`, expected `relay_decode`. The fix checks the page cutoff
and zero omissions for sync. A second control reproduced a raw decoder
record accepted past the page cutoff. Both decoder and carrier timestamps
now respect that cutoff. The combined proxy and hold suite reported
`17 tests`, `17 passed`, and `0 failed`.

The inventory guide now describes per-behavior decisions within a mixed
source family. The previous schema limitation is obsolete for those
decisions. The full family audit and natural browser expiry investigations
remain open. The [oracle verification guidance](../skills/testing/references/infrastructure.md)
records the receipt checks for parallel cases.

Outcome is `findings-acted`.
