# Retrospective for silent WebRTC and relay lifetimes

Main `7358048c` passed Gate 47227135018. GitHub returned zero open PRs.
The session worked on gameplay recovery, relay identity, spectator final
playback and callback completion in one candidate.

| Observation | Evidence and action |
| --- | --- |
| Local WebRTC send acceptance can outlive direct delivery. | The three-seat seed-1701 control sent on an open channel and reached local frames 16, 9 and 10 instead of 20. The repaired coordinator switched only the affected pair and both peers later used fresh channels. |
| Two serial silence windows can exhaust a working relay's delivery budget. | Group 47235530918 expired the 4.3 receiver 2.043120 s after the last accepted donor packet. The 4.7.2 job passed. The coordinator now holds the due retry during the receive pass and gives an established peer a shorter reciprocal interval after newer accepted relay traffic. Both pins passed 51 focused cases with the original expiry. |
| A silence budget suited to two seats can quarantine healthy links in a wider rendered mesh. | In group 47244392464, 4.3 latched relay before the fault ran and 4.7.2 latched relay on untouched links after repair. Recorded service gaps reached 408 ms. The example budgets 1.2 seconds of silence and four seconds to disconnect in wider meshes. It commits the profile only after the room freezes successfully. |
| Relay can sustain gameplay after the SDK runs out of channel replacement attempts. | In group 47248115966, the 4.3 pair closed its original and three replacement channels while untouched links stayed direct. Wider mesh rooms give each SDK attempt eight seconds. The silence witness lets recovery signaling flow when it closes the repaired pair's old channel. |
| A timer keyed by recipient can survive the channel it describes. | A lone successful send on the replacement left the route unwatched. Another channel inherited an earlier candidate's ready time. The pinned route cases now cover both silent and unready fallback at exact grace boundaries. |
| A direct refusal can let a later packet pass on relay. | The zero-grace regression sent the 40-byte tail before the one-byte head. The coordinator now keeps the tail until the direct head has been sent or reclaimed. |
| A later valid relay input is weak evidence for a specific correction. | The Chromium receipt now requires a private carrier covering the predicted frame and the corrected boundary on all four seats. A later valid carrier is a negative control. |
| Identical plan contents do not identify the SDK attachment. | Reattaching the same client and roster allowed old relay sends and receives on both pinned engines. A stable attachment stamp now fences that work and valid in-place plans can continue. |
| A successful callable return can arrive after its attachment was retired. | The existing opaque-lifetime case expected zero completions and received one. The final relay and fallback failure suites passed 26 cases on each pin after restoring the post-callback delivery guard. |
| The viewer still owns playback after it has received an authenticated complete END. | The stock runtime stopped at frame 43 after real host socket closure. The repaired runs drained five queued rows and compared 48 canonical states on each engine. Both event orders retain local playback cancellation. |
| A configured capture can settle before opening a request batch. | Callback and expert clients got zero completion notices on startup and termination. The paired regression now receives one notice for each attempt and verifies the ownership guard during the callback. |

[Transport knowledge](../knowledge/transport-tooling.md) records the channel
and attachment boundaries. The [fallback guide](../../docs/signalfish-fallback.md)
drops the completed server-issued promotion from its open-work list.
The remaining physical TURN case is [issue #656](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/656).

Outcome is `findings-acted`.
