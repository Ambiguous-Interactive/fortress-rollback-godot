# Retrospective for relay capacity and certified cuts

Main Gate 46794857956 and Devcontainer Verify 46794857857 passed at
`6fc3ef97`. The authenticated open PR inventory was empty.

| Finding | Evidence | Action |
| --- | --- | --- |
| An idle readiness check can approve a route that lacks room for its next packet. | The old coordinator restored a link during the injected pressure at frame 6 of an exported Godot 4.3 room. Its unit test sent 0 where 1 was expected. | Check capacity for the largest accepted packet throughout the grace window. Identify the injected channel independently of relay membership and preserve the existing counter for actual buffer reads. [Networking transport skill](../skills/networking-transport/SKILL.md) |
| Two layers can enforce different socket limits. | With a 1,024-byte SDK cap and a 2,048-byte adapter cap, the unchanged player relay polled OK and released its head. The spectator host also released OFFER, ROW and END one byte beyond the live SDK ceiling. Exact-size controls cover legacy, negotiated broadcast and addressed player carriers. | Apply the smaller validated budget and retain the same queued bytes until space is available. [SignalFish relay guide](../../docs/signalfish-relay.md) |
| A certified cut can be ahead of simulation while still requiring complete original history. | The `certified_cut_requires_receipts` regression skipped two replay rows on both pins before repair. The repaired run accepts late input, preserves its earlier correction and reproduces the finalized state without a skipped row. [Regression case](../../tests/unit/test_replay_terminal_recovery.gd) | Validate contiguous receipt in `freeze_with_value` and keep the certified value for the disconnected tail. [Input queue](../../addons/fortress_rollback/core/input_queue.gd) |
| Matching input bytes can change status without rerunning the frame. | A callback that altered canonical state for a predicted sample diverged at replay checksum frame 2. Delivering the same bytes before prediction passed. | The integration guide now says to apply the same canonical update to byte-identical confirmed and predicted input. Finalized replay still preserves disconnection status. [Integration guide](../../docs/integration.md) |
| A status-only negative control can pass on unrelated playback failure. | The first validator would accept any final bytes other than the healthy state. The exact control verifies 41 changed rows, the first affected boundary at 8, and independent alternate states through boundary 48. | Verify the alternate history at every checkpoint, count only authenticated stream rows, and bind the silent seat's exact socket to explicit release. [Spectator qualification](../../docs/reference/spectator-relay-qualification.md#coordinated-peer-drop) |
| A locally ready seat can still owe another seat a receipt. | The host reached frame 7 with received and acknowledged frame 6 on both links, but confirmation stayed at 4 after the other seats switched to plain transport service. | Keep recovering and publishing receipt gossip until the all-ready handoff releases, with the same opening schedule and deadlines. [Browser seat](../../scripts/reference/spectator_browser_player.gd) |

The older integration wording encouraged branching canonical state on whether
identical input had been predicted. The replacement records when the statuses
can differ and how playback uses them. The transport skill replaces the generic
idle readiness instruction with a measurable per-destination rule.
The spectator guides now point to the open release issue and the exported
coordinated-drop case. The closed dependency issue remains historical evidence.
The exact export inventory test caught the new relay and certified-cut cases
missing from the manifest. Registering both preserved the check and pressure
attribution also has remote-identity negative controls. [Export case inventory](../../scripts/reference/ownership_probes.py)

`make gate` at `6bdf76d1` reported 23 harness files passing and 847 affected
Godot cases in each fresh run. `scripts/reference/signalfish_webrtc_probe.py`
reported `"passed": true` with six attributed mixed-route runs on Godot 4.3
and 4.7.2 after the browser review.

Physical slow-recipient congestion remains tracked in [#636](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/636).

Outcome is `findings-acted`.
