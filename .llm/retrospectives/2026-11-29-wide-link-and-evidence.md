# Retrospective for wide-link recovery and verification evidence

The session started at `975618eb`. [The P2P fleet guide](../../docs/reference/p2p-fleet.md)
records the wide schedule, recovery bounds and replay command.

| Finding | Evidence | Action |
| --- | --- | --- |
| Confirmation can catch up completely after real byte pressure. | The shaped link held 256 bytes at healing. Peer 1 first repaired frame 144 after 64 ms. The shaped and unlimited runs each produced 154 byte-identical canonical rows. | Require a confirmation gap at heal and compare matching canonical rows at the end. Fix original samples by game frame so a stall preserves the later input sequence. |
| Clock equality can conceal delivery after the recipient's visit. | The adversarial pass found that a same-clock delivery after the step would pass the earlier timing check. An unaccounted post-heal removal failed with `wide pressure packet 16100 missed its scheduled visit` under the revised rule. | Check packet producer, departure, arrival and recipient step order together. Check every clean flight when the last reservation drains. |
| Large callback traces can exceed an independent codec validator's input cap. | Compact full JSON at 35,812,919 bytes failed with `input bounds`. The 16,276,875-byte codec projection returned `{"complete":true,"packets":17425}`. Changing an encoded length still failed with `raw packet encoded size`. | Keep every packet, delivery and outgoing owner in the codec input. Validate the full callbacks separately and retain the ordinary byte cap. |
| Snapshot availability and diagnostic window retention are separate contracts. | The public driver detected the frame-2 checksum collision on both pins. The old report omitted both comparison snapshots. A real empty-state rewind lost its checksum. | Keep both snapshots in the opt-in report and reuse SAVE publication after a completed LOAD. The [rollback skill](../skills/rollback-fundamentals/SKILL.md) records the distinction. |

The [oracle guidance](../skills/testing/references/oracle-validation.md)
now describes byte-queue arrival evidence and bounded codec projections. The
pressure witness supersedes its plan entry. The remaining production post-wrap
mutation work has [issue #592](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/592).

Outcome is `findings-acted`.
