# Retrospective for P2P confirmed history

| Finding | Evidence | Action |
| --- | --- | --- |
| Send-window row count alone cannot bound compressed bytes. | At operation 126, an undrained flight held 127 rows of 32 bytes and compressed to 4,116 bytes. The source observer rejected it with `compressed bytes`. Both engine pins reached the 128-frame cap after the schedule drained flights every 32 rows. | Record both limits in the [oracle guidance](../skills/testing/references/oracle-validation.md). Keep both width profiles at the cap. |
| Delivery records can claim false confirmation between advances. | The old wrap witness accepted operation 1940 reporting confirmation through frame 129 while the last contiguous received row was 128. The revised witness rejects it with `operation 1940: confirmation exceeds received input`. | Check original receipt per endpoint on every operation. Replace the old wrap documentation with the measured receipt contract. |
| Packet inventory alone cannot prove checksum publication order or asymmetric delay. | Review moved the local checksum publication after the remote receipt and the initial guard passed. The final guard rejects it with `wrapped desync missed the local checksum publication before receipt`. The exercised trace compares frame 180 after 19 wrapped loads and 17 delayed post-wrap rounds in one direction. | Bind the local checksum to an earlier publication. Measure delivery lag between observed emission and delivery. |

Outcome is `findings-acted`. Wider mixed-fault meshes are tracked in
[#569](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/569).
