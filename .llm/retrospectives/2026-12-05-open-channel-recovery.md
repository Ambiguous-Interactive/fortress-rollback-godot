# Recover an open WebRTC channel

The receive watch moved open channels to relay after browser service paused.
The earlier coordinator excluded each silent channel instance from restoration.
The deterministic three-peer case confirmed the original history through
frame 20, but failed `direct promotion requires recovery on both directions`
and `only recovered routes resume actual direct gameplay`.

| Finding | Evidence | Action |
| --- | --- | --- |
| A send-ready channel can be silent in either direction. | The recovered real-peer case extends the original confirmed history. The one-way control accepts direct traffic in the available direction while both ends keep gameplay on relay. | Send a legacy quality report on direct only and require the matched reply on the same channel. Use the current relay path for ordinary gameplay until the switch. |
| A short proof lifetime can prevent a longer readiness grace from finishing. | At a 16,000 µs silence window, 20,000 µs grace, and reports generated every 12,000 µs, the first implementation stayed on relay at both ends. An interleaved relay report separates successive direct reports. | Track continuous readiness separately. Require fresh round-trip evidence when the relay queue drains and promotion is due. |
| An accepted reply can have waited in the adapter under receive pressure. | The [Godot 4.3 implementation](https://github.com/godotengine/godot/blob/4.3-stable/modules/webrtc/webrtc_multiplayer_peer.cpp#L315-L350) and [Godot 4.7.2 implementation](https://github.com/godotengine/godot/blob/4.7.2-stable/modules/webrtc/webrtc_multiplayer_peer.cpp#L314-L349) read from the current peer's channel objects. The pinned SDK removes the peer map entry before adding a replacement connection. | Record the channel ID with the packet before the adapter can retain it for retry. |

[RFC 7675](https://www.rfc-editor.org/rfc/rfc7675.html#section-4) uses a
matched response for consent freshness. The game needs evidence from the
unreliable data channel and its application receive path. Reusing ordinary
quality packets keeps the packet format compatible across versions.

The review considered a dedicated transport packet format. Using the
existing report and reply keeps the production decoder and destination
identity checks in the path. The report travels only on the candidate route
so the echo proves the outbound direction. Legacy peers accept repeated
echoes statelessly, so the relay copy cannot consume the direct proof.
The direct queue serves ordinary output first
and releases any unsent probe tail when the coordinator reclaims the queue.
The regression refuses one probe at each endpoint and verifies recovery
without a terminal transport error.

The browser witness records route changes as the game publishes them. It
orders the report and matching echo before the first observed promotion.
After the review found that missing rows could hide a relayed link, a
negative control removed one link's transition history while preserving
canonical gameplay. The old validator still counted 648 comparisons.
The current validator rejects the missing history.

The strengthened four-seat launcher printed `"passed": true`,
`"engines": ["4.3", "4.7.2"]` and `"runs": 2` with
`--online-wide-mixed-browser --wide-mixed-suspension-only`. Both resumed
rooms used their original channels for direct gameplay. The permanently
silent pair stayed on relay at both ends through the observation window.
The other links were direct at final confirmation. The two-pin receipt
SHA-256 is `9e069ef2c4d452b7b035ed1a13785c45e0d8514482cc21c29d8f90c7412ed027`.

The first local Gate also exposed a shared test fixture caller whose
startup tests used the original all-packet send count. Keeping that count
and adding a gameplay count preserves the existing startup assertions.

The first grouped qualification stopped before browser start on both
Godot pins. Its import log reported
`The member "Codec" already exists in parent class FortressSignalFishWebRTC`.
The raw WebRTC witness subclasses the adapter in
[`webrtc_drop_overlap.gd`](../../scripts/reference/browser/webrtc_drop_overlap.gd).
The playable example uses a different export project. A quality-specific
alias removed the collision and the raw `--label clean` command printed
`4.3 clean passed` and `4.7.2 clean passed`. This import belongs in the local
check when editing the base adapter's members.

The receipt now records the browser's page-local clock for the report,
reply and promotion publication. Exact-age controls reject stale replies
and stale promotion evidence. The browser clock measures physical events
and publication boundaries. The coordinator applies its own clock at
protocol acceptance.

## Prune ledger

Update the existing route-evidence entry in
[transport tooling](../knowledge/transport-tooling.md). Remove the completed
open-channel task from `PLAN.md`. Retain the closed-channel replacement and
ICE restart cases because they cover separate physical events.
