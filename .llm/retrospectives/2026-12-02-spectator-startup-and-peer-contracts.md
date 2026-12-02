# Retrospective for spectator startup and peer contracts

Main Gate 46776326187 and Devcontainer Verify 46776325992 passed on
`c3da483c`. The authenticated open PR inventory was empty.

| Finding | Evidence | Action |
| --- | --- | --- |
| A room deadline can cover another participant's cold start. | In hosted run 46779156320, the remote requested entry 567 ms after the host timed out. In run 46781393780, the viewer authenticated 14.272 seconds into the remote's relay-plan wait. Each 17-second held-export control failed before the complete startup change and passed afterward with 48 canonical comparisons. | Authenticate every required page before starting room work. Join server admission to the SDK roster and HTTP responses to the stage that consumed them. [Browser integration evidence](../skills/testing/references/browser-integration.md) |
| An observed ready flag can outlive an application failure. | The startup controls set terminal state after readiness and during room publication. The initial repair opened the viewer in those cases. The guarded handoff rejects each case. A subsequent controller double also accepted a flag the real host scene was still reading under its old name. | Check failure and update the release or room code in one browser operation. Stop sibling navigation on the first owned error and verify the handoff in an actual export. [Browser integration evidence](../skills/testing/references/browser-integration.md) |
| Separate startup timers can disagree about when a staggered handoff is valid. | The PR review found a late viewer could fit into a second controller wait while the early host's timer expired. The corrected control accepts authentication at 29.999 seconds and refuses at 30.000. | Bound navigation and authentication with one monotonic phase. Keep later handoffs inside the original page watchdog. [Spectator comparison](../../docs/reference/jobs.md#serial-and-paired-spectator-cells) |
| A bounded event-count check can pass with reversed normal events. | The Godot 4.3 negative control returned resume before interruption. The exact sequence test rejected both fresh processes. Both stock editors passed. | Bind the audited drain scope to the exact event order, empty second drain and retained terminal cause. [Source inventory](../../docs/reference/INVENTORY.md#frame-records-event-drains-and-checksum-health) |
| A driver status snapshot repeats work even if only the current frame is read. | The byte-only path read four snapshots before and three after on both pins. Checksums matched in every benchmark. Four-player wall time rose on 4.3 in the shared-host sample. | Reuse the frame captured at entry. Report operation counts and measured CPU beside variable wall time. [Hot-path evidence](../../docs/experiments/session-hot-path-performance.md#byte-only-step-status-reuse) |
| Public browser ICE states can differ from the underlying transport's notification. | The exact Chromium pin logged two remaps from internal failed to public disconnected after selected TURN TCP loss. Firefox did not expose public failed within 23 seconds of either tested cut. | Keep the trusted public state requirement in the witness and document the measured browser boundary. [WebRTC evidence](../../docs/signalfish-webrtc.md#platform-and-evidence-limits) |

The job inventory records both captured boundaries and the held-page controls.
Hosted run 46782422075 cleared all seven verdicts in serial and paired modes
on both editors. CI uses the measured paired width for those two lanes.
Outcome is `findings-acted`.
