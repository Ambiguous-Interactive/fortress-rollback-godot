# Retrospective for configuration and browser lifetimes

The session started from `2834e110`. Main Gate and Devcontainer Verify
both succeeded, and the repository had no open PRs.

| Finding | Evidence | Action |
| --- | --- | --- |
| The browser exposes three different states during a route cut. | TCP TURN loss produced `disconnected` in both ICE APIs, followed by aggregate connection `failed`. UDP reached the same session deadline without a browser state transition. | Keep the observations separate in the [browser evidence rules](../skills/testing/references/browser-integration.md) and preserve the ICE failure gate. |
| Chromium's generated socket path can block a witness before gameplay. | The first launch stopped at `Socket path too long` for `SingletonSocket`. The same route ran with a short owned temporary root and wrote its logs under the scratch cache. | Keep the existing [infrastructure guidance](../skills/testing/references/infrastructure.md). |
| An acquisition error can be localized without explaining a separate stall. | Hosted run 46301717206 recorded HTTP 404 and `E404` before the wrapper phase. Both architectures installed the same OpenCode 2.4.3 on retry. | Retain #249 for a receipt from a natural 120-second timeout. |
| A long qualification launcher needs phase evidence before changing lane layout. | The 4.3 wide P2P launcher took 399.1 seconds. The verified ZIP places both main Godot pairs at 23:17:16 UTC and the omission-control Godot pair at 23:18:46 UTC. | #616 tracks per-phase timings and preserves the canonical result and omission control. |
| Fresh projects can collide during concurrent exports. | All six serial spectator admission cells passed in 301.035 seconds. The first bounded two-cell wave failed to remove the shared `godot/packtmp` file. | Record cache isolation in the [infrastructure guidance](../skills/testing/references/infrastructure.md). Keep the overlap experiment open under #451. |

The [WebRTC guide](../../docs/signalfish-webrtc.md) now records both owned
routes and replaces the previous UDP-only summary. Both pins retained the
same deadline and confirmed prefix. Neither route qualified the required
ICE failure event. The session log preserves exact local commands and
the two source-bound receipt digests.

Outcome is `findings-acted`.
