# Retrospective for P2P sample reduction

The session started at `a3357895`. The [P2P oracle guide](../../docs/oracle-p2p.md)
documents the replay and the combined input-width and prediction-window case.

| Finding | Evidence | Action |
| --- | --- | --- |
| The same diagnostic can survive a changed packet producer during reduction. | Removing an incomplete local submission leaves a valid delivery ID. Direct Godot replay still gives `operation 4: confirmed_frame mismatch`. The replay guard gives `operation 4: reduced delivery packet origin changed`. | Build the candidate with the real reducer and compare fresh producer, ordinal, route and message kind. |
| Repeated submissions can own one staged sample. | The regression expected two copies of a 32-byte sample narrowed to `01` at the tail and received two unchanged `81` values. The source trace in the live witness emits the delayed sample once and sends nothing on retry. | Group both submissions using the source cursor, slot and active delay. Vary the group within the shared budget. |
| Testing the wide-input and deep-prediction limits separately misses their interaction. | Both Godot pins matched 779 operations and 516 packets at width 64 and prediction window 128. The first blocked and resumed operations were 384 and 395. Each replay confirmed frames through 127. | Retain the combined case and drain 16-row batches with the remote input withheld. |
| One production fault can preserve the usual success shape until a later turn. | The stale duplicate ACK only diverges when the pending retry should go out. The minimized replay retains both copies of the ACK from one producer and verifies the omitted retry's producer. | Drive the actual endpoint through the retry deadline and preserve the producer evidence in the minimized receipt. |
| A packet-count limit cannot show byte pressure. | The shaped fleet replay queues 393 datagrams and drops 63 at the 256-byte bound. At healing it holds 154 bytes, then drains to zero. Both pins agree on 571 canonical rows. The unshaped planner output matches the previous implementation byte for byte. | Apply the pinned codec length to the directed queue and record the backlog at healing and at the final step. [Fleet guide](../../docs/reference/p2p-fleet.md#directional-bandwidth) |

The receipt review suggested using the original operation index in the
minimized trace. The duplicate-ACK trace retains original operations
`[1, 2, 3, 4, 5]` and ends at index 4. Receipt construction now derives
that index from the original operation recorded by the reducer.

The [transport tooling note](../knowledge/transport-tooling.md) now covers
repeated staged submissions. Hierarchical delta debugging informed the choice
to test a whole input first and split rejected bit ranges. This is a bounded
reducer with a fixed-width sample contract.
[Hierarchical Delta Debugging](https://www.cs.ucdavis.edu/~su/publications/icse06-hdd.pdf)

Outcome is `findings-acted`.
