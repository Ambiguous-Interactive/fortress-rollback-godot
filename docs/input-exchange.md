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
reset those clocks. A non-lifecycle capacity refusal preserves the carrier,
gossip and clocks; lifecycle event-capacity exhaustion terminates the endpoint
and records `event_capacity_exceeded` instead. After a non-lifecycle refusal the
caller can drain outputs and retry at the same time. The session enables this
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

### Input and ACK admission

The pinned [ACK classifier](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L1812-L1868)
ignores a NULL ACK, an invalid negative ACK, an ACK at or below the last
acknowledged frame when that floor exists, an ACK with no pending output, and
an ACK above the newest pending frame. Otherwise [`apply_ack_frame`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L1870-L1902)
removes every pending frame through the ACK and updates the released row to the
last removed frame. The pinned [input handler](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2929-L3161)
classifies its piggybacked ACK once before admission, rejects a wrong status
count or invalid start frame before changing state, merges connection-status
gossip before the gap check, and rejects a too-large gap without staging input
or applying its piggyback ACK. A missing decode reference, such as a stale
retransmission whose reference row was pruned, still applies the piggyback ACK
and re-ACKs the contiguous high-water. Successful decode applies the ACK only
after the whole batch validates, stages each new frame, emits one event per
player row and sends the cumulative ACK. A decode or frame-overflow failure
rejects the whole batch without applying its ACK, while gossip already merged
stays applied. A standalone [ACK handler](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L3163-L3166)
applies the same classification and release rule. Connected status gossip is
monotone maximum; disconnected gossip converges downward toward the minimum
freeze frame.

The GDScript byte endpoint decodes the whole packet before changing any state.
A malformed frame, wrong status count, invalid ACK or status frame, negative
start, overflowing start plus frame count, or wrong player list returns
`INVALID_PACKET`. `receive` requires the exact remote player roster and
rejects disconnected or nonzero-epoch statuses with `UNSUPPORTED_KIND`. It
processes gameplay only while running; a synchronizing endpoint without a
mismatch validates and discards an unordered gameplay packet with `OK`, and
other non-running states return `WRONG_STATE`.
[`_receive_frames`](../addons/fortress_rollback/protocol/input_endpoint.gd)
rejects a differing retained row with `CONFLICT` before merging gossip or
applying its ACK. It stages consecutive new frames, re-ACKs the retained
high-water on a too-large gap, and clears staging on a missing mid-stream
reference while applying its piggyback ACK and re-ACKing the high-water. Status
gossip merges the maximum `last_frame` for connected slots only. Accepted
inputs queue one cumulative ACK and record one `receive_input` transition with
a `gap`, `reference`, `duplicate` or `progress` disposition. ACK admission
ignores NULL, stale and future frames; it removes every pending frame through
and including a sent ACK frame and stores the last released row.

Reviewed differences:

- The local future-ACK boundary is the highest actually transmitted frame
  (`last_sent_frame`), not the newest queued frame (`pending_output.back()` in
  the pinned classifier). An ACK for a retained but unsent frame is ignored
  locally until a retry transmits it.
- The local endpoint queues a cumulative re-ACK on a too-large gap; the pinned
  handler returns without queuing one.
- The pinned classifier handles any `Frame` value and logs a warning for an
  invalid one. The local wire decoder rejects an invalid ACK frame with
  `INVALID_PACKET` before `_ack` runs. The local endpoint has no test-only ACK
  classification counter or violation observer; one exact `receive_input`
  transition and one cumulative ACK expose the accepted path.
- Local raw fixed-width rows have no RLE/delta decode, decoded-byte budget or
  per-player serialization decode failure. Frame overflow is rejected by
  `protocol_validation.gd::body_size` before endpoint admission. Conflict
  rejection rejects the whole packet and preserves ACK and gossip; connected
  gossip is monotone maximum, and disconnected or epoch statuses remain
  unsupported. A non-lifecycle capacity refusal returns `BACKPRESSURE` and
  preserves pending output and the piggyback ACK for retry after drain; a
  lifecycle event-capacity overflow records `event_capacity_exceeded` and
  terminates the endpoint, so draining cannot resume it. A sink refusal also
  terminates the endpoint and preserves pending output and the unapplied
  piggyback ACK.

The [`input_ack_admission` case](../tests/unit/test_input_endpoint.gd) opens
with three pending local frames and drives standalone NULL, malformed (-2 wire),
future, inclusive, stale and no-pending ACKs. It then applies piggyback ACKs on
valid, duplicate, too-large-gap and missing-reference inputs with fresh, lower
and higher gossip, and rejects a conflicting retained row while preserving
fresh connected gossip, pending output and the ACK floor. Next it proves a
non-lifecycle capacity refusal reserves no sink call or ACK, sink refusal keeps
only the accepted prefix with no ACK or piggyback consumption, and an ACK for
an unsent frame is ignored until a retry transmits the row. It admits the maximum valid
single-frame start frame as a gap and proves seven malformed admissions
(disconnected and epoch statuses, wrong status count, NULL, negative and
overflowing start frames, and an invalid status frame) preserve state, pending
output, ACK floor, sink and queues. The case passes 236 assertions per repeat
in two fresh processes on both pins:

```sh
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.3/Godot_v4.3-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --filter input_ack_admission --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.7.2/Godot_v4.7.2-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --filter input_ack_admission --jobs 1
```

Both pins printed `{"passed": true}`. Twenty-six targeted production mutants
across `_ack`, `_receive_frames`, `receive`, `_status_code`, `_capacity` and
`protocol_validation.gd` each fail named assertions; the record is
machine-local. The [coverage certification](reference/README.md#coverage-certification)
recipe already includes this suite on both pins.

### Input send and retransmission

The pinned [budget helpers](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L778-L821) bound decoded batches by `min(reference_len * pending_output_limit, 64 MiB)` and reject checked-multiply overflow. `pending_output_limit` is validated within 1..4096 (`MAX_PENDING_OUTPUT_LIMIT = MAX_DELTA_DECODED_FRAMES = 4096`); out-of-range values are rejected rather than clamped, and delta decode caps frame buffers at 4096.
[`send_pending_output`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2094-L2215) is a no-op for empty pending output, sends only a sequential oldest prefix, rejects zero batch or overflow without queuing, delta-encodes against `last_acked_input.bytes` then RLE, sets `start_frame` and `ack_frame = last_recv_frame()`, copies full `connect_status`, records pre/post-compression metrics and refreshes `last_input_send_time`.
[`send_input`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L1927-L1970) refuses a full pending queue with `Disconnected` and mismatched row widths.
[`on_input`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2929-L3160) budgets `decode_with_max_len` by that decoded limit. Checked-multiply overflow, malformed or over-budget RLE runs, an empty decode reference, non-multiple delta data or more than 4096 frames reject without staging or applying the piggyback ACK, while merged gossip stays applied. A zero limit with an empty encoded body (defensive only; public configuration rejects zero) decodes to zero frames and still applies the ACK and sends an `InputAck`. Upstream tests cover the decode-limit defense at lines 8678 and 8724, compression metrics at 7286, pending prefixes at 10077 and 10133, the byte-cap helper at 10187, pending-full refusal at 10027 and variable-width refusal at 10211.

Running retry [`poll`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L1665-L1810) is due strictly after `running_retry_interval` and resets its pacer even when pending output is empty; only newly staged frames reset the receive pacer, so duplicates, gap and missing-reference packets, standalone ACKs, nudges and local sends do not. Liveness and disconnect time use a separate receive clock refreshed by dispatched packets after state, connection and unbound-Goodbye filtering, not gated on new input staging.
The [nudge](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2317-L2347) gate requires enabled, empty pending output, a valid last acked frame and both send and nudge clocks strictly older than keepalive; it queues one self-referencing last-acked frame with current statuses and received ACK floor, replaces bare keepalive and does not refresh `last_input_send_time`.

The local endpoint is a reviewed divergence: raw fixed-width rows without delta/RLE, no decoded-byte budget or its 64 MiB/4096 caps, no per-player serialized decode failure, no compression metrics or violation observer; local `max_packet_bytes` and retained-geometry caps still bound packets and history.
[`protocol_codec.gd::_read_input`](../addons/fortress_rollback/protocol/protocol_codec.gd) and [`protocol_validation.gd::body_size`](../addons/fortress_rollback/protocol/protocol_validation.gd) require exact raw aggregate `byte_count == frame_count * players.size() * input_width`, and `max_packet_bytes` bounds the packet before decode.
`_send_pending` sends the oldest pending prefix with `count = clampi((min(local_cap, remote_cap) - overhead) / width, 1, max_input_frames)`, `overhead = 60 + local_slots + 7 * player_count`, and `_ack` bounds future ACKs by `last_sent_frame`.
`configure` also needs a cap covering the 175-byte eight-player sync request: for the 7-local/1-remote width-1 roster, 175 is the exact accepted minimum and yields 7 frames in 172 bytes; local cap 200 with remote cap 181 yields 8 frames in 179 bytes; `max_input_frames = 2` yields 2 frames in 137 bytes.
`last_input_progress_us` starts at `begin`'s clock, retry is strict, and only a newly staged frame resets it; decodable duplicate, gap, missing-reference, standalone ACK and fresh local sends do not.
Idle retry advances progress without sending or changing `last_input_send_us`; non-lifecycle capacity refusal preserves every field and queue and same-clock retry after draining succeeds, while lifecycle event-capacity exhaustion terminates and records `event_capacity_exceeded` as described above, so the retry/recovery fixture covers standalone endpoints. Local nudge policy stays in the `status_nudge` cases.

The [`input_send_retransmission` case](../tests/unit/test_input_endpoint.gd) passes 180 assertions per repeat on both pins. It pins the raw-versus-RLE divergence: four raw inbound frames with one pending and two retained slots keep `[2,3]` and cumulative ACK 3; raw `0x05` stays `[5]`; and a structurally consistent 77-byte RLE-shaped packet declaring two compressed bytes for one raw frame returns `INVALID_PACKET` with unchanged state, sink, outbox, events and transitions. See the [inventory scope](reference/INVENTORY.md#scoped-input-send-and-retransmission-audit).
