# Retrospective for P2P sample reduction

The session started at `a3357895`. The [P2P oracle guide](../../docs/oracle-p2p.md)
documents the replay and the combined input-width and prediction-window case.

| Finding | Evidence | Action |
| --- | --- | --- |
| The same diagnostic can survive a changed packet producer during reduction. | Removing an incomplete local submission leaves a valid delivery ID. Direct Godot replay still gives `operation 4: confirmed_frame mismatch`. The replay guard gives `operation 4: reduced delivery packet origin changed`. | Build the candidate with the real reducer and compare fresh producer, ordinal, route and message kind. |
| Repeated submissions can own one staged sample. | The regression expected two copies of a 32-byte sample narrowed to `01` at the tail and received two unchanged `81` values. The source trace in the live witness emits the delayed sample once and sends nothing on retry. | Group both submissions using the source cursor, slot and active delay. Vary the group within the shared budget. |
| Testing the wide-input and deep-prediction limits separately misses their interaction. | Both Godot pins matched 779 operations and 516 packets at width 64 and prediction window 128. The first blocked and resumed operations were 384 and 395. Each replay confirmed frames through 127. | Retain the combined case and drain 16-row batches with the remote input withheld. |
| One production fault can preserve the usual success shape until a later turn. | The stale duplicate ACK only diverges when the pending retry should go out. The minimized replay retains both copies of the ACK from one producer and verifies the omitted retry's producer. | Drive the actual endpoint through the retry deadline and preserve the producer evidence in the minimized receipt. |

The [transport tooling note](../knowledge/transport-tooling.md) now covers
repeated staged submissions. Hierarchical delta debugging informed the choice
to test a whole input first and split rejected bit ranges. This is a bounded
reducer with a fixed-width sample contract.
[Hierarchical Delta Debugging](https://www.cs.ucdavis.edu/~su/publications/icse06-hdd.pdf)

Outcome is `findings-acted`.
