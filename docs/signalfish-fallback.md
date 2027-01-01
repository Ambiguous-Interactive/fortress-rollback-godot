# SignalFish direct and relay fallback

`FortressSignalFishFallback` keeps one `FortressPeerSession` while individual
links switch between [WebRTC](signalfish-webrtc.md) and [binary relay](signalfish-relay.md).
Player slots, protocol identity, input history and confirmed frames remain owned
by that session. Incoming packets from both paths reach its existing decoder;
protocol duplicate handling applies to overlapping delivery.

In the GDScript online example, an accepted direct send starts a receive
watch for that peer. The silence window is 600 ms in two-seat meshes, 1.2
seconds in three- and four-seat meshes, and 6 seconds above four seats, with
peer disconnect deadlines of two, four and sixteen seconds. The large-room
watch follows the measured hosted cadence: an eight-page room confirmed at
1.5-1.7 frames/s on 2026-12-09 and its longest direct gap was 1.35 s; a later
eight-page role room measured 2.845 s on an unaffected link. The reciprocal
half is half the full window, so the 6 s watch puts the half at 3 s, above both
gaps, and the 16 s expiry leaves 4 s for relay handoff after two windows. The
additional time lets wider rooms
ride out bursts of service delay and still complete relay handoff before
expiry. The shipped lobby follows transport plans for every mesh room, so its
direct rooms take the seat tier; a direct `Match` caller that leaves
`follow_transport_plans` false keeps the base watch. The affected pair can
continue over relay even if the browser reports open channels. A new channel or
accepted plan can restore direct service after the readiness grace and relay
drain. Other links remain direct.
Once a link has delivered direct packets, newer accepted relay traffic reduces
the wait for reciprocal fallback to half a silence window. A due input retry
waits while the coordinator checks for newly arrived direct traffic.
The watch only counts observable silence. When the direct endpoint retains an
inbound packet at the head of its receive path, the adapter stops reading the
socket, so that interval and the poll that clears it prove nothing about the
peers: the watch restarts instead of selecting relay. Ordinary send pressure on
one link never suppresses another link's fallback. Otherwise one stalled local
endpoint would move every watched link to relay at once, even though the direct
routes are delivering.

For acceptance evidence, the shipped wide-mesh verifier reads two route lists.
`relay_peers` is the peers on relay at that instant; `relay_peers_seen` is every
peer that reached relay up to that sample, and it only grows. The baseline
sample is compared against the cumulative list, so a role room whose fault
target fell back during warmup and restored before the sample cannot be reported
as fault-free. A room accepted as fault-free by this rule records no relay
transition at all.

That baseline rule is deliberately strict. The cumulative list also records
`plan_revision` activations: when an accepted plan changes the lifetime revision,
the local fallback moves every remote peer that is not already on relay to it. A
room that took such a transition during warmup and restored to direct keeps it
in `relay_peers_seen`, so the baseline check rejects it.

[#727](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/727)
decided that exclusion: a room which needs a `plan_revision` during the fault-free
window is not accepted as fault-free, even though no channel failed. The trigger
is captured only by the eight-seat mixed-browser route trace; the generic receipt
cannot distinguish a plan revision from a fault. Qualifying the transition would
therefore need a new receipt field and a narrower rule, while the release claim
is stronger without it: a supported fault-free room needs no relay transition at
all. The archive replay recorded in
[#727](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/727)
found no accepted room with this shape; the rooms that recorded one already
failed the baseline.

The capture belongs to one room. A new room connection resets
`relay_peers_seen` and the sampled queue peaks, so a page reused for a second
room starts with an empty baseline. The browser witness plays a relay room,
leaves, joins a second room on the same pages, and checks its lobby baseline:
both relay lists, the direct-channel map and all queue peaks must be empty. The
witness anchors the two rooms with per-page tokens. A later playing sample must
show the mesh route, direct links and a confirmed frontier.

A baseline rejection names the phase, roster slot and peer slots only; it does
not name the activation trigger. The ordered trace that carries the trigger is
recorded only for eight-seat mixed-browser rooms, so a non-mixed or four-seat
run cannot show it. When the trigger was not captured, re-run the room on the
instrumented eight-seat mixed profile before deciding, or record the room as
unqualified.

## Setup and service

Configure direct and relay adapters with the same membership, plan adapter and
peer session. Configure the relay before direct delivery fails. Raw MessagePack
negotiation and server relay support are required even under a mesh plan.
The SDK's binary relay API supports sending while a mesh plan is active.
Install both WebRTC factories from [the direct guide](signalfish-webrtc.md)
before the first plan. The multiplayer peer factory tolerates automatic engine
removal after physical channel failure during later SDK teardown.

```gdscript
const Fallback = preload("res://addons/fortress_rollback/transport/signalfish_fallback.gd")
var fallback: Fallback = Fallback.new()
var options: Fallback.Options = Fallback.Options.new()
options.fallback_after_us = 1000000
options.restore_after_us = 1000000
var code: int = fallback.configure(direct, relay, membership, adapter, peer, options)
if code != Fallback.Code.OK:
    stop_transport(code)
```

The coordinator exclusively owns both adapters' outgoing queues and `poll`
calls. Continue the SDK's ordinary signaling poll separately. Keep SDK objects,
configuration and protocol information alive. Use one shared handshake token
factory that supplies distinct 16-byte tokens across both receive paths.
Continue peer polling and game advancement through the [peer session API](peer-session.md).
The coordinator routes bytes; it does not advance simulation or run protocol retries.

Set `options.direct_silence_us` on both ends to use the receive watch in
another match. The default of zero disables it. Choose a threshold above
the protocol's routine packet interval with room for two silence windows
and relay progress before disconnect. Pass the same options to
`configure_replanning_with_options()` when following routing plans.

Enable `options.probe_silent_channels` at both ends to recover a channel that
stayed open through a pause. This requires a GDScript peer session with periodic
quality reports. Allow time for a report and its reply within the receive
silence window. The online GDScript example enables these probes.

Use the [bounded caller loop](signalfish-relay.md#preserve-output-ownership-during-pressure)
with `fallback.enqueue_batch()` and `fallback.poll()`. Keep the refused head
and its suffix at the caller while polling the coordinator.

`enqueue_batch` validates the entire batch before copying it. The accepted packet
limit is the smaller of the direct and relay limits. Refusal leaves all caller
bytes owned by the caller. Unsent direct packets return to coordinator ownership
with their original frozen destination and exact payload bytes.
Split batches that exceed the empty queue's packet or byte capacity if each
packet fits on its own. Retry a batch that returns `BACKPRESSURE` after servicing
current output.
`FortressSignalFishRelayTypes.reason_text()` renders any transport code as short
plain text for user-facing labels, keeping unknown codes numeric.

## Use a different rollback backend

The direct, relay and fallback adapters use `configure_packet_receiver()` for
callback-based delivery. Supply the same `Callable` to all three adapters when
combining routes. A room that starts with a relay plan can use the relay
adapter directly.

The callback receives an authenticated sender UUID and a copy of the packet
bytes. It returns a code from `FortressInputEndpointTypes.Code`.

- `OK` consumes the packet.
- `BACKPRESSURE` retains the exact packet for retry.
- `WRONG_SOURCE` or `WRONG_CONNECTION` discards the packet and counts it as rejected.
- Other results latch `PEER_FAILURE`.

The callback owns backend-specific validation and must return a terminal code
when the backend stops. With callback-based receiving, poll can omit the
handshake token factory. Outgoing batches still use `FortressPeerSession.Packet`
values, with the destination set to `membership.identity(destination_uuid)`.

## Idle routes and bounded service batches

`poll()` returns the traffic it moved. `activity` counts the transport items it
took off the wire, refused ones included: a packet the transport consumed and
then refused is still traffic, and valid work can sit behind it. `sent` counts
published packets. `idle()` is true when the composed routes took nothing off
the wire, sent nothing and hold no queued work.

A caller can therefore service in a bounded batch and stop as soon as the route
is idle, instead of spending a whole frame budget on repeated polls:

```gdscript
for _round: int in 8:
    if not _poll_protocol(now_us):
        break
    if not _service_transport(now_us):
        break
    if retained.is_empty() and fallback.idle():
        break
```

A busy route keeps the whole batch, so a slow or refused route still drains its
queue. The caller's own retained batch counts as queued work: a refused batch
keeps the batch alive until the transport accepts it.

## Routing and limits

Routing runs on outgoing work with nonnegative, monotonic injected microseconds.
An unavailable channel, socket pressure or a refused direct send starts that
peer's grace period. At its deadline, relay takes that peer's retained output.
Healthy peers continue through direct channels during the same poll.
Relay socket pressure retains its accepted FIFO and does not drop packets.
Successful direct publication resets that peer's failure timer, including when
the send-work limit retains a healthy tail. A refused send arms only its actual
destination; inbound pressure and untried send-budget tails do not arm timers.
Every fixed-roster peer also starts a receive-silence clock when the direct
route is configured, not only when it has queued output, so a page with no
pending send still detects a paused peer and falls back on the same window.

The direct channel must have buffer space for the coordinator's largest
accepted packet at every poll during `restore_after_us`, including polls with
no queued output. Restoration waits for the destination's accepted relay output
to drain before sending new work directly. A backlog for another destination
can remain in the relay FIFO. In-flight network packets may still overlap.
Both timers accept zero through 60 seconds and remain valid near `INT64_MAX`.
A backward clock is refused before servicing queues.

After receive silence, an original channel needs a matching quality reply
before it can carry gameplay again. The confirming report and reply must
both pass through that channel. Ordinary reports continue over relay.
Freshness anchors at the probe dispatch. Godot's multiplayer transport
exposes no per-packet arrival timestamp, and a received packet can remain
hidden from polling across a later drained poll, so no later time is a safe
receipt lower bound. A proof whose round trip and readiness no longer fit
inside one silence window from dispatch waits for the next direct probe
instead of promoting. Optional controls use the remaining direct send
budget and expire if they cannot send.
The channel must also pass the readiness grace and have a fresh proof when the
destination's relay backlog drains. A one-way outage therefore keeps the
affected pair on relay.

| Option | Default | Bound |
| --- | --- | --- |
| `fallback_after_us` | 1,000,000 | 0–60,000,000 |
| `restore_after_us` | 1,000,000 | 0–60,000,000 |
| `direct_silence_us` | 0 (disabled) | 0–60,000,000 |
| `probe_silent_channels` | `false` | Legacy peer sessions only |
| `max_pending_packets` | 128 | 1–4096 |
| `max_pending_bytes` | 1,048,576 | At least the accepted packet limit; at most 16 MiB |
| `max_routes_per_poll` | 8 | 1–`max_pending_packets` |

Coordinator queue limits supplement the adapters' independent queue, receive,
send-work and socket limits. `status()` exposes each queue separately and lists
`relay_peers`. Size the peer outbox and coordinator queue so a drained batch fits;
retaining an oversized batch cannot create capacity. Per-peer FIFO order is
preserved; ready peers can pass another peer's blocked output.

An accepted relay plan immediately moves new output to relay. The default
coordinator fences replacement mesh authority. Applications using
`configure_replanning` can bind a direct adapter to a fresh validated generation.
A replanning relay can use private delivery when the active plan covers all
frozen recipients. Missing recipient authority uses broadcast. A relay bound
to fixed addressed authority requires the fixed-plan coordinator.
Changes to the room, membership or incarnation and SDK reconnect still require a
fresh rollback lifetime.
While the direct receive socket is blocked, relay receipts from a peer are
measured from the first receipt after the watch lost the direct route, not from
the latest receipt. Continuous relay traffic otherwise keeps the return clock
fresh and the paused page never activates its own relay route.

A page that receives relay gameplay for a peer also arms the return route for
that peer while direct packets still arrive. Direct restoration waits for the
peer's relay output to be quiet for one silence window, or for the route to
have been active for three windows. The route then holds for four more windows
after promotion, so a peer that is still draining relay cannot toggle it back
on. Actual direct silence still overrides the hold.

A receive overflow, peer failure or terminal direct SDK error is terminal.
Configuration rejects an already failed direct adapter, even if its unsent queue was reclaimed.
A refused direct send (`ERR_BUSY`) remains retryable; other direct socket errors preserve their original failure and fence relay publication. An invalid direct transport
lifetime under an unchanged mesh plan is also terminal; it cannot authorize
relay fallback. An accepted relay plan explicitly permits direct teardown. During callbacks, detach fails
closed and releases retained queues and observers when the active poll returns.
Call `fallback.detach()`, then detach direct and relay, then the plan adapter.

## Live routing plan changes

The **GDScript / mesh** online room follows validated relay and mesh plans on
its original signaling socket. It keeps the same rollback peer and relay queues.
When the SDK applies a new plan, the coordinator discards receive work from the
old direct binding and preserves its unsent output. Relay carries new inputs
until the replacement direct link is ready and that destination's relay queue
has drained. A mesh plan with no multiplayer peer can start on relay after
the direct grace. An explicit relay fallback plan with a non-WebRTC transport
can also yield to a later validated mesh plan. Older generations and
membership changes keep their restart fence.

Run the [online browser launcher](online-example.md#verification)
with `--online-replans` in place of `--online-example`. It feeds controlled relay
plans to the original WebSocket around the pinned server's actual mesh plan.
Both peers confirm original inputs over relay while mesh signaling is held.
They then receive original inputs over fresh WebRTC channels and resume relay
after the SDK closes those channels. The receipt checks fresh confirmations
beyond the last frontier sampled before retirement. Each stage uses the
original signaling and rollback lifetimes and verifies the retired receive
callback and final socket closure. The pinned server keeps its finalized
topology throughout the test.

## Evidence and remaining work

Deterministic injected tests use actual three-player peer sessions and production
adapters. They exercise a failed link alongside healthy direct links, two-path
overlap, prediction repair, restoration and canonical game-state equality.
Unit cases cover exact grace deadlines, send refusal, owned FIFO retry, bounded
queues, clock exhaustion, accepted relay plans, callback teardown and lifetime fences.

The exported Chromium witness also runs the coordinator over actual WebRTC and
raw MessagePack relay sockets on both pinned engines with 2, 4 and 8 peers.
It leaves one byte of reported send-buffer headroom on one outgoing data
channel during frames 4–15 and fails if it restores that route in this interval.
Other links keep direct service; the pressured link uses relay, then returns
to the same direct channel. This models channel pressure without closing ICE.

The witness compares 38 corrected canonical prefixes per peer against original
inputs, requires actual rollback loads and monotonic frame/confirmation histories,
and checks physical direct sends after restoration. One captured input packet
must appear in its original direct send/receipt and subsequent addressed relay
receipt. All channels and peer connections close at teardown.

Both default 8-send/8-receive and selected 32-send/32-receive work budgets use
eight routes per coordinator poll. Refused batches remain caller-owned.
Owned queues and observed socket buffers are bounded separately. Disabling
fallback must stall within the pressure interval and fail the gameplay watchdog.
The existing snapshot-corruption and incompatible-channel controls still run.

Run the full witness with the pinned server built as described in
[the WebRTC guide](signalfish-webrtc.md):

```sh
SERVER_SOURCE=".cache/reference/$(python3 -c 'import json; print(json.load(open("docs/reference/pins.json"))["sources"]["server"]["root"])')"
python3 scripts/reference/signalfish_webrtc_probe.py \
  --server .cache/reference/results/signalfish-server-build/target/debug/signal-fish-server \
  --server-source "$SERVER_SOURCE" \
  --build-receipt .cache/reference/results/signalfish-server-build/build-receipt.json \
  --output .cache/reference/results/signalfish-webrtc
```

The physical-outage rooms close the selected destination's actual unreliable
channel at source frame four. With SDK pair recovery disabled, both ends stay on
relay through final confirmation. With recovery enabled, both ends receive
addressed original game inputs over relay while the old channel is closed.
They then exchange original game inputs on a new reciprocal direct channel
with fresh ICE credentials. Healthy links keep their original direct channels.
The generation, frozen roster, rollback identity and confirmed history persist
through the switch. Run the two cases with `--label mixed-close --label mixed-restore`.
The GDScript example gives a three- or four-seat replacement attempt eight
seconds and a room above four seats thirty seconds; three large-room attempts
cover the 42 s replacement-signaling hold measured in the 2026-12-09 hosted
4.3 eight-page role room while relay keeps the pair playing.
The wide-mesh browser witness waits three full large-room attempts, their
500 ms retry gaps and the one-second direct restore grace (92.5 s) after
releasing held signaling. An earlier attempt can expire while the witness
still holds replacement signals, so the shorter 30 s wait expired on the 4.3
Chromium role room in Nightly 51499928931 while fallback still listed slot 6.
Four-seat rooms retain the 30 s post-release wait.
A slow replacement can keep the room on relay past 256 frames. The observer
keeps original input history through 8,192 frames, every canonical boundary
through frame 255 and a checkpoint every 16 frames after that. Receipts publish
the effective snapshot ceiling, including pending rollbacks, and the validator
checks those long-room checkpoints, stage histories and input bytes instead of
failing at the dense window.

The playable Chromium mesh also drops one direction at the receive callback
while the original channel stays open. A private relay carrier supplies the
missing original input. Both peers stay on relay until the SDK installs fresh
channels. The other pairs carry fresh direct inputs throughout. Run this case
with `--online-example` or `--online-wide-mesh` on both Godot pins.
[Physical TURN loss](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/656)
tracks the selected-route test in the playable match.

The four-seat mixed-browser test pauses one Chromium page while the original
channels stay open. It checks canonical gameplay on relay and again after
direct traffic resumes. Its one-way control keeps the affected pair on relay.
Run the three matched rooms with `--online-wide-mixed-browser` and
`--wide-mixed-suspension-only` on both Godot pins.

The `mixed`, `mixed-default`, `mixed-close` and `mixed-restore` rooms also export each endpoint's
40-frame recording. Final receipt service uses recovery without submitting another
local input or advancing gameplay. The witness captures the final boundary, decodes
each endpoint's own bytes and replays all original confirmed inputs and statuses.
An independent byte parser compares every row, input digest, state checksum and
terminal checksum with the declared original game. Native engine identity binds
recording metadata to the verified engine, separately from its CLI version text.
The receipt retains the exported bytes and decoded playback result.

The [257-frame recording witness](oracle-replay.md#exported-mixed-path-recordings)
also checks input-ring reuse, injected send refusal and a bounded hold on the
server-to-browser TCP stream. The source recovery witness exercises the pinned
upstream recording API separately.

Godot 4.3 and 4.7.2 reject another offer on a connected built-in WebRTC peer.
The pinned SignalFish SDK also retires the connection during pair recovery.
A stock Chromium export can restart ICE on a browser connection it created
through `JavaScriptBridge`. A loopback probe changed both peers' ICE credentials
and exchanged new bytes on the original channels. Supporting this in a match
requires a transport that owns the original pair and a signaling path that keeps
that pair through restart. [SignalFish SDK negotiation](https://github.com/Ambiguous-Interactive/signal-fish-client-godot/issues/594)

The [native relay witness](native-backend-migration.md) covers a physically
slow recipient in a four-player Chromium relay room on both Godot pins.
Mixed-route congestion, browser lifecycle qualification and
[in-place ICE restart](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/638) remain
[S4 follow-up work](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/38)
and [live recovery acceptance](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/75).
Firefox, WebKit, mixed browsers and sustained release workloads remain in S5.
