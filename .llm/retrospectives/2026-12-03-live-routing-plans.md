# Retrospective for live routing plan changes

Main began at `1e478ba5`. Gate 47012599701 and Devcontainer Verify 47012599601
passed. No pull request needed to be carried forward.

| Observation | Evidence and action |
| --- | --- |
| Detaching the SDK on a real relay plan also removes its next plan listener. | The `live_replan` baseline failed in both fresh processes. Each peer confirmed beyond frame 20 and then entered `failed`, sent zero direct packets, and confirmed no new input after the mesh plan. Keep the opted-in listener attached and let the SDK retire direct links. |
| A source-compatible default argument can still break a GDScript override. | `make gate` reported mismatched `freeze()` signatures in two lifecycle suites. Configure the match before freeze and preserve the original virtual signature. |
| Releasing signaling immediately after seeing the revision can hide a confirmation stall. | Fresh adversarial review found that gap. The revised witness requires twelve more confirmed frames while outgoing mesh signaling stays held. It compares original relay inputs and canonical states during the hold. |
| Either endpoint can see the remote channel close before its own SDK handles the new plan. | In the first 4.3 browser run, both callbacks received the captured input while live and neither received it after retirement. Only one endpoint saw its local handler detach while the channel was open. The validator now proves each callback is cleared before replay and requires all observed channels and peer connections to close. |
| The pinned server preserves the topology of a finalized room. | The [qualification guide](../../docs/signalfish-fallback.md#live-routing-plan-changes) distinguishes controlled relay plans consumed by the real client from the server's actual mesh plan. The server-originated topology transition stays in #38 and #75. |

The second browser wave ran both pinned tools with `--online-replans --offline`
and printed `{"passed": true, "engines": ["4.3", "4.7.2"], "runs": 2}`.
It compared 698 and 703 canonical states respectively. On 4.3 the peers
confirmed frames 44 and 46 while signaling was held. On 4.7.2 they confirmed
45 and 47. Each peer then received original direct input and confirmed beyond
frame 125. The final relay stages advanced past frame 150 with the original
room and rollback identity. Four signaling sockets, eight peer connections
including constructor handles, and twelve data channels closed.

Outcome is `findings-acted`.
