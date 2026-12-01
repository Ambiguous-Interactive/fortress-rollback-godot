# Retrospective for configuration and browser lifetimes

The session started from `2834e110`. Main Gate and Devcontainer Verify
both succeeded, and the repository had no open PRs.

| Finding | Evidence | Action |
| --- | --- | --- |
| The browser exposes three different states during a route cut. | TCP TURN loss produced `disconnected` in both ICE APIs, followed by aggregate connection `failed`. UDP reached the same session deadline without a browser state transition. | Keep the observations separate in the [browser evidence rules](../skills/testing/references/browser-integration.md) and preserve the ICE failure gate. |
| Agreement between two receipts can hide a missing field. | Removing the prediction observation from Rust and Godot originally passed. The fixed comparison reports `Rust defaults: missing ['prediction'], unexpected []`. | Require the full case inventory and distinguish actual session settings from helper defaults in the [configuration audit](../../docs/reference/session-configuration.md). |
| Browser dispatch can succeed after the game receive handler is gone. | The first receipt counted a test listener. Replacement handlers, repeated close and detachment after entering `closing` could also pass partial repairs. | Match the Godot handler from the live control through retirement. Require removal while the channel is open and retain the first close observation and original socket. Record the rule in the [browser evidence guide](../skills/testing/references/browser-integration.md). |
| Chromium's generated socket path can block a witness before gameplay. | The first launch stopped at `Socket path too long` for `SingletonSocket`. The same route ran with a short owned temporary root and wrote its logs under the scratch cache. | Keep the existing [infrastructure guidance](../skills/testing/references/infrastructure.md). |
| An acquisition error can be localized without explaining a separate stall. | Hosted run 46301717206 recorded HTTP 404 and `E404` before the wrapper phase. Both architectures installed the same OpenCode 2.4.3 on retry. | Retain #249 for a receipt from a natural 120-second timeout. |
| A long qualification launcher needs phase evidence before changing lane layout. | The 4.3 wide P2P launcher took 399.1 seconds. The verified ZIP places both main Godot pairs at 23:17:16 UTC and the omission-control Godot pair at 23:18:46 UTC. | #616 tracks per-phase timings and preserves the canonical result and omission control. |
| Fresh projects can collide during concurrent exports. | All six serial spectator admission cells passed in 301.035 seconds. The first bounded two-cell wave failed to remove the shared `godot/packtmp` file. | Record cache isolation in the [infrastructure guidance](../skills/testing/references/infrastructure.md). Keep the overlap experiment open under #451. |

The [WebRTC guide](../../docs/signalfish-webrtc.md) replaces the UDP-only
summary with both owned routes. Both pins retained the same deadline and
confirmed prefix and finished with an unqualified ICE verdict. The session
log preserves local commands and the two source-bound receipt digests.

The pinned configuration comparison printed `27 observations, 9 reviewed
pairs, Rust and Godot repeated` on each editor. Scoped archive-backed
coverage printed `9/9 supported identities` on both pins. The independent
release check still reported `incomplete semantic audit blocks release
coverage certification`.

Outcome is `findings-acted`.
