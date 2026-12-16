# Input and ACK exchange

`FortressInputEndpoint` composes the real byte codec and peer handshake. Each
endpoint represents one remote roster identity, including every slot owned by
that identity. A session with more peers creates one endpoint per remote identity.
This layer retains inputs and exchanges cumulative ACKs; the P2P façade owns
simulation correction and global confirmation.

## API

Preload `protocol/input_endpoint.gd`, `input_endpoint_types.gd`,
`handshake_types.gd` and `protocol_types.gd` from the addon directory.

| Operation | Contract |
| --- | --- |
| `configure(local, remote_sender, handshake_options, options, accept_input, lifecycle_options = null)` | One-shot configuration; optional lifecycle controls. |
| `begin(now_us, token)` | Start the composed handshake. |
| `poll(now_us, next_token = null, statuses = [], status_nudge = false)` | Drive synchronization or strict running retry; optional full roster statuses and boolean idle-carrier policy. |
| `receive(packet, attributed_sender, now_us, next_token = null)` | Decode and validate the actual packet before retaining new inputs. |
| `submit(frame, data, statuses, now_us)` | Retain one complete local frame and send the oldest pending prefix. |
| `submit_frames(start_frame, inputs, statuses, now_us, sampled_through)` | Retain a run of consecutive frames and send them in one input packet, as a delay gap fill is flushed once. |
| `can_submit_frames(start_frame, count)` | Answer whether the endpoint can take that batch now, without changing any state. The checks mirror the submission path. |
| `status()` | Owned observations, including handshake, history, slot ownership and ACK floors. |
| `drain_outbox/events/transitions()` | Drain owned packets, events or transition observations. |

`now_us` is an injected nonnegative, nondecreasing integer. There is no internal
clock, RNG or transport. The handshake guide defines token supply and source
binding. Gameplay packets require a running handshake and the negotiated session,
sender and connection identity, plus the independently attributed transport source.

`data` packs one input-width record per locally owned slot, in ascending roster
order. Incoming packets must name exactly every slot owned by the remote identity,
in the same order. Multiple local handles and multiple remote handles are supported.
Other identities may exist in the roster; they belong to separate endpoints.

The first submitted or retained frame must be zero or the agreed input delay.
Later frames must be contiguous. The delayed start lets the session engine supply
its bounded startup neutral inputs. Other gaps are dropped and answered with the
current retained ACK; they never skip a missing frame or consume a piggyback ACK.

## Retention and recovery

The sink callable receives `(frame, packed_remote_slot_data)` and returns integer
zero only after the session engine has retained that complete frame. The caller
must keep its callback owner alive. Every frame in the packet is validated before
any callback: ownership, shape, retained-history conflicts and publication capacity
cannot partially mutate the session. The callback receives owned bytes.

A refusal, invalid return or freed callback terminates the endpoint with
`INPUT_FAILED` and an `input_failed` event carrying the failing frame. An earlier
accepted prefix remains visible, but the endpoint publishes no ACK for that packet
and never consumes its piggyback ACK. It cannot resume afterward. Callback reentry
returns `BUSY`; drains inside a callback return empty without clearing queues.
Status remains available.

Cumulative ACKs remove retained local frames **through and including** the ACK
frame. Stale ACKs, ACKs beyond the highest transmitted frame and ACKs with no
retained frame to release have no effect. Local submission preserves every older
unacknowledged input; an equal retained duplicate is idempotent and a differing
one returns `CONFLICT`. An acknowledged old sample cannot be resubmitted.

Each send takes the oldest consecutive pending prefix that fits both the frame
batch cap and packet byte cap. The byte cap is the smaller of the local and the remote's advertised `max_packet_bytes`. It piggybacks the actual retained remote ACK floor.
Only receiving new input refreshes the running input-progress clock. Duplicate
inputs, standalone ACKs and fresh local sends cannot postpone retransmission.
`poll` retries strictly after the configured interval, then resets that retry
clock even if there is no pending output.

`status_nudge = true` enables an input-idle status carrier after every pending
input has been acknowledged. It repeats exactly one owned last-acknowledged frame,
with current full-roster statuses and the actual received ACK floor. Both the
last real input send and last nudge must be strictly older than the keepalive
interval (default 200000 microseconds; explicit lifecycle options select it even
when controls are disabled). ACKs, duplicate input and lifecycle packets cannot
reset those clocks. A capacity refusal preserves the carrier, gossip and clocks;
the caller can drain outputs and retry at the same time. The session enables this
policy automatically only for an exhausted window held below actual receipts by
stale remote gossip. Standalone endpoints default to no idle carrier.
When a carrier replaces an otherwise empty retry, one `status_nudge` transition
records the service. A retained-input packet has priority at the outbox minimum;
overdue quality traffic waits for space without consuming its timer or token.
Interruption and timeout decisions still run during that deferral.

Recent received actual bytes are bounded and immutable. A conflicting retained
frame rejects the whole packet. Older pruned frames are ignored and cumulatively
re-ACKed, repairing a lost ACK without overwriting confirmed session data.
Full-roster status `last_frame` values merge monotonically. `peer_statuses`
contains only received peer observations; the separate `connect_statuses` cache
contains local status supplied to `submit`/`poll` and feeds outgoing packets.
Local status must never stand in for evidence of a remote peer retaining input.
Disconnect flags and nonzero epochs return `UNSUPPORTED_KIND`: disconnect
convergence and epoch changes remain separate roadmap work. An explicit lifecycle options
argument enables [quality, liveness, checksum and goodbye controls](peer-lifecycle.md).
Omitting it preserves the standalone input-only API; the peer façade enables it
by default.

## Wire byte shape

The input packet body concatenates fixed-width rows: one `limits.input_width`
record per remote slot for each frame. The `INPUT` body declares the start frame,
nullable ACK, frame count, ascending remote slot list, one status per roster slot,
byte count and data. `protocol_codec.gd::_read_input` accepts only
`byte_count == frame_count * players.size() * limits.input_width`,
1..`limits.player_count` named players, 1..`limits.max_input_frames` frames and
exactly `limits.player_count` statuses. `protocol_validation.gd::body_size` for
`INPUT` rechecks the aggregate length, strictly increasing in-range players, the
start-frame overflow bound and the nullable ACK. A malformed shape is
`INVALID_MESSAGE` at encode and `INVALID_PACKET` at decode; neither path writes a
packet or retains bytes.

`input_endpoint.gd::_receive_frames` then requires `message.players` to equal the
remote endpoint's exact roster, slices frame `i` from
`data[i * remote_slots * input_width .. (i + 1) * remote_slots * input_width]`,
checks every row for retained-history conflicts before calling the sink, and stages
only contiguous new frames. Validation, roster, conflict and capacity refusals are
all-or-nothing per packet and leave the prior rows and ACK floor unchanged. A sink
callback refusal partway through a batch retains the already accepted prefix,
publishes no ACK, consumes no piggyback ACK and terminates the endpoint, matching the
`_retention` case and `input_endpoint.gd:533-548`.

This maps to the pinned
[`InputBytes`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/input_bytes.rs)
type, whose `bytes` field concatenates one serialized `Config::Input` per present
player in ascending `PlayerHandle` order and whose exact decode is all-or-nothing.
The local fixed-width rows are a reviewed divergence from equal-width serialized
records plus separate packet-level delta/RLE compression: the aggregate length
must match exactly instead of
checking each decoded slice for trailing bytes, frame metadata comes from
`start_frame + index` instead of `InputBytes.frame`; both implementations reject a
zero-player input (the pinned conversion returns `ZeroPlayers` for its explicit
count, while the local decoder rejects an empty packet player list; the local
minimum roster of two is a separate bound); and no partial-result API exists. See the
[inventory scope](reference/INVENTORY.md#scoped-input-frame-byte-shape-audit) and
the [`input_batch_shape` case](../tests/unit/test_input_endpoint.gd).

## Bounds and evidence

Input options bound pending and received history (1–4096 frames each), packet
batches (1–128 frames sent; received batches may always hold up to 128) and each publication queue (1–4096 entries). Configuration
checks cardinalities before allocating lookup state and rejects history geometry
above the configured retained-byte budget, capped at 16 MiB. Geometry includes
one extra locally packed frame for the last acknowledged input:
`(max_pending_frames + 1) * local_width + max_received_frames * remote_width`.
Existing callers with an exact history-only budget must include this extra frame. The handshake options
own packet size and independent handshake queue capacities. Input publication
queues have their own caps; callers drain all outputs between service iterations.
At least one complete input frame in either direction must fit the packet cap.
Capacity rejection preserves state, timestamps, ACKs and retained bytes and occurs
before calling the sink. Received history is pruned only after actual retention.

`tests/unit/test_input_endpoint.gd` drives production bytes through loss, gap
recovery, inclusive/future/stale ACKs, strict retry boundaries, stale gossip,
multiple slot ownership, malformed/source/connection rejection, conflicts,
publication/history capacity, callback refusal/reentry and owned views on both
engine pins. The transport source contract is the pinned upstream
`src/network/protocol/mod.rs`: `classify_ack_frame`/`apply_ack_frame`,
`send_pending_output`, running `poll`, and `on_input`. The Rust reference uses
delta/RLE compression while the Godot wire uses raw bounded records; comparison
must project complete semantic frames and ACK/status observations.

### Saved input gap regressions

The two archived seeds reduce to a receive frontier of frame 15. The first
property rejects jumps larger than one frame without staging input or emitting
an input event. Frame 17 is the smallest such jump. The second property accepts
frame 16 and retains frame 15 as its decode reference. The
pinned Rust properties use their own delta encoding. The Godot
`input_gap_regressions` case establishes frames 0 through 15 through production
packets, sends those two boundary packets in order and checks the sink,
frontier, input event and cumulative ACK. Godot adds a re-ACK on the dropped
gap to help recover the missing frame. [Archived seeds](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/proptest-regressions/network/protocol/mod.txt#L7-L8),
[refusal property](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L12358-L12433),
[acceptance property](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L12434-L12506).
