# SignalFish membership seam

The optional seam freezes a 2–8 player UUID roster and configures the existing
`FortressPeerSession` handshake. It consumes pinned SDK v3 session plans through
`SignalFishClient.session_plan` and attaches `SFWebRTCMesh` through its public API.
The addon parses and runs when the SDK is absent. Install the SDK separately
only in applications that use SignalFish.

This membership seam does not implement byte delivery or automatic transport fallback.
The separate [binary relay adapter](signalfish-relay.md) supplies recipient envelopes
and bounded send/receive queues. The [WebRTC adapter](signalfish-webrtc.md) owns
direct packet delivery. The membership seam's `status().byte_delivery_implemented` is always
`false`. Applications still supply bytes, attributed senders, clocks and tokens,
and drain the peer's bounded outputs. The [fallback coordinator](signalfish-fallback.md)
owns automatic path selection. Do not treat `route == "mesh"` as a connected gameplay session.

## Freeze membership and configure a peer

Run this after the room baseline has established all participating player UUIDs,
before the first session plan. The roster contains one UUID per player slot.
Every participant must agree the same 16-byte rollback session ID and protocol
configuration through an application-controlled setup step. A room ID, plan
generation or reconnect token is not a rollback session ID.

The application supplies an owned eight-byte transport-incarnation ID for each
local connection lifetime. It must change for a new transport lifetime and stay
stable during the handshake.

The pinned server stamps v3 broadcast relay traffic with an epoch and sequence for each
sender and room. On reconnect, the server increments the last epoch with
saturation at `u32::MAX`. The SDK uses its internal `_player_epochs` map to
filter stale departure and reconnect events before it emits `player_left` or
`player_reconnected`. `PlayerInfo.raw` holds supplied roster metadata. An
accepted reconnect without metadata can update the map while that roster
metadata retains an earlier epoch. The public
`game_data_binary_received` signal supplies the sender, encoding and payload.
Per-packet attribution to a server epoch requires that epoch from the transport.
The current seam fences an accepted reconnect of a frozen member and requires a
new rollback session.
[Server broadcast relay envelope](https://github.com/Ambiguous-Interactive/signal-fish-server/blob/3cd1173f6f6ecb758c7f672f00fa65cac4cfa2b1/src/protocol/messages.rs#L854-L875),
[server reconnect epoch](https://github.com/Ambiguous-Interactive/signal-fish-server/blob/3cd1173f6f6ecb758c7f672f00fa65cac4cfa2b1/src/server/reconnection_service.rs#L1716-L1730),
[server repair notification](https://github.com/Ambiguous-Interactive/signal-fish-server/blob/3cd1173f6f6ecb758c7f672f00fa65cac4cfa2b1/src/server/reconnection_service.rs#L259-L265),
[SDK binary dispatch](https://github.com/Ambiguous-Interactive/signal-fish-client-godot/blob/a634bf7ee3c19fd81eb66eec56e089f963670d86/addons/signal_fish/signal_fish_client.gd#L936-L957),
[SDK lifecycle dispatch](https://github.com/Ambiguous-Interactive/signal-fish-client-godot/blob/a634bf7ee3c19fd81eb66eec56e089f963670d86/addons/signal_fish/signal_fish_client.gd#L1121-L1138),
[SDK reconnect metadata handling](https://github.com/Ambiguous-Interactive/signal-fish-client-godot/blob/a634bf7ee3c19fd81eb66eec56e089f963670d86/addons/signal_fish/signal_fish_client.gd#L1422-L1442).

The following code assumes installed SDK instances `client` and `mesh`, game
callbacks `game`, and already agreed `session_id` and `incarnation_id` byte arrays:

```gdscript
const Membership = preload("res://addons/fortress_rollback/transport/signalfish_membership.gd")
const Adapter = preload("res://addons/fortress_rollback/transport/signalfish_adapter.gd")
const Peer = preload("res://addons/fortress_rollback/core/peer_session.gd")
const Config = preload("res://addons/fortress_rollback/core/config.gd")
const Protocol = preload("res://addons/fortress_rollback/protocol/protocol_types.gd")
const Handshake = preload("res://addons/fortress_rollback/protocol/handshake_types.gd")
const Inputs = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")

var roster: PackedStringArray = PackedStringArray()
for player: RefCounted in client.get_players():
    roster.append(player.get("id"))
var profile: Protocol.Config = Protocol.Config.new()
profile.player_count = roster.size()
profile.input_width = 4
profile.neutral_input = PackedByteArray([0, 0, 0, 0])
var membership: Membership = Membership.new()
var code: Error = membership.configure(
    client.get_player_id(), roster, session_id, incarnation_id, profile
)
if code != OK:
    return code
var config: Config = Config.new()
config.player_count = roster.size()
config.input_width = 4
config.neutral_input = profile.neutral_input.duplicate()
config.sync_test = false
config.check_distance = 0
config.max_snapshot_bytes = 4096
config.storage_budget_bytes = 1048576
var peer: Peer = Peer.new()
var configured: int = membership.configure_peer(
    peer, config, game, Handshake.Options.new(), Inputs.Options.new()
)
if configured != 0:
    return ERR_INVALID_DATA
var adapter: Adapter = Adapter.new()
code = adapter.attach(client, mesh, membership)
```

The profile and the session config must agree on player count, input width, neutral bytes, delay,
prediction window and `queue_capacity`. Otherwise `configure_peer` refuses the peer. Set both when you
change a default.

Retain the adapter and membership alongside the peer. Keep SDK Nodes alive and
call `adapter.detach()` before freeing them. The adapter uses weak SDK references
and does not own the Nodes. Keep one consumer of mesh packet reads.

Call `peer.begin(now_us, tokens)` using a unique 16-byte token per remote peer,
in `peer.peer_ids()` order. Use the existing [peer-session API](peer-session.md)
for polling, stepping, outputs, events and lifecycle diagnostics. Simulation
remains gated by the real peer handshake until every remote agrees.

## Identity and ownership contract

UUIDs must be lowercase canonical hyphenated text. Membership sorts them
lexicographically once. Their positions become player slots; later roster or
plan order cannot renumber them. Multiple local slots per UUID and spectators
are outside this seam's current scope.

Core sender IDs are the first eight SHA-256 bytes of each full UUID. Godot mesh
IDs follow the pinned `SFWebRTCMesh.uuid_to_peer_id` FNV-1a mapping. Both mapping
spaces are checked independently for collisions before accepting membership.
A collision refuses setup rather than assigning an alternate ID.

The protocol configuration digest is the first eight SHA-256 bytes of:
`fortress-signalfish-membership-v1`, sorted fixed-width UUID text, and the existing
canonical `ProtocolCodec.encode_config` bytes. Full UUIDs are included, not just
compressed sender IDs. The peer's existing handshake compares the digest,
configuration and roster. The session ID is independently checked by its codec.
This is agreement and attribution validation, not cryptographic authentication.

Configuration, rosters, IDs and returned handshake messages own their bytes.
`configure_peer` derives local slots on a copied config and leaves the supplied
config unchanged. An accepted membership cannot be reconfigured.

`membership.receive(peer, bytes, attributed_uuid, now_us, next_token)` rejects
unknown or local UUIDs before passing the frozen core sender ID to the existing
peer decoder. `adapter.receive_mesh` resolves the SDK-attributed Godot numeric
ID; `adapter.receive_relay` accepts the SDK-attributed full UUID. The peer decoder
then validates sender, session and connection identity. The binary relay adapter supplies a validated recipient envelope body.

## Plans and restart fences

Generations are opaque UUIDs. The latest SDK event replaces the prior plan;
there is no numeric or lexicographic generation ordering. Server `initiate`
flags are preserved and consumed by the SDK mesh, never recalculated locally.
`status()` returns an owned snapshot with these routes:

| Route | Meaning |
| --- | --- |
| `awaiting_plan` | Attached; no accepted v3 plan |
| `mesh` | Complete frozen roster under mesh + WebRTC |
| `relay` | Server-selected relay topology and transport |
| `relay_required` | Unsupported topology/transport with explicit relay fallback |
| `blocked` | Invalid plan, unknown member, duplicate member or unsupported fallback |
| `restart_required` | Transport/membership lifetime ended, or mesh restoration needs a new session |
| `unconfigured` | Detached |

The adapter detaches the mesh before an unsupported plan can open connections.
A host/direct plan with relay fallback selects `relay_required`; it never
approximates host topology as rollback mesh. Supported mesh plans require every
remote frozen member exactly once. Relay plans may have no peers.
The additive `NewPeer` signal is fenced before the mesh listener runs. Only a
remote UUID and offerer role already authorized by the accepted mesh plan may
reach the SDK. Unknown UUIDs, local UUIDs, conflicting roles, and directives
without an active mesh plan latch `restart_required`, including UUIDs that
collide with a frozen member's Godot peer ID.

An adapter attached with `follow_replans` keeps the SDK subscribed to real relay
plans. The SDK clears its direct links on relay and can consume a later mesh plan.
The adapter remembers up to 64 distinct generations and accepts an exact repeat
of the current authority without a rebind. A reused generation with different
authority or a 65th generation requires a new room.
The [fallback coordinator](signalfish-fallback.md#live-routing-plan-changes)
can keep a match running across this change. An adapter using the default options
detaches on relay and requires a fresh session for restoration. Unsupported
topologies still detach the mesh before the SDK can open connections.
Room baseline replacement, joins, departures, room exit, disconnect, connection
failure and reconnect latch `restart_required`. A late plan cannot clear this
fence. Stop the old peer and create a new session; reconnect alone is no proof
that rollback history or membership remains recoverable.

### Room departure and process death end the session

The frozen roster is the membership lifetime. A live room-roster change is not
an endpoint-silence drop: when the server announces a departure
(`player_left`), a voluntary exit (`room_left`), a join, a reconnect or a
connection failure, the seam latches `restart_required`, detaches the SDK mesh
and refuses every later plan and byte. A killed browser process reaches the
same fence once the server announces its departure: the `peer-drop-process`
witness closes the departing page's browser context and reads its identity in
the Node harness before the close, verifying that the page is still holding a
healthy, authenticated room connection; the departed page cannot publish a row
afterwards. A killed OS process is expected to reach the same server path when
its socket closes, but the witness closes the context and does not separately
kill the process. The application must stop the peer and create a new session.
`disconnect_behavior = CONTINUE` in the rollback core is authorized only by
endpoint silence while every frozen member is still a room member; a room
event that reaches the seam always fences, even if a coordinated drop already
committed. A committed freeze keeps its certified history, but the changed
membership still ends the match: `peer-drop-room-after-drop` commits the drop,
runs the full canonical continuation, then leaves the room and records the
certified value, the canonical history and the terminal fence together.
`peer-drop-room-before-drop` delivers the room event while the barrier is
pending and keeps the pre-drop canonical history unchanged; it parks the
barrier after its pending event so the pre-commit ordering is deterministic,
and does not claim a live commit race.

The slot mapping never moves. The departed UUID remains at its original slot
in the frozen roster and is absent from the live room roster. The fence leaves
that slot unused; any later joiner requires a new session. A player that
reconnects or rejoins needs a new session ID and a new frozen roster; the old
session's `restart_required` fence is final and a reconnected identity cannot
revive it. `player_joined` and `player_reconnected` latch the same fence, so a
new occupant cannot enter the old agreement under a reused slot.

The exported `peer-drop-room` label proves the fence end to end: three pages
play seven inputs in a real room, one leaves the room, both survivors observe
`player_left`, latch `restart_required`, keep the frozen roster and slot,
publish no drop and submit no further input. The
`peer-drop-room-continue` control deliberately advances a survivor after the
fence and fails with `peer_drop_room_continued`, so the no-continuation check
is live rather than assumed. `peer-drop-process` closes the departing page's
context instead of calling `leave_room` and proves the same fence plus the
bounded server-notice window; `peer-drop-process-missing` withholds the event
and proves both survivor fence waits fail. `peer-drop-room-after-drop` and
`peer-drop-room-before-drop` prove the drop-then-room and room-then-drop
orderings.

Synchronous SDK callbacks cannot replace an ended lifetime while attach, plan
conversion or mesh teardown returns. Teardown marks the mesh released before calling
the SDK, and refuses nested plan acceptance or replacement attach until it returns.
Setup observes lifecycle and remote-incarnation changes before reading SDK identities.
Getter-triggered detach stops attachment before listeners or a mesh can be published again.
Live identity checks preserve that same lifetime across SDK getter callbacks.
The pinned SDK also consumes plans and peer directives synchronously. Emitting either from an identity getter
or another plan conversion stops the old mesh and requires a fresh session. Keep custom SDK accessors stable and free of these notifications;
the adapter does not replay deferred SDK notifications.
An initial plan emitted during attach remains accepted. An opted-in room
consumes later plans through the original SDK signal and preserves the same
membership checks.

## Evidence and pinned sources

Unit tests cover independent digest bytes, roster order and ownership,
real `FortressPeerSession` startup, configuration/roster mismatch, known SDK
numeric-ID collision, unknown senders, old session bytes and plan/lifecycle
fences. Digest, collision and lifecycle mutants fail their intended assertions.
Both pinned engine versions run the suite with deterministic repeats.

The installed-SDK witness uses its actual decoder, public transport injection,
mesh attach and binary APIs. It is separate from complete browser or server
integration; it does not establish real WebRTC availability or relay latency.

- [Pinned client public APIs](https://github.com/Ambiguous-Interactive/signal-fish-client-godot/blob/a634bf7ee3c19fd81eb66eec56e089f963670d86/addons/signal_fish/signal_fish_client.gd)
- [Pinned mesh identity and plan handling](https://github.com/Ambiguous-Interactive/signal-fish-client-godot/blob/a634bf7ee3c19fd81eb66eec56e089f963670d86/addons/signal_fish/webrtc/sf_webrtc_mesh.gd)
- [Pinned v3 plan and offerer fields](https://github.com/Ambiguous-Interactive/signal-fish-client-godot/blob/a634bf7ee3c19fd81eb66eec56e089f963670d86/addons/signal_fish/protocol/sf_session_types.gd)
