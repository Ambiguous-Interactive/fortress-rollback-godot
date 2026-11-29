# Retrospective for P2P replay and post-wrap partitions

| Finding | Evidence | Action |
| --- | --- | --- |
| Callback checksums can hide the first differing byte. | The real frame-zero repair mutant first printed `request checksum`. The updated validator reports operation 6, peer 0, frame 0 and byte 4 with expected `79` and actual `78`. Both a stale and a valid recomputed checksum produce that result. | Compare canonical bytes first and retain both checksum controls. Keep display detail outside the reducer's failure key. |
| A stale resend can look like ongoing healthy traffic. | The four-player mutant repeats an older row on route `(1, 0)`. The next packet delivers the delayed row. The old witness accepted it. The updated check reports `wrapped partition missing fresh input in round 132 on (1, 0)`. | Check each healthy route's actual receipt progress during the cut. |
| The recovery cutoff depends on cut senders. | Both pinned engines reach the actual last held row at frame 136 in round three in the four- and seven-player cases. The former calculation included a healthy peer and reported frame 137 in round four. | Calculate the affected target from the senders on the cut. |
| Matching SAVE and LOAD bytes can share an error. | Changing the same byte in both callbacks left the ordered replay intact. The eight-player control now rejects it at operation 4364 with `wrapped partition noncanonical LOAD boundary`. | Compare the retained boundary against the independently rebuilt game state. |
| Exact object checks after parsing can miss contradictory duplicate fields. | The focused floor and P2P parser tests initially reported `ValueError not raised` for two values of the same field. Both pass with the strict trace decoder. | Use the same duplicate-key rejection for source and Godot trace evidence. |
| Rollback-only counts miss matching late releases. | Each engine observed 400 schedules, 409 LOADs, 160 one-slot matches and seven two-slot matches. The full emitted traces have the same SHA-256, `debce692aa9b6c84c459b7b5b18bad63b48db04c818d865499f99d2053a0233b`. | Record release groups that advance without LOAD alongside executed LOADs. |
| A diagnostic change can leave a second launcher control stale. | Grouped qualification run `46214184318` rejected the lifecycle `pre_state` control at the new operation-specific prefix. The ordinary focused comparison and unit gate passed before the queue run. | Run an actual lifecycle case alongside the ordinary comparison after changing diagnostic prefixes. Keep each control tied to its intended operation. |

The [oracle evidence guidance](../skills/testing/references/oracle-validation.md)
now records the exact byte, independent snapshot and healthy-route checks.
The [runtime oracle guide](../../docs/oracle.md) points to the delivered P2P
timing and packet delivery evidence, replacing its old open-work claim.

Outcome is `findings-acted`.
