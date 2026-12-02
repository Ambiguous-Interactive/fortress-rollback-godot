# Retrospective for spectator startup and peer contracts

Main Gate 46776326187 and Devcontainer Verify 46776325992 passed on
`c3da483c`. The authenticated open PR inventory was empty.

| Finding | Evidence | Action |
| --- | --- | --- |
| A room deadline can cover another participant's cold start. | In hosted run 46779156320, the host still polled at the 15-second roster boundary. The remote requested entry 567 ms after the host timed out. The 17-second held-export control failed the original schedule and passed the revised schedule with 48 canonical comparisons. | Authenticate both seated pages before starting room work. Match the join request to the same server admission and SDK roster. [Browser integration evidence](../skills/testing/references/browser-integration.md) |
| An observed ready flag can outlive an application failure. | The startup controls set terminal state after readiness and during room publication. The initial repair opened the viewer in those cases. The guarded handoff rejects each case. | Read failure and write the release or room code in one browser operation. Stop concurrent navigation continuations on the first owned error. [Browser integration evidence](../skills/testing/references/browser-integration.md) |
| A bounded event-count check can pass with reversed normal events. | The Godot 4.3 negative control returned resume before interruption. The exact sequence test rejected both fresh processes. Both stock editors passed. | Bind the audited drain scope to the exact event order, empty second drain and retained terminal cause. [Source inventory](../../docs/reference/INVENTORY.md#frame-records-event-drains-and-checksum-health) |
| A driver status snapshot repeats work even if only the current frame is read. | The byte-only path read four snapshots before and three after on both pins. Checksums matched in every benchmark. Four-player wall time rose on 4.3 in the shared-host sample. | Reuse the frame captured at entry. Report operation counts and measured CPU beside variable wall time. [Hot-path evidence](../../docs/experiments/session-hot-path-performance.md#byte-only-step-status-reuse) |
| Public browser ICE states can differ from the underlying transport's notification. | The exact Chromium pin logged two remaps from internal failed to public disconnected after selected TURN TCP loss. Firefox did not expose public failed within 23 seconds of either tested cut. | Keep the trusted public state requirement in the witness and document the measured browser boundary. [WebRTC evidence](../../docs/signalfish-webrtc.md#platform-and-evidence-limits) |

The later paired relay-plan failure has a separate receipt and follow-up.
The updated job inventory replaces the old unlocalized roster explanation.
Outcome is `findings-acted`.
