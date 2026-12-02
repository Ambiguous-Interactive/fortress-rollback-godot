# Retrospective for relay capacity and certified cuts

Main Gate 46794857956 and Devcontainer Verify 46794857857 passed at
`6fc3ef97`. The authenticated open PR inventory was empty.

| Finding | Evidence | Action |
| --- | --- | --- |
| An idle readiness check can approve a route that lacks room for its next packet. | The old coordinator restored a link during the injected pressure at frame 6 of an exported Godot 4.3 room. Its unit test sent 0 where 1 was expected. | Check capacity for the largest accepted packet throughout the grace window. Identify the injected channel independently of relay membership and preserve the existing counter for actual buffer reads. [Networking transport skill](../skills/networking-transport/SKILL.md) |
| Two layers can enforce different socket limits. | With a 1,024-byte SDK cap and a 2,048-byte adapter cap, the unchanged relay polled OK and released the head that should have stayed queued. Exact-size controls exercise the legacy, negotiated broadcast and addressed carriers. | Apply the smaller budget after the lifetime check and retain the same queued bytes until space is available. [SignalFish relay guide](../../docs/signalfish-relay.md) |
| A certified cut can be ahead of simulation while still requiring complete original history. | A cut with a missing remote row skipped two replay rows on both Godot pins. The repaired run accepts late input, preserves its earlier correction and reproduces the finalized state without a skipped row. | Validate the cut against contiguous queue receipt and keep the certified value for the disconnected tail. [Peer lifecycle contract](../../docs/peer-lifecycle.md) |
| Matching input bytes can change status without rerunning the frame. | A callback that altered canonical state for a predicted sample diverged at replay checksum frame 2. Delivering the same bytes before prediction passed. | The integration guide now says to apply the same canonical update to byte-identical confirmed and predicted input. Finalized replay still preserves disconnection status. [Integration guide](../../docs/integration.md) |
| A status-only negative control can pass on unrelated playback failure. | The first validator would accept any final bytes other than the healthy state. The exact control verifies 41 changed rows, the first affected boundary at 8, and independent alternate states through boundary 48. | Verify the alternate history at every checkpoint, count only authenticated stream rows, and bind the silent seat's exact socket to explicit release. [Spectator qualification](../../docs/reference/spectator-relay-qualification.md#coordinated-peer-drop) |

The older integration wording encouraged branching canonical state on whether
identical input had been predicted. The replacement records when the statuses
can differ and how playback uses them. The transport skill replaces the generic
idle readiness instruction with a measurable per-destination rule.
The spectator guides now point to the open release issue and the exported
coordinated-drop case. The closed dependency issue remains historical evidence.

Physical slow-recipient congestion remains tracked in [#636](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/636).

Outcome is `findings-acted`.
