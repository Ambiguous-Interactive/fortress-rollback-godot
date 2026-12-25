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
| `configure(local, remote_sender, handshake_options, options, accept_input, lifecycle_options = null)` | One-shot configuration; optional lifecycle controls. A local message that fails the canonical encode/decode round trip returns `INVALID_ARGUMENT` before latching the handshake or limits, and the same instance may then configure again. |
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
stale remote gossip. Standalone endpoints default to no idle carrier. A dropped
slot never holds the carrier back: the nudge check skips slots with a frozen
frame, so a departed peer cannot delay another peer's keepalive gossip.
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
Disconnected or nonzero-epoch statuses are rejected with `UNSUPPORTED_KIND`
atomically before any state mutation or commit on every status surface;
disconnect convergence and epoch changes remain separate roadmap work.
See [connect-status convergence and epoch divergence](#connect-status-convergence-and-epoch-divergence).
An explicit lifecycle options
argument enables [quality, liveness, checksum and goodbye controls](peer-lifecycle.md).
Omitting it preserves the standalone input-only API; the peer façade enables it
by default.

## Wire byte shape

The input packet body concatenates fixed-width rows: one `limits.input_width`
record per remote slot for each frame. The `INPUT` body declares the start frame,
nullable ACK, frame count, ascending remote slot list, one status per roster slot,
byte count and data. `protocol_codec.gd::_read_input` validates the shared
`protocol_validation.gd` INPUT geometry: `input_header_valid` checks frame and
player counts, frame domains, start-frame overflow and nullable ACK before the
bounded player slice; `input_players_valid` and `input_status_valid` check player
content and status ranges. Exact status count and
`byte_count == frame_count * players.size() * limits.input_width` are checked
before status records or data are copied. The body-size estimator uses the same
`input_valid` predicate. A malformed shape is `INVALID_MESSAGE` at encode and
`INVALID_PACKET` at decode; neither path writes a packet or retains bytes.

`input_endpoint.gd::_receive_frames` then requires `message.players` to equal the
remote endpoint's exact roster, slices frame `i` from
`data[i * remote_slots * input_width .. (i + 1) * remote_slots * input_width]`,
checks every row for retained-history conflicts before calling the sink, and stages
only contiguous new frames. Validation, roster, conflict and capacity refusals are
all-or-nothing per packet and leave the prior rows and ACK floor unchanged. A sink
callback refusal partway through a batch retains the already accepted prefix,
publishes no ACK, consumes no piggyback ACK and terminates the endpoint, matching the
`_retention` case and `input_endpoint.gd:537-552`.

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
  per-player serialization decode failure. Frame overflow is rejected by the
  shared `protocol_validation.gd::input_header_valid` geometry before endpoint
  admission. Conflict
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

### Connect-status convergence and epoch divergence

The pinned
[`ConnectionStatus`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/messages.rs#L13-L59)
carries `disconnected: bool`, `last_frame: Frame` and `epoch: u16`, with
`WIRE_LEN = 7` and default `{false, NULL, 0}`. The spectator session is the
only epoch consumer; the player-mesh confirmed and freeze folds ignore it. The
[codec](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/codec.rs#L660-L668)
reads the flag, nullable frame and epoch. The pinned
[`decode_message_roundtrips_every_body_variant`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/codec.rs#L2615-L2709)
test (lines 2615-2709) carries the epoch fixtures `513` and `7` at lines
2635-2647 and asserts generic and manual round-trips at 2700-2708. The pinned
[`merge_peer_connect_status`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2855-L2911)
never reads or copies the epoch: the cached epoch stays zero, and the
feature-gated reactivation seed keeps the cached value with `..*status`.
Connected slots take the maximum `last_frame`. When either side is
disconnected, both disconnected take the minimum freeze frame, a first
connected-to-disconnected view adopts the remote freeze frame exactly (lower or
higher), and a disconnected local view keeps its frame and stays disconnected
against stale connected gossip. Every disconnected path sets
`disconnected = true`. [`peer_connect_status_has_disconnect`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L1418-L1420)
is monotone true once any cached slot disconnects, and
[`peer_connect_status`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L1468-L1473)
returns the cache seeded connected at `NULL`.
[`on_input`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2929-L3160)
rejects a wrong status count and invalid start frame before changing state,
merges gossip at line 2970 before both decode-skip paths (the gap early return
and the missing-reference branch), keeps that merge on a later body decode
failure, and attaches the sender's raw packet statuses including epoch to each
`Event::Input` (helper at 2913-2927). The `hot-join`-only `reactivation_floor`
filter at 2873-2880 is disabled in default builds; it is out-of-scope
feature-gated behavior tracked by #50. Pinned tests cover both-disconnected
lowering (5703), stale higher freeze gossip (5722), first-disconnect adoption
in both directions (5735, 5755), non-resurrection (5775), connected
monotonicity (5789), merge before gap return (6538), the pruned-reference
decode guard (6592), low start with a present reference (6676), hoisted merge
without un-converging freeze (6718) and atomic wrong-status-length rejection
(8771); floor tests at 5826, 5873 and 5915 are feature-gated and not
default-contract evidence.

The local endpoint is a reviewed divergence.
[`input_endpoint.gd`](../addons/fortress_rollback/protocol/input_endpoint.gd)
`configure` (84-102) initializes per-slot `peer_statuses` and `connect_statuses`
entries to `{disconnected: false, last_frame: -1, epoch: 0}`; the case pins
default cache shape and observable cache independence. After the list-shape
check, `_status_code` (402-410) visits slots in order: a non-`T.Status` entry,
invalid nullable frame or out-of-range epoch returns `INVALID_ARGUMENT`, and a
valid-shaped `disconnected = true` or nonzero-epoch slot returns
`UNSUPPORTED_KIND`. It returns on the first failing slot, so an earlier slot's
kind failure beats a later slot's range failure while same-slot range validation
beats the kind check. Caller status lists use `INVALID_ARGUMENT` for shape, type
and range; `INVALID_ARGUMENT` also rejects a non-byte attributed sender, never a
decoded wire INPUT field. `poll` validates only non-empty status lists: an empty
Array is its accepted no-status default and leaves the cache unchanged, while
`submit` and `submit_frames` require the exact roster length and reject `[]`
with `INVALID_ARGUMENT`. Outside `running`, `poll` validates supplied non-empty
statuses but returns the handshake poll result without merging valid connected
statuses into `connect_statuses`; invalid disconnected or nonzero-epoch
non-empty lists still return `UNSUPPORTED_KIND`. While running, `poll` merges
supplied statuses into `connect_statuses` at line 141. The four independent
callers (`poll`, `receive`, `submit`, `submit_frames`) validate before planning
and reject atomically before any state mutation or commit; `_receive_frames` is
a defensive repeat at line 480 that runs after `receive` builds an uncommitted
plan at line 204 and after the running-state gate. `_merge_statuses` (472-474)
applies only slot-wise maximum `last_frame` to the named cache and never changes
`disconnected` or `epoch`. It merges `connect_statuses` for local submission and
`peer_statuses` for received progress, duplicate, gap and missing-reference
packets; a retained-row `CONFLICT` returns before merging. Local capacity
refusal discards planned gossip. A sink refusal assigns the planned state
(including merged gossip) with `terminated = true`, publishes no ACK and keeps
the accepted prefix; any non-`inputs_received` planned events (such as lifecycle
`network_resumed`) are emitted before `input_failed`. `_send_input` builds
fresh outgoing statuses with only `last_frame` copied from `connect_statuses`,
so packets always carry `disconnected = false` and `epoch = 0`; `peer_statuses`
never feeds outgoing packets. The codec and validation preserve nonzero epochs
and disconnect flags on the wire (`protocol_codec.gd` writes seven bytes per
status; `test_protocol_codec.gd` covers epoch 65535 and the new case pins epoch
513's raw wire bytes), and guarantee decoded INPUT statuses have valid
shape/range, so `_status_code` on a decoded INPUT can return only `OK` or
`UNSUPPORTED_KIND`. A decoded wire INPUT containing a disconnected or
nonzero-epoch slot returns `UNSUPPORTED_KIND` even when another slot carries
fresh connected gossip, and no slot merges. Malformed wire shape, wrong status
count, invalid status frame or start frame, invalid ACK or wrong players reject
earlier as `INVALID_PACKET`. There is no local freeze-frame minimum or
adoption, sticky disconnected cache, monotone has-disconnect flag or
feature-gated floor.

The [`connect_status_convergence` case](../tests/unit/test_input_endpoint.gd)
passes 225 assertions per repeat on both pins. It pins default cache shape and
observable cache independence, caller merge through `submit`, `submit_frames`
and `poll`, stale-lower non-rewind, duplicate equal merge, conflicting duplicate
preservation, caller and status-view mutation isolation, received peer maximum
and cache separation with four-slot all-slot merge on progress, gap and
missing-reference packets, a synchronizing-state fixture proving `poll` ignores
valid connected statuses while validating non-empty disconnected/epoch lists
and `receive` rejects disconnected/epoch wire INPUTs before discarding a valid
connected INPUT, explicit `poll` empty-list and `submit`/`submit_frames`
empty-list boundaries, an invalid caller-status table over all three status
surfaces with same-slot and mixed-slot first-failing-slot precedence, and five
encoded wire INPUT rejections with raw epoch round-trip and unchanged state,
caches, queues, sink and frontier, followed by a valid connected packet. The
mapped [`input_ack_admission` case](../tests/unit/test_input_endpoint.gd)
retains 236 assertions for single-slot admission, malformed
status/start/frame/ACK admission and atomic disconnected/epoch refusal. See the
[inventory scope](reference/INVENTORY.md#scoped-connect-status-convergence-audit).
Twenty-six targeted production mutants in `input_endpoint.gd` across
`_status_code`, the four independent call sites (`poll`, `receive`, `submit`,
`submit_frames`), `_merge_statuses`, `_send_input`, `configure` defaults and
`_receive_frames` gap/missing-reference merge skips fail named assertions; no
mutant survives. The combined receive/_receive_frames gate mutant covers the
shared gate; an isolated `_receive_frames:480` removal is equivalent on every
reachable public path because `receive:193` validates the same statuses first,
and that equivalence argument is recorded in the machine-local mutation log.

### Floor-round admission and freshness divergence

The pinned request/reply contract lives in
[`src/network/messages.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/messages.rs#L253-L288):
`FloorRequest { round_seq: u32 }` and `FloorReply { round_seq: u32, floors: Vec<Frame> }`.
In [`src/network/protocol/mod.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L61-L85),
`FLOOR_ROUND_SERIAL_HALF_RANGE = 1 << 31`; `floor_round_seq_is_newer(candidate, baseline)`
returns false for candidate 0, true for baseline 0, and otherwise
`distance = candidate.wrapping_sub(baseline); distance != 0 && distance < HALF_RANGE`,
so an exact half-range distance is unordered in both directions.
`next_floor_round_seq(current)` adds one and skips reserved zero (`u32::MAX`
wraps to `1`). Construction (943-1031) seeds `round_floor` with `num_players`
copies of `Frame::NULL`, zeroes `floor_request_seq`, `floor_reply_seq` and
`floor_prune_seq`, and sets `floor_request_needed = false`,
`last_floor_request_time = now`, `pending_floor_request = None` and
`floor_round_was_running = false`. `handle_message` (2502-2607) counts every
delivered packet before filtering, ignores all messages in Shutdown and drops a
nonzero bound connection-id mismatch; `message_allowed_in_current_state`
(2609-2637) admits floor kinds only in Running (Initializing/Synchronizing
admit only SyncRequest/SyncReply/Goodbye and a hot-join TargetAck; Disconnected
admits SyncRequest and TargetAck; Shutdown admits none). An admitted packet
refreshes `last_recv_time`; in Running after a warning it clears
`disconnect_notify_sent` and emits `NetworkResumed` before body dispatch.

In Running `poll` (floor block 1756-1762), `floor_request_needed` and a strict
`saturating_duration_since(last_floor_request_time) > keepalive_interval` send
`FloorRequest` and refresh the timer; requests continue after freshness and
use a dedicated timer so quality/keepalive cannot starve them.
`set_floor_request_needed` (3189-3191) stores the flag.
`detect_prune_transition` (3200-3205) returns
`floor_round_was_running && !is_running()` and stores the current running
state, firing once on a running-to-pruned edge and not re-firing while pruned.
`send_floor_request` (3209-3215) bumps `floor_request_seq` through
`next_floor_round_seq` and queues a stamped request. `on_floor_request`
(3224-3235) drops reserved `round_seq == 0` and records newest-serial-wins when
no pending request exists or the incoming seq is serial-newer; equal or older
does not clobber. `has_pending_floor_request` (3238-3240) peeks and
`take_pending_floor_request` (3243-3245) drains. `send_floor_reply` (3249-3254)
echoes the sequence with copied floors and does not check completeness at
send. `on_floor_reply` (3292-3332) drops the whole reply with all floor-round
fields untouched unless three guards pass in order: echoed `round_seq` is
serial-newer than `floor_reply_seq`; solicitation holds (reject when
`floor_reply_seq == 0` and `body.round_seq > floor_request_seq`, otherwise
reject when `floor_round_seq_is_newer(body.round_seq, floor_request_seq)`);
and `body.floors.len() >= round_floor.len()`. An accepted reply copies slots
`0..num_players`, ignores excess entries, sets `floor_reply_seq` and checks
invariants. `round_floor` (3337-3342) returns the cached slot or `Frame::NULL`;
`floor_round_is_fresh` (3348-3350) is
`serial-newer(floor_reply_seq, floor_prune_seq)`; `floor_round_diagnostic`
(3353-3359) returns the three sequences; `reset_floor_freshness` (3365-3368)
snapshots `floor_prune_seq = floor_request_seq`. The invariant checker
(3385-3416) is active only under debug assertions or the `paranoid` feature,
reports Critical/Invariant violations through `report_violation!` without
panicking and is a no-op in ordinary release builds; the test-only
`set_round_floor_for_tests` (1435-1447) is covered by the pinned tests. The
pinned codec (`codec.rs` 823-844) reads a u32 sequence and a length-prefixed
`Vec<Frame>` bounded by remaining packet bytes, accepts any length and allows
`Frame::NULL` while rejecting frames below `-1`; variant cases 8/9 are at
1765/1768.

Local [`protocol_codec.gd`](../addons/fortress_rollback/protocol/protocol_codec.gd)
preserves kinds 10/11 in its FRGP v3 layout: `_write_body` (174-179) writes
`round_seq` u32 and, for `FLOOR_REPLY`, a one-byte count and each floor as a
signed i32; `_read_body` (249-257) reads the sequence, rejects a count other
than `limits.player_count` by marking the reader invalid, and reads that many
signed i32 floors. `protocol_validation.gd::body_size` (106-116) validates
`round_seq` in `0..4294967295`, a 4-byte request body and, for `FLOOR_REPLY`,
exact `floors.size() == bounds.player_count` with each nullable frame in
`-1..2147483647`, returning `5 + 4 * floors.size()`. Short, empty and excess
floor vectors are therefore rejected at encode (`INVALID_MESSAGE`) and raw
decode mutations (`INVALID_PACKET`), unlike the pinned codec's variable-length
wire vector. `T.Message.floors` is a `PackedInt32Array` and the total packet
layout is `44 + body`; positive overflow above `2147483647` is not
representable through the floor field, while negative values below `-1` are
rejected. The existing mapped `test_protocol_codec.gd::golden` and `malformed`
cases exercise kinds 10/11 round-trip and malformed wire bounds and pass 78 and
23 assertions per repeat in the mapped runs.

The local [`input_endpoint.gd`](../addons/fortress_rollback/protocol/input_endpoint.gd)
has no floor-round state, timers, freshness or prune API: status lacks
`round_floor`, `floor_request_seq`, `floor_reply_seq`, `floor_prune_seq`,
`floor_request_needed`, `last_floor_request_time`, `pending_floor_request` and
`floor_round_was_running`, and the endpoint lacks the pinned floor methods.
`receive` (162-216) checks `_gate` (configured, not terminated, integer
nondecreasing clock), attributed sender, codec decode, header session/sender,
sync routing, nonzero/bound connection, INPUT roster/status, then at lines
196-197 rejects every other kind with `UNSUPPORTED_KIND` when lifecycle is
disabled, before handshake-state branching. With lifecycle disabled, valid
floor request/reply return `UNSUPPORTED_KIND` in running, configured
initializing and begun synchronizing states (state, outbox, events,
transitions and sink unchanged) and `TERMINATED` once terminated; wrong
attributed sender, foreign header sender/session, zero or bound-mismatched
connection and malformed wire floor packets return `WRONG_SOURCE`,
`WRONG_CONNECTION` or `INVALID_PACKET` before the kind refusal; an earlier
clock returns `INVALID_ARGUMENT` and subsequent calls use nondecreasing
timestamps; a submitted frame's connected `INPUT_ACK` remains admissible and
releases the pending frame. With lifecycle enabled, initialized-not-begun returns
`WRONG_STATE`; synchronizing without mismatch returns `OK` and discards valid
floor kinds unchanged while malformed packets stay `INVALID_PACKET`;
synchronizing with a sticky handshake mismatch returns `WRONG_STATE`; a
running interrupted endpoint returns `UNSUPPORTED_KIND` for both kinds because
`endpoint_lifecycle.gd::receive_control` reaches its default branch (127-128)
after `received(plan)` mutates only the uncommitted plan, so liveness, state,
clock, outbox, events, transitions and sink stay unchanged; a later valid
keepalive commits liveness refresh and one `network_resumed`; terminated
lifecycle endpoints return `TERMINATED`. `endpoint_lifecycle.gd::poll` queues
only `QUALITY_REPORT`/`KEEP_ALIVE` packets on its timers plus
`network_interrupted`/`disconnected` liveness events on silence, and has no
floor-request branch. Fixed-membership local
sessions do not use the N≥4 relay-floor round machinery
([peer session](peer-session.md)).

The new [`floor_round_admission` case](../tests/unit/test_input_endpoint.gd)
passes 172 assertions per repeat on both pins at seed 1701. It pins request
round-trips at sequences 0, 1 and 4294967295 with exact 48-byte packets,
4-byte bodies and little-endian raw bytes, out-of-range sequence rejects,
truncation/trailing rejects; 2-slot `[-1, 2147483647]` and 4-slot `[-1, 0, 17,
2147483647]` reply round-trips with exact 57/13 and 65/21 packet/body layouts,
raw count/sequence/floor bytes, invalid frame and vector rejects at encode and
raw decode including framing-consistent zero-, one- and three-entry vectors;
running, initializing, synchronizing and terminated lifecycle-
disabled boundaries with source/session/connection/malformed precedence, clock
and `INPUT_ACK` follow-up; lifecycle-enabled initializing, synchronizing
(clean and sticky mismatch), running interrupted atomic refusal plus liveness
resume and terminated gate; and floor-free poll cadence with absent status keys
and methods. Twenty-six targeted production mutants across
`input_endpoint.gd`, `endpoint_lifecycle.gd`, `protocol_codec.gd` and
`protocol_validation.gd` each fail named assertions (`TOTAL 26 SURVIVED/0`).
See the
[inventory scope](reference/INVENTORY.md#scoped-floor-round-admission-and-freshness-audit).

### Checksum report admission and retention divergence

The pinned checksum report lives in
[`src/network/messages.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/messages.rs#L200-L227):
`ChecksumReport { checksum: u128, frame: Frame, basis_token: u64 }`. The doc
comment says the bounded decoder accepts every non-negative `Frame` through
`i32::MAX` and that `Frame::NULL` is invalid. `basis_token` is the additive
token of each frozen slot's converged boundary at or below `frame`, or `0`
when no frozen slot affects the frame; a checksum is comparable only with a
local history entry carrying the same token. The 64-bit summary can collide
with the usual birthday bound over compared bases. `encoded_len` at 791 is
`16 + FRAME + 8`, or 28 body bytes for checksum, frame and basis token. The
pinned codec at `src/network/codec.rs:1755-1759` decodes variant `6` with a
non-null frame and basis token. The positive maximum checksum vector at
`codec.rs:3630-3637` round-trips, and
`decode_message_rejects_negative_checksum_frame` (function at 3665, test at
3664-3681) rejects `Frame::NULL` and `Frame::new(-2)`. The v6 wire fixture at
`src/network/wire_golden_v6.rs:193-198` carries checksum `0x2122...2F30`, frame
`88` and basis token `0x0102030405060708`.

In [`src/network/protocol/mod.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs)
(SHA-256 `0e9f53032736ac9823f2ce22b59b3056ac8cc0f8667aef68c3f2cc3cd14d9e49`),
lines 521-529 declare `pending_checksums: BTreeMap<Frame, u128>` and parallel
`pending_checksum_basis_tokens: BTreeMap<Frame, u64>`, hard-capped at
`ProtocolConfig::max_checksum_history` regardless of report order; 1071-1074
initializes both empty and 1211-1228 exposes `pending_checksums_len` in
`PeerMetrics`. `on_checksum_report` (3419-3464) takes `interval` from
`DesyncDetection::On`; when desync detection is off it reports one
`ViolationSeverity::Warning`/`ViolationKind::Configuration` violation and uses
interval `1`. That pinned warning branch at 3423-3427 remains source-observed
and untested upstream: the pinned test at 6834 (comment at 6845) explicitly
notes the warning cannot be tested there; the local interval-zero disabled
counterpart is pinned below. When `pending_checksums.len() >= max_history`, the handler computes
`frames_to_subtract = history_frames.saturating_sub(1).saturating_mul(interval_frames)`
with `i32::try_from(...).unwrap_or(i32::MAX)`, then
`oldest_frame_to_keep = safe_frame_sub!(body.frame, frames_to_subtract, ...)`
and retains entries `>= oldest_frame_to_keep` in both maps. It inserts
`body.frame -> body.checksum` and `body.frame -> body.basis_token`, then
unconditionally pops the lowest frames while `pending_checksums.len() >
max_history`, removing the matching basis token so descending and far-ahead
streams remain bounded. `pending_checksum_basis_token` (3470-3474) returns the
stored token or `0` for direct fixture entries without one.
`send_checksum_report(frame, checksum, basis_token)` (3562-3574) queues the
full report through `queue_message` with no state or schedule guard;
`src/sessions/p2p_session.rs:17171-17202` schedules reports and supplies the
token as context only. `handle_message` (2502-2564) counts every delivered
packet before filtering, ignores all messages in Shutdown, filters a nonzero
bound connection-id mismatch, and only dispatches after the state filter;
`message_allowed_in_current_state` (2609-2636) admits `ChecksumReport` only in
Running (Initializing/Synchronizing admit only SyncRequest/SyncReply/Goodbye
and a hot-join TargetAck; Disconnected admits SyncRequest and TargetAck;
Shutdown admits none). State admission at 2609-2636 and admitted-packet
liveness refresh at 2547 are source-observed and shared with the existing
`receive-refresh-and-resume` and accepted-request scopes. An admitted Running
packet refreshes `last_recv_time`; after a warning it clears
`disconnect_notify_sent` and emits `NetworkResumed` before body dispatch.
Pinned tests `6834`, `6858`, `6916`, `6975`, `7325`, `8360` and the
`INV-PROTO-7` property block at 11638-11733 cover storage, cap, basis-token
pruning, descending streams, metrics and queueing only.
`handle_message_drops_gameplay_messages_while_synchronizing_without_side_effects`
at 5091 includes a `ChecksumReport` in its drop matrix, and
`network_resumed_event_after_interrupt` at 5192 exercises the shared
admitted-packet resume path with `KeepAlive`; neither claims a desync-off
warning test. Config tests at `src/sessions/config.rs:2273,2297,2320` cover
the default 32 at line 716, rejection below 1 and large-value acceptance at
918-927; the existing ledger scope `checksum-history-default-and-upper-bound`
owns that default and upper-bound divergence.

Local [`protocol_types.gd`](../addons/fortress_rollback/protocol/protocol_types.gd)
defines FRGP v3 kind `CHECKSUM_REPORT = 7` (11-24). `Message` (72-116) has
`frame: int` and `checksum: PackedByteArray`, with no `basis_token` member and
no pending-checksum member. `protocol_validation.gd:100-101` returns body
size 20 only when `frame(message.frame, false)` (non-null
`0..2147483647`) and `checksum.size() == 16`, otherwise `-1`.
`protocol_codec.gd:169-171` writes signed i32 `frame` then `checksum[16]`;
`244-246` reads `reader.number(4, true)` then `take(16)`. The 44-byte header is
magic 0..3, version 4..5, kind 6, flags 7, session 8..23, sender 24..31,
connection 32..39, body length 40..43, so the local packet is 64 bytes with a
20-byte body, little-endian frame at 44 and checksum at 48..63 and no
basis-token or trailing bytes. The `tests/fixtures/protocol/golden.json` key
`7` fixture is the 64-byte frame=2147483647/checksum token fixture. The mapped
`test_protocol_codec.gd` cases `golden`, `malformed` and `truncation` pass 78,
23 and 1137 assertions per repeat; `malformed` patches offset 44 to
`0xffffffff` (null checksum frame) and `truncation` sweeps truncated and
trailing packets. Frame and checksum value domains match the pinned decoder:
accept `0..2147483647` and 16-byte checksums, and reject null, negative or
overflow frames and wrong widths as `INVALID_MESSAGE` at encode and
`INVALID_PACKET` on raw decode.

Local [`input_endpoint.gd`](../addons/fortress_rollback/protocol/input_endpoint.gd)
`send_checksum` (636-649) first calls `_gate` (390-399), which returns `BUSY`
while busy, `WRONG_STATE` unconfigured, `TERMINATED` after close and
`INVALID_ARGUMENT` for a non-integer, negative or regressed clock. It requires
lifecycle enabled and handshake state exactly `"running"`, else `WRONG_STATE`,
then validates `typeof(frame) == TYPE_INT`, `V.frame(frame, false)` and
`checksum is PackedByteArray` with size 16, else `INVALID_ARGUMENT`. It builds
one `CHECKSUM_REPORT` with local session/sender/connection identity, copies
checksum bytes, appends one encoded packet and commits. No event or transition
is recorded, and there is no `status_nudge`-style trace. `_commit` (590-612)
refreshes `last_send_us` to `now_us` when lifecycle is enabled and the outbox
is non-empty; refused sends preserve status/outbox/events/transitions. There is
no cadence interval, frame-zero, frame-alignment, basis-token or desync-enabled
guard. `receive` (162-216) checks `_gate`, attributed sender
`PackedByteArray` then equality with `_remote`, codec decode, header
session/sender, sync routing, nonzero and bound connection id, INPUT
roster/status, then lines 196-197 reject every kind other than INPUT/INPUT_ACK
with `UNSUPPORTED_KIND` when lifecycle is disabled, before handshake-state
branching. Lifecycle-disabled running, configured-initializing and
begun-synchronizing states return `UNSUPPORTED_KIND` atomically and
malformed/source/connection errors keep precedence; terminated returns
`TERMINATED` from `_gate`. With lifecycle enabled, initialized/not-begun
returns `WRONG_STATE`; synchronizing without mismatch returns `OK` and
discards the packet with complete state/liveness/clock preservation;
synchronizing with a sticky mismatch returns `WRONG_STATE`; terminated returns
`TERMINATED`. In running, `_plan` and
[`endpoint_lifecycle.gd`](../addons/fortress_rollback/protocol/endpoint_lifecycle.gd)
`receive_control` (78-129) first call `received(plan)` (71-76), which sets
`last_recv_us = now_us` and clears `interrupted` while appending
`network_resumed` when set. The checksum branch (97-98) appends
`{ "kind": "checksum_received", "frame": message.frame, "checksum": message.checksum.duplicate() }`;
`receive_control` returns `OK` and `receive` commits. There is no outbox
packet, transition, endpoint checksum map, desync-off warning,
`max_checksum_history` cap or interval/alignment/future/conflict validation. A
valid reports for repeated, conflicting, off-grid, low, or high frames
return `OK` and emit owned events. The endpoint has no pinned pending-checksum status keys
or `pending_checksum_basis_token`/`send_checksum_report` methods, while
`send_checksum` exists. With lifecycle enabled, event capacity follows `_commit`
(590-612): overflow terminates the endpoint, sets `now_us` to the attempted
clock, stores `_fatal_event` with kind `event_capacity_exceeded` and
`terminal_cause` equal to the planned events, returns `BACKPRESSURE`, and
publishes prior queued events plus the reserved fatal event on drain. The
combined interruption-and-overflow path is reviewed atomic terminal refusal:
the overflow branch commits only terminal flags/clock and the reserved fatal
event, leaving committed `last_recv_us`, `last_send_us` and `interrupted`
unchanged, while the drain emits prior queued events followed by
`event_capacity_exceeded` whose `terminal_cause` carries the uncommitted
`[network_resumed, checksum_received]` plan (cross-linked with the event
surface and lifecycle contracts).

Local retention and verification live in
[`FortressPeerChecksums`](../addons/fortress_rollback/core/peer_checksums.gd),
configured by [`peer_session.gd`](../addons/fortress_rollback/core/peer_session.gd#L176-L183)
with the configured interval (or `0` when lifecycle or desync detection is
disabled), lifecycle `max_checksum_frames` (default 128, validated `1..4096`
in `lifecycle_types.gd:21,38-40`) and
`max_ahead = max_prediction_frames + max_input_delay(config)`. `configure`
(18-26) stores interval, capacity and max_ahead, sets `_next = interval`,
per-peer remote maps, `_sent = -1` and `_verified = 0`. `receive` (29-47) has
this exact precedence: `interval == 0` returns `OK` without storage; an
abandoned peer returns `OK` without storage; invalid reports (`frame < 0`,
`frame > 2147483647`, `checksum.size() != 16`, `frame % interval != 0` or
`frame == 0`) return `PROTOCOL_FAILED`/`invalid_checksum_report`; future
reports above `mini(2147483647, current + max_ahead)` return
`future_checksum_report`; stale reports with `frame < _floor()` return `OK`;
the same frame and checksum is idempotent `OK` and a changed checksum is
`conflicting_checksum_report`; `reports.size() >= capacity` returns
`checksum_capacity_exceeded`; otherwise it stores `checksum.duplicate()`.
Failures are `{ "kind", "peer", "frame" }` with an owned peer copy (148-150).
In [`peer_session.gd:1048-1055`](../addons/fortress_rollback/core/peer_session.gd#L1048-L1055),
`_collect_events` turns every non-OK tracker result into
`_fatal_event = _owned_event(_checksums.failure)` and
`_core.terminate(code)`, so all four non-OK receive kinds
(`invalid_checksum_report`, `future_checksum_report`,
`conflicting_checksum_report` and `checksum_capacity_exceeded`) terminate the
fixed-membership session. A `scheduled` history-unavailable failure also
terminates through `peer_session.gd:1153-1155` calling `_checksum_failure`
(`peer_session.gd:1203-1208`), which stores the fatal event, terminates the
core with `HISTORY_UNAVAILABLE`, and ends the links.
`scheduled` (51-75) schedules only when `interval > 0`, `_next <= FRAME_MAX`,
`_next <= min(confirmed_frame, confirmation_ceiling)` and `_next <=
current_frame`; it retains the saved checksum for `_next` evicting the lowest
local key at capacity and returns an owned duplicate `{frame, checksum}`. A
late boundary with `_next < current_frame` returns `{}` without failure when
`pending_rollback_frame != -1` and `_next > pending_rollback_frame`; otherwise
it records `HISTORY_UNAVAILABLE`/`checksum_history_unavailable` at `_next` and
returns `{}`. `needs_send` (78-79) is `_sent[peer] < frame`; `sent` (82-94)
updates sent, advances `_next = frame + interval` only when every peer's sent
value is `>= frame`, then prunes remote reports below `_floor()`; `abandon`
(99-102) pins sent to `FRAME_MAX`, clears the peer's reports and marks it
abandoned; `compare` (105-134) compares eligible local frames strictly below
`min(confirmed_frame, confirmation_ceiling)`. A matching report erases the
remote entry and increments bounded `_verified`; a mismatched report returns
`DESYNC` with exact owned
`{ "kind": "desync_detected", "peer", "frame", "local_checksum", "remote_checksum" }`,
leaves the mismatched remote report retained and leaves `_verified` unchanged.
`status` (137-141) returns exact
`next_frame`/`local_frames`/`remote_frames`/`verified_reports` counts; `_floor`
(144-145) is `maxi(interval, _next - capacity * interval)`. No local peer
checksum record or wire message carries a basis token, and there is no local
endpoint pending map.

Fixed-membership local sessions use this tracker for real scheduled cadence
and comparison. Mapped [`test_peer_lifecycle.gd`](../tests/unit/test_peer_lifecycle.gd)
cases `healthy_exchange`, `real_desync`, `checksum_conflict`,
`checksum_future`, `checksum_invalid`, `stale_checksum` and
`checksum_capacity` pass 1823, 618, 56, 54, 72, 278 and 58 assertions per
repeat. `checksum_invalid` captures a real report, rewrites it to frame 0 (and
a second mesh's non-frame-zero off-grid `current_frame + 1` with checksum
interval 10) into valid wire `CHECKSUM_REPORT` packets, delivers them through
the real mesh receive path, asserts endpoint `OK`, session
`lifecycle == TERMINATED`/`reason == PROTOCOL_FAILED`, and drained
`invalid_checksum_report` events. This exercises the local side of the
divergence observed in pinned `on_checksum_report` at `mod.rs:3449-3451`,
which stores a valid frame 0 report, while local eager rejection halts the
fixed-membership session. The new 13-assertion
`test_peer_checksum_repair.gd::disabled_tracker_is_inert` case configures two
remote slots at interval 0 and pins direct `receive` returning `OK` without
storage for valid, conflicting, frame-zero, wrong-width and far-future
reports, `scheduled` returning `{}` without failure, `compare` returning `OK`
and stable empty status maps. The new 636-assertion
`test_peer_lifecycle.gd::disabled_checksums` case builds real encoded 2-peer
`checksums_enabled = false` and 3-peer `desync_interval = 0` meshes, warms
gameplay, constructs a valid authenticated `CHECKSUM_REPORT` through the
sender endpoint, and delivers it to a running target: lifecycle, reason,
current/confirmed/pending/failure fields, tracker status, canonical game bytes
and callback-request counts stay unchanged, no event or transition is
published, warmup/poll/step packets emit no `CHECKSUM_REPORT`, and
confirmation never regresses. Both cases pass on both pins at seed 1701; two
targeted `peer_checksums.gd` mutants (interval-0 receive returning failure and
removing the scheduled interval-0 guard) fail named assertions (5 direct + 37
mesh failures, and 2 direct failures, respectively). The pinned desync-off
warning branch at 3423-3427 remains source-observed upstream.

This is a reviewed intentional divergence: the pinned wire carries a 28-byte
body with a basis token and the endpoint retains reports in capped pending and
basis-token maps, while the local wire carries a 20-byte body without a basis
token and the endpoint emits owned events or state-gated refusals without
endpoint retention or warnings. Local retention and eager validation live in
`FortressPeerChecksums` with no basis token; every non-OK tracker result
terminates the fixed-membership session at `peer_session.gd:1048-1055`. The
default/upper-bound difference remains owned by
`checksum-history-default-and-upper-bound`, and the lifecycle event-capacity
contract is shared with the reviewed event-surface scope.

The new [`checksum_report_retention` case](../tests/unit/test_input_endpoint.gd)
keeps one registered case split across `_checksum_wire_checks`,
`_checksum_endpoint_checks` and `_checksum_tracker_checks` with explicit
checksum and `short_checksum` inputs, and passes 220 assertions per repeat on both pins at seed 1701. It pins wire
round-trips at frames 0, 1, 305419896 and 2147483647 with exact 64-byte packets,
20-byte bodies, little-endian offset-44 frames, offset-48..64 checksum bytes
and no trailing bytes; invalid encode frames and widths, raw null/negative
frames, truncation/trailing, 63/64 packet cap and framing-consistent 63-byte
packets declaring a 19-byte body plus 65-byte packets declaring a 21-byte
body (both `INVALID_PACKET`); zero/0xff public-boundary
ownership; send state/clock/frame/checksum refusals preserving state,
successful sends at frames 0/3/2147483647 with exact packets and send-clock
refresh, outbox cap 1 `BACKPRESSURE` preservation and same/next-clock retry;
receive lifecycle running frame 0/off-grid/high/repeated/conflicting owned
events, liveness refresh and absent pinned keys/methods, interrupted
`[network_resumed, checksum_received]` order, event-cap-1 fatal `BACKPRESSURE`
preserving the prior event, earlier-clock/type/source/header/malformed/
connection precedence, disabled-state refusals and lifecycle
initializing/synchronizing/mismatch/terminated gates; combined interruption
and overflow with `max_events=1` asserting `BACKPRESSURE`, terminated state,
attempted `now_us`, unchanged committed `last_recv_us`/`last_send_us`/
`interrupted`, and drained `network_interrupted` followed by
`event_capacity_exceeded` with `terminal_cause` `[network_resumed,
checksum_received]`; a second drained one-slot fixture removes the queued
interruption event while still interrupted before the receipt, asserting
`BACKPRESSURE`, only the fatal diagnostic with both planned causes, unchanged
receive clock/interruption and advanced operation clock; and tracker initial status, interval-zero disabled
acceptance, owned invalid failures, future equality/overflow, raised-floor
precedence (invalid off-grid 75 and future 70 remain failures rather than
stale `OK`), idempotent duplicate/storage ownership/conflict, capacity,
`needs_send`/`sent` all-peer/floor/prune/stale/at-floor boundaries, abandon
clear/flag/sent, floor formula, status counts and owned fail peer. Direct
scheduled/compare assertions use a test-only `ChecksumStatus`/`ChecksumSource`
stub: equality at `min(confirmed, confirmation_ceiling)` and strict
below-bound rejections; owned returned/local checksum storage against source
mutation; capacity eviction of the lowest local frame; late missing-boundary
`checksum_history_unavailable` failure; pending-rollback exemption; compare
strict `< min(confirmed, confirmation_ceiling)` exclusion at exact confirmed
and ceiling bounds, then matching compare erasure/increment, and owned
`desync_detected` mismatch diagnostics with report retention and unchanged
`verified_reports`; mutating both diagnostic checksum fields and re-running
compare verifies they do not alias tracker storage.

Mapped runs pass 43 suite-case records (17 endpoint, 17 peer-lifecycle, 9
codec) twice per pin. Forty-one targeted production mutants across
`input_endpoint.gd`, `endpoint_lifecycle.gd`, `protocol_codec.gd`,
`protocol_validation.gd` and `peer_checksums.gd` each fail named assertions
(`TOTAL 41 SURVIVED/0`), including the new overflow plan-commit, scheduled
strict-bound/rollback/eviction and compare boundary/mismatch/verified
mutants. Removing internal `.duplicate()` calls at `input_endpoint.gd:651` or
`endpoint_lifecycle.gd:98`, and switching `put_32`/`put_u32` or signed/unsigned
codec frame aliases, are observationally equivalent on the validated public
domain (packet bytes encode before return; receive decodes a fresh message and
drain deep-copies events; validation accepts only `0..2147483647` and rejects
high-bit decode as `INVALID_PACKET`). Those three aliases are recorded in the
`EQUIVALENT (not counted)` section of the mutation log rather than claimed as
killed mutants. See the
[inventory scope](reference/INVENTORY.md#scoped-checksum-report-admission-and-retention-audit).

### Datagram budget and message accounting divergence

The pinned endpoint in
[`src/network/protocol/mod.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs)
(SHA-256 `0e9f53032736ac9823f2ce22b59b3056ac8cc0f8667aef68c3f2cc3cd14d9e49`)
defines `PORTABLE_DATAGRAM_PAYLOAD_THRESHOLD = 1200` and
`IPV4_UDP_PAYLOAD_FRAGMENTATION_THRESHOLD = 1472` at 89-93.
`Message::encoded_len` (`messages.rs:756-863,899-911`) is the exact 8-byte
header plus body size used by the wire-exactness property test
(`codec.rs:3388-3403`, function 3395). `queue_message` (mod.rs:2439-2496)
checks complete `encoded_len` inclusively at both thresholds: `>= 1200`
increments saturating `portability_risk_messages_sent` and emits one
`Warning`/`NetworkProtocol` diagnostic once per endpoint, and `>= 1472`
increments saturating `fragmentation_risk_messages_sent` and emits one
`Error`/`NetworkProtocol` diagnostic once. It then increments saturating
`packets_sent`, refreshes `last_send_time`, adds exact `encoded_len` to
saturating `bytes_sent`, records one per-kind bucket and queues the message.
It has no state or size-rejection guard and does not fragment or drop large
messages. `handle_message` (2502-2607) increments saturating
`packets_received`, adds `msg.encoded_len()` to saturating `bytes_received`,
and records `messages_received_by_kind` before the Shutdown, connection-id,
state and unbound-Goodbye filters; liveness refresh and resume follow those
filters.

`peer_metrics()` (1205-1229) returns a `PeerMetrics` snapshot valid from
construction; `PeerMetrics` (`metrics.rs:1004-1138`) has 15 fields covering
encoded bytes/packets and per-kind counts (23 categories), input compression
bytes, the two 1200/1472 risk counters, and pending-output/checksum, ping and
frame-advantage gauges. Pinned tests at mod.rs:7101-7143 queue real messages
at 1199/1200/1471/1472 and pin counters 3/1 and one warning/error; 7145-7166
pins portability/fragmentation counter saturation at `u64::MAX`; 7191-7230,
7232-7283, 7286-7322 and 7325-7338 pin send/receive kind accounting,
pre-filter receive counting, compression bytes and snapshot gauges. Test
7232-7283 asserts packets/bytes/per-kind for three wrong-connection-id bodies,
but after Shutdown asserts only `packets_received` for the added KeepAlive
(`mod.rs:7274-7282`); bytes/kind increments for that Shutdown packet at
2513-2514 are source-observed. Byte, packet and per-kind saturation,
threshold-flag reset on a new endpoint era and the name-only
`message_kind_counts_record_get_and_total_saturate` test remain
source-observed rather than saturated in those tests. `network_stats()` is
owned by the
[inventory pacing audit](reference/INVENTORY.md#scoped-pacing-and-network-statistics-audit),
input compression by the
[input-send audit](reference/INVENTORY.md#scoped-input-send-and-retransmission-audit),
and `pending_checksums_len` by the
[checksum audit](reference/INVENTORY.md#scoped-checksum-report-admission-and-retention-audit);
this scope does not restate those semantics. `P2PSession::peer_metrics`
(`p2p_session.rs:11655-11690`) wraps the per-handle snapshot.

Local FRGP v3 is a reviewed intentional divergence. Its 44-byte header and
size arithmetic (`protocol_codec.gd:8-52`;
`protocol_validation.gd:11-21,62-93`; option bound
`handshake_types.gd:30-41`, line 37) bound `max_packet_bytes` to
`44..1048576`. Handshake advertises the local cap, initializes
`remote_packet_bytes` to it and only lowers it through `min` for an accepted
reply (`handshake.gd:28-35,51-65,198-208,258-270`); input endpoint configure
requires `max_packet_bytes >= 60 + max(local_slots, remote_slots) + 7 *
player_count + max(local_width, remote_width)` (`input_endpoint.gd:48-63`).
`_send_pending` (428-440) sizes batches to
`min(local max_packet_bytes, remote_packet_bytes)`; local configure rejects a
cap below `overhead + max(widths)`, so a conforming advertised cap fits at
least one frame. Because codec/options validation allows advertised caps in
`44..1048576` independently, a non-conforming reply below one frame can bind
and the one-frame `clampi` floor queues a frame encoded against the local cap,
so the packet can exceed the remote's advertised cap (a 44-byte advertisement
remains a codec-valid sync message). The peer rejects the over-cap packet and
the retry repeats; these send-path encodes stay outside the configure
decode-gate scope. Encode rejects
a body above `max_packet_bytes - 44` and decode rejects a packet above the cap
with `LIMIT_EXCEEDED`, mapped by endpoint receive to `INVALID_PACKET` before
state changes (`input_endpoint.gd:166-176`). Standalone (lifecycle-disabled)
endpoint status has 20 exact keys and handshake status 13
(`input_endpoint.gd:316-327`; `handshake.gd:156-157`); neither overlaps any of
the 15 `PeerMetrics` fields. A lifecycle-enabled endpoint status adds 13
lifecycle keys for 33 keys total (`endpoint_lifecycle.gd:9-35`), overlapping
pinned field names only on `remote_frame_advantage` and
`average_frame_advantage`, which stay owned by the pacing scope. Neither
endpoint nor `FortressPeerSession` exposes `peer_metrics`, `metrics`,
`network_stats`, `socket_metrics`, `push_violation_observer` or `violations`,
and neither has metric properties. Session `diagnostics()` peer rows expose
`index`, `state`, `pending_frames`, `last_received_frame`,
`last_acked_frame`, `round_trip_time_ms` and `average_frame_advantage` plus
`dropped`/`departed`/`freeze_frame` when present, and the top-level report
exposes `schema`, frame/lifecycle/reason/failure fields, `frames_ahead`,
`statistics` and optional `trace` (`peer_session.gd:640-679`); those
diagnostics remain owned by existing contracts rather than a telemetry
snapshot. Local has no 1200/1472 warning or fragmentation risk counters, no
violation observer, no packet/byte/kind/compression accounting and no
fragmentation/splitting.

The new 156-assertion
[`datagram_budget_accounting` case](../tests/unit/test_input_endpoint.gd)
(split into `_datagram_status_checks`, `_datagram_packet_checks` and
`_datagram_bounds_checks`) sends and receives real packets at 1199, 1200, 1471
and 1472 bytes with negotiated local/remote caps in both directions, queues an
extra pending frame, and checks exact packet fields, pending frontier, exact
cap acceptance, cap-1 and one-byte-over `LIMIT_EXCEEDED` failures,
reduced-cap batch truncation and atomic over-cap receive rejection. It also
pins both local-dominant and remote-dominant 8-player width-9 configure
boundaries at 185/186, a remote-dominant cap-190 send producing 189 bytes/8
frames/8 statuses for 9 queued frames (local-slot overhead 117 rather than
max-slot overhead 123), handshake and codec packet bounds at
43/44/1048576/1048577, accepted/rejected advertised sync cap boundaries
44/1048576 and 43/1048577, a 127-byte sync request carrying 1200, the exact
20-key standalone endpoint and 13-key handshake status key/type shapes, the
33-key lifecycle status overlap on only the two frame-advantage gauges, full
sink-map equality for inbound rows, and absent telemetry fields and
methods/properties. Focused and mapped runs at seed 1701 pass twice per pin
(two fresh processes per invocation) with 0 failures: focused
`datagram_budget_accounting = 156` assertions per repeat, mapped 43 suite-case
records (18 endpoint, 16 handshake, 9 codec). Thirty-two targeted production
mutants across `protocol_codec.gd`, `protocol_validation.gd`,
`handshake_types.gd`, `handshake.gd` and `input_endpoint.gd` fail named
assertions (`TOTAL 32 SURVIVED/0`), including the new remote-dominant configure
slot/width local-only and send max-slot overhead mutants; one alias
(`_send_pending` using `_handshake.remote_packet_bytes()` alone) is recorded as
equivalent because the handshake initializes and clamps that value to the local
option. See the
[inventory scope](reference/INVENTORY.md#scoped-datagram-budget-and-message-accounting-audit).

### Disconnect, Goodbye and Shutdown divergence

The pinned endpoint in
[`src/network/protocol/mod.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs)
(SHA-256 `0e9f53032736ac9823f2ce22b59b3056ac8cc0f8667aef68c3f2cc3cd14d9e49`)
uses the five-state `ProtocolState` in
[`state.rs:92-146`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/state.rs#L92-L146).
`synchronize()` (mod.rs:1538-1553) transitions only `Initializing` to
`Synchronizing` and otherwise returns `InvalidRequestKind::WrongProtocolState`
(tests 4217-4231 and 11202-11228). `disconnect_remote()` (1480-1491) is the
silent local verdict: it returns unchanged in `Disconnected`/`Shutdown`,
otherwise sets `Disconnected` and `shutdown_started_at = now()`, and never
queues Goodbye. `disconnect()` (1493-1497) calls `queue_goodbye(0)` then
`disconnect_remote()`. `queue_goodbye(reason)` (1499-1514) leaves state
unchanged, returns in `Disconnected`/`Shutdown`, and queues exactly three
`MessageBody::Goodbye(Goodbye { reason })` through `queue_message`
(2439-2496; its saturating counters, byte/packet/kind accounting and send clock
stay in the [datagram divergence](#datagram-budget-and-message-accounting-divergence)).
`send_goodbye_now(socket, reason)` (1516-1530) snapshots `send_queue.len()`,
queues the three notices, then pops and sends only those new messages directly
on the socket, bypassing the normal queue drain; no pinned direct unit test
covers it (`p2p_session.rs:14003-14017` uses it with reason 0 only for an
explicit user-requested close). Tests 4845-4864, 4867-4880, 5571-5584 and
5587-5599 pin the state edges, three queued reason-0 Goodbyes with
double-disconnect idempotence, and the silent remote verdict.

`poll` (1665-1810) leaves `Initializing` and `Shutdown` as no-ops, drains and
clears the event queue (1809), emits one `Event::Disconnected` from Running
strictly after `disconnect_timeout` through the shared `disconnect_event_sent`
latch (1792-1798), and moves `Disconnected` to `Shutdown` strictly after
`protocol_config.shutdown_delay` (1800-1806). `shutdown_delay` defaults to 5 s
(`config.rs:711-724`, line 715) and must be nonzero (907-916). Tests 7345-7370,
7372-7385 and 7388-7417 cover clearing, the transition and the strict
five-second/six-second boundary; timeout thresholds remain owned by the
[running liveness audit](reference/INVENTORY.md#scoped-running-liveness-audit).

`handle_message` (2502-2607) counts every packet before filtering (2512-2514;
owned by the datagram scope), ignores every body in `Shutdown` (2516-2520),
filters a nonzero bound connection-id mismatch (2522-2526), and applies
`message_allowed_in_current_state` (2528-2535; helper 2609-2637):
`Initializing`/`Synchronizing` admit `SyncRequest`, `SyncReply`, `Goodbye` and
a hot-join `TargetAck`; `Running` admits all; `Disconnected` admits only
`SyncRequest` and `TargetAck`; `Shutdown` admits none. Drop-report `TargetAck`
admission stays with coordinated drop under #48. An unbound Goodbye during
Synchronizing (`remote_conn_id == 0`, 2537-2544) is ignored until an accepted
SyncReply echo binds the connection (2761-2767). An admitted packet refreshes
`last_recv_time` (2546-2547) and in Running after an interruption warning
clears the warning latch and emits `Event::NetworkResumed` before body dispatch
(2549-2554; dispatch 2556-2607, Goodbye 2568); liveness and resume ordering stay
with the [receive-refresh-and-resume scope](reference/INVENTORY.md#scoped-running-liveness-audit),
and event representation with the [event surface](reference/INVENTORY.md#pinned-event-surface).
`on_goodbye` (2674-2679) discards the reason body, emits one `Event::Goodbye`
through the source-observed shared `disconnect_event_sent` latch, and does not
change state or start shutdown. Tests 5502-5515 (duplicate Goodbye suppression
only), 5518-5568 (binding), 5006-5022 (Shutdown silence) and 4883-4926 (state
admission) cover those obligations; test 7420-7472 covers only the strict
timeout threshold (polls at equality and one millisecond later for each
boundary, counting one event), leaving the cross-event timeout/Goodbye latch
source-observed. Checksum-report storage, basis tokens and retention on that
same receive path stay with the
[checksum report divergence](#checksum-report-admission-and-retention-divergence).
Pinned Goodbye wire in `messages.rs:514-517`
(`Goodbye { reason: u8 }`) has a 1-byte payload (`encoded_len` at 823, variant
mapping at 1386-1387); codec variant 17 reads one reason byte
(`codec.rs:1805-1807`), with round-trip fixtures at 2452-2462 and 2696 and a
property stream over every `u8` at 3176. Its v6 golden packet is 8-byte header
plus 4-byte tag 17 plus 1-byte reason, 13 bytes total
(`codec.rs:2452-2462`; `wire_golden_v6.rs:94-96,242`).

Local FRGP v3 is a reviewed intentional divergence. `protocol_types.gd:11-24`
defines kind `GOODBYE = 9` and `Message.reason` at line 93.
`protocol_codec.gd:172-173,247-248` encode and decode one unsigned reason byte
under the 44-byte header, producing a 45-byte packet;
`protocol_validation.gd:104-105` returns body size 1 only for `reason` 0..255
and -1 otherwise. `FortressInputEndpoint.close(now_us, reason = 0)`
(`input_endpoint.gd:688-703`) is a single terminal operation: it requires an
enabled lifecycle and running handshake else `WRONG_STATE`, validates integer
`reason` 0..255 else `INVALID_ARGUMENT`, gates BUSY/WRONG_STATE/TERMINATED and
the nondecreasing integer clock, appends exactly three encoded GOODBYEs with
the local session/sender/connection identity, sets `terminated = true`, appends
`disconnected { reason: int }`, advances `now_us`, refreshes `last_send_us`
when packets commit, and records no transition. Passing null or
`enabled = false` lifecycle options stores no lifecycle
(`input_endpoint.gd:84`). `_commit` (590-612) preserves the terminal state and
disconnected event while returning `BACKPRESSURE` on outbox pressure without
partial packets; terminal `_gate` (390-399) rejects later calls with
`TERMINATED` before clock, reason, source or decode checks.

Local `receive` (`input_endpoint.gd:166-220`) admits GOODBYE in this order:
`_gate` (`390-399`: BUSY, WRONG_STATE, TERMINATED, noninteger/negative/
regressed clock `INVALID_ARGUMENT`), byte attributed sender
(`INVALID_ARGUMENT`) and remote identity (`WRONG_SOURCE`), codec decode
(`INVALID_PACKET`), header session/sender identity (`WRONG_SOURCE`), sync-kind
handshake routing, zero or bound-mismatched connection id
(`WRONG_CONNECTION`), INPUT shape checks, the lifecycle-disabled
non-INPUT/INPUT_ACK refusal (`UNSUPPORTED_KIND`, line 196), and the
handshake-state branch (`198-203`). Lifecycle-enabled initialized-not-begun
returns `WRONG_STATE`; synchronizing without mismatch returns `OK` and discards
without committing state, liveness, events or outbox; synchronizing with a
sticky mismatch returns `WRONG_STATE`; terminated returns `TERMINATED` from the
gate. Lifecycle-disabled initializing and synchronizing also return
`UNSUPPORTED_KIND` before state branching. In Running,
`endpoint_lifecycle.gd:78-129` calls `received` (`71-75`: refresh `last_recv_us`,
clear `interrupted`, emit `network_resumed`), then the `T.Kind.GOODBYE` branch
(`99-101`: set `terminated = true`, append `disconnected { reason:
message.reason }`) and queues no reply. Timeout poll (`45-68`) sets
`terminated = true` and appends `disconnected { reason: "timeout" }` strictly
after `disconnect_timeout_us` without delay or Goodbye; there is no later
Shutdown state. These divergences are: (1) pinned separates Disconnected from
Shutdown by the 5 s shutdown delay and keeps Goodbye dispatch out of the state
change, while local has no Disconnected/Shutdown states or delay and publishes
terminal state immediately for timeout, remote Goodbye and close; (2) pinned
splits `queue_goodbye`/`disconnect`/`send_goodbye_now` with no lifecycle gate
and no state change in queueing, while local `close` requires the lifecycle to be
enabled and the handshake to be running, combines three packets with terminal
state, and exposes no split or
`disconnect_remote` API (the inherited `Object.disconnect(signal, callable)`
method is unrelated); (3) pinned admits Goodbye during Initializing and
Synchronizing in the state filter, ignores it while unbound, filters zero/bound
mismatch only after binding, and silently ignores all bodies in Shutdown, while
local rejects initialized with `WRONG_STATE`, discards unbound synchronizing
Goodbye with `OK`, rejects zero/bound connection mismatches with
`WRONG_CONNECTION` even when unbound, rejects lifecycle-disabled Goodbye with
`UNSUPPORTED_KIND`, and gates terminated calls with `TERMINATED`; (4) pinned
`Event::Goodbye` carries no reason and shares a latch with timeout
`Event::Disconnected`, while local publishes integer reasons 0..255 for Goodbye/
close and string `"timeout"` for timeout, with resume ordered before remote
Goodbye; and (5) local `FortressPeerSession.close` (`peer_session.gd:757-784`)
validates the gate and integer reason 0..255 before iterating every open link:
lifecycle-enabled running endpoints queue three caller-reason Goodbyes and
return actual pressure/refusal codes, while lifecycle-disabled or non-running
endpoints return `WRONG_STATE` with no Goodbye; the session records the last
non-OK code, collects local events with `local_close = true`
(`peer_session.gd:1042-1071`, local-close branch `1056-1061`), still terminates
the core with `Types.Code.TERMINATED` as a best-effort halt, and returns that
code (`OK` only when every open link accepted). `_terminate_links`
(`peer_session.gd:1244-1259`) sends reason 255 once to still-running links on
other terminal causes; pinned's session surface has no equivalent
integer-reason contract. Explicit close/pressure and armed-rollback coverage
stay in mapped `test_peer_lifecycle.gd::close`, including
`_disconnect_during_rollback` (`tests/unit/test_peer_lifecycle.gd:864-889`);
the new case adds a three-peer HALT timeout witness for reason 255 and pins
lifecycle-disabled session close returning `WRONG_STATE` while still
terminating with no Goodbye.

The new 382-assertion
[`disconnect_shutdown` case](../tests/unit/test_endpoint_lifecycle.gd) checks
the 45-byte kind-9 wire at reasons 0/7/255 and rejected -1/256, exact header
fields, body length, truncations 0/43/44, trailing byte, wrong body lengths and
raw reason 255; close rejection of unconfigured/disabled/initializing/
synchronizing/mismatched/terminated states and invalid clocks/reasons, exact
three packets and identity, terminal flag/event/clock/send clock, exact method
presence (`Object.disconnect` true; pinned-specific methods false),
outbox-pressure `BACKPRESSURE` with committed terminal cause and terminal gates;
receive/source/header/connection/decode precedence and atomic refusals;
disabled and enabled state behavior including explicit `L.Options.enabled =
false` configure/close/receive and absent lifecycle status keys; running
Goodbye reason 0 and interruption resume-before-disconnect reason 255 with no
reply; timeout equality/immediate termination/no shutdown window/no timeout
Goodbye; lifecycle-enabled running peer-session close invalid-clock/reason
preservation, successful close with three reason-7 Goodbyes and repeated
`TERMINATED`; lifecycle-disabled session close refusing `WRONG_STATE` while
still terminating with no Goodbye; and session termination goodbyes with reason
255. Mapped cases are `test_endpoint_lifecycle.gd::{disconnect_shutdown,
checksum_goodbye, capacity, strict_timers}`, `test_protocol_events.gd::event_surface`,
`test_peer_lifecycle.gd::close` and `test_protocol_codec.gd::{golden, truncation}`;
`malformed` does not patch kind 9 and is not mapped. Focused and mapped runs at
seed 1701 pass twice per pin (two fresh processes per invocation): focused
`disconnect_shutdown = 382` assertions per repeat; mapped 38 suite-case records
(11 endpoint, 1 event, 17 peer, 9 codec) total 11694 assertions per repeat with
0 failures (`checksum_goodbye=14`, `capacity=80`, `strict_timers=23`,
`event_surface=252`, `close=609`, `golden=78`, `truncation=1137`).
Thirty-four targeted production mutants across `input_endpoint.gd`,
`endpoint_lifecycle.gd`, `protocol_codec.gd`, `protocol_validation.gd` and
`peer_session.gd` each fail named assertions (`TOTAL 34 SURVIVED/0`, restore
clean; `progress/session-783-mutants.log`); two aliases are recorded
equivalent (the unreachable inner lifecycle-disabled dispatch guard at
`input_endpoint.gd:209-211` and the 1-byte signed reader flag at
`protocol_codec.gd:248`). See the
[inventory scope](reference/INVENTORY.md#scoped-disconnect-goodbye-and-shutdown-lifecycle-audit).

### Quality, RTT and frame-advantage divergence

The pinned endpoint in `src/network/protocol/mod.rs`
(SHA-256 `0e9f53032736ac9823f2ce22b59b3056ac8cc0f8667aef68c3f2cc3cd14d9e49`)
defines `QualityReport { frame_advantage: i16, ping: u128 }` and
`QualityReply { pong: u128 }` in `src/network/messages.rs:178-198`,
with 18/16-byte bodies (`messages.rs:789-790`), kind mapping 1364-1371 and v6
codec variants 4/5 (`codec.rs:1748-1754`). `codec.rs:2433-2450` is the 30-byte
`quality_report` golden fixture; the 28-byte `quality_reply` expected bytes are
`wire_golden_v6.rs:41-44` (constants at 37-44). Round-trip and arbitrary-value
coverage is at `codec.rs:2662-2669,3146-3155`. The Kani comment at mod.rs:13010
still calls the field `i8`; the struct, signed read (`read_i16`) and property
confirm `i16`.

Pinned `ping_epoch_base` is the construction clock (mod.rs:1067), and
`ping_millis` (mod.rs:1114-1124) uses `saturating_duration_since` and floored
`as_millis()`, so a clock reading at construction starts at zero, a reading at
or before the construction baseline saturates to zero, and a backward step
remaining above the baseline still reports the positive elapsed time from it.
Tests 9237-9248 and
9250-9267 pin zero start and exact integer milliseconds; 9270-9286 checks only
real-clock monotonic ordering. `poll` checks the strict quality interval
(1764-1769) before the strict keepalive interval (1771-1776), so a due report
refreshes `last_send_time` and suppresses keepalive. `send_quality_report`
(2417-2437) stamps `ping_millis()`, clamps `local_frame_advantage` to i16 and
queues one report. The datagram scope owns `queue_message`'s counters and send
clock (2439-2496); see
[the datagram divergence](#datagram-budget-and-message-accounting-divergence).
No pinned direct unit test targets `send_quality_report`'s poll cadence
upstream; that ordering remains source-observed. Locally the deterministic
`test_endpoint_lifecycle.gd::quality_cadence` (124 assertions per repeat) pins
three steady-state intervals from a nonzero injected origin: strict equality
sends nothing and preserves both timers, +1 us sends exactly one quality
report and refreshes quality/send clocks so the next due edge moves, tokens
floor `(now_us - origin) / 1000` with zero high half, advantage clamps at
+36000 to 32767 and -64000 to -32768 while status keeps raw values, keepalive
cadence stays independent with equality silence and +1 us sends, a due quality
report suppresses an overdue keepalive and keepalive resumes afterward, quality
intervals 0/-1/999 are rejected and 1000 accepted, and disabled or
synchronizing endpoints emit no lifecycle controls. Two targeted
`endpoint_lifecycle.gd` mutants (strict `>` to `>=` and removing the quality
timer refresh) fail 18 and 15 named assertions. `handle_message` admits
quality bodies only in Running (2609-2637; dispatch 2562-2563), and test
5091-5167 includes report and reply with no synchronizing side effects.
Admitted receive liveness refresh and
resume-before-dispatch ordering stay with the
[running liveness audit](reference/INVENTORY.md#scoped-running-liveness-audit);
pre-filter receive accounting stays with
[the datagram divergence](#datagram-budget-and-message-accounting-divergence).

`on_quality_report` (3168-3172) sign-extends `frame_advantage` into `i32` and
queues one `QualityReply` with the report ping verbatim; test 6797-6827 pins
5 and ping 12345. `on_quality_reply` (3175-3181) resolves RTT statelessly as
`ping_millis().saturating_sub(body.pong)`; tests 9289-9307 and 9310-9325 pin
exact integer milliseconds and a `u128::MAX` pong as zero. `network_stats`
(1161-1203) and `peer_metrics` (1205-1229) expose RTT/skew gauges; their
public obligation stays with
[quality RTT observation](reference/parity-ledger.json) and the
[pacing and network statistics audit](reference/INVENTORY.md#scoped-pacing-and-network-statistics-audit),
as does TimeSync's `average_frame_advantage` (1649-1651). These bounds and
defaults are also summarized in the
[peer timing contract](peer-lifecycle.md#timing-and-interruption).

Pinned `update_local_frame_advantage` (mod.rs:1126-1159) returns void: it
checks NULL local/remote frames first (1127-1130), then reports a violation and
returns for invalid frames (1132-1139), so an invalid local frame with a NULL
remote returns silently. It computes `(round_trip_time / 2) * fps / 1000` with
checked operations and `i32::try_from` saturating to `i32::MAX` (1144-1150),
clamps remote frame addition at `i32::MAX` (1151-1155), and stores saturating
remote minus local (1158). Tests `update_local_frame_advantage_with_null_frames`
(8258-8269) and `prop_null_frame_in_frame_advantage` (11987-12018) cover the
NULL guards (the latter with bounded RTT), and
`update_local_frame_advantage_saturates_peer_influenced_rtt` (8272-8288)
covers `u128::MAX` RTT saturation at `i32::MAX`.
`update_local_frame_advantage_reports_invalid_local_frame` (5319-5333) only
calls `update_local_frame_advantage(Frame::new(-2))` with no observer or
assertion, so the `report_violation!` path at 1132-1139 is source-observed.
Kani mirrors 12990-13002 (`i32::saturating_sub`), 13005-13035 (stale `i8` cast)
and 13039-13073 (boolean NULL guard) are standalone identity mirrors, not
production-call evidence, and do not establish invalid-frame reporting or RTT
saturation.

Local FRGP v3 is a reviewed intentional divergence. Kinds 5 and 6
(`protocol_types.gd:11-24`) use the 44-byte FRGP v3 header (which includes the
little-endian u32 body length at offset 40-44, `protocol_codec.gd:9,36`) plus
18 report bytes (signed little-endian i16 advantage at 44-46 plus 16-byte token
at 46-62) or 16 reply token bytes at 44-60
(`protocol_codec.gd:164-168,239-243`). Exact packets are therefore **62** bytes
for a report and **60** for a reply; `quality_token` (111-115) accepts only
those exact lengths/kinds. `protocol_validation.gd:96-99` requires a 16-byte
token and -32768..32767 report advantage, else returns -1 and encode reports
`INVALID_MESSAGE`; decode rejects wrong body lengths, token widths and trailing
bytes as `INVALID_PACKET`. Tests in the new case cover signed i16 round trips at
both extremes and rejection outside range, full token echo and malformed wire
atomicity.

Local clock origin is the injected `begin(now_us)` (`input_endpoint.gd:113-123`;
`endpoint_lifecycle.gd:30-35`), not endpoint construction. `Lifecycle.poll`
(45-68) checks quality strictly after its interval (47), floors elapsed
microseconds to integer milliseconds (51), encodes a 16-byte signed-64 token
with zero high half (`38-42`), clamps report advantage to -32768..32767 (54),
refreshes both quality and send clocks (56-57), and checks keepalive strictly
after its interval (58-60). `input_endpoint.gd:126-163` invokes it only while
the handshake is running and commits atomically (`590-612`). `receive`
(`162-216`) gates clock/source/decode/identity/connection/lifecycle/state
before Running dispatch; `Lifecycle.receive_control` (`endpoint_lifecycle.gd:78-129`)
refreshes liveness and emits `network_resumed` before dispatch (71-75, 79).
A quality report assigns signed `remote_frame_advantage` and queues exactly one
reply with the verbatim token (81-85). A quality reply floors current elapsed
ms, decodes the low/high u64 halves (92-94), maps a nonzero high half or
negative signed low half to a value above the clock so RTT becomes zero
(94-96), and stores `max(0, millis - pong)` (96); for representable low-half
values this matches pinned saturating u128 subtraction. Local rejects any
clock rewind with `INVALID_ARGUMENT` instead of saturating a pre-baseline
reading to zero.
Refusals (initializing, synchronizing discard, mismatched synchronizing,
lifecycle-disabled running, terminated, wrong source/header identity/connection,
decode failure) preserve status/outbox/events/transitions/sink; outbox-pressure
reply refusal returns `BACKPRESSURE` atomically and retries after draining.
The strict timer boundary itself stays with the
[running liveness audit](reference/INVENTORY.md#scoped-running-liveness-audit)
and ledger scope `idle-control-timers`; this scope adds the token/clamp/reply
divergence plus deterministic steady-state cadence coverage.

Local `update_local_frame_advantage` (`input_endpoint.gd:623-637`) returns an
integer code: BUSY during a receive callback, WRONG_STATE when the lifecycle is
disabled/unconfigured/terminated, INVALID_FRAME for a non-integer or
out-of-range frame, and OK preserving advantage for NULL local or remote
frames. It validates the local frame before the NULL-remote early return, so an
invalid local frame with NULL remote returns `INVALID_FRAME` where pinned
returns silently. It floors `round_trip_time_ms / 2`, multiplies by local fps
and divides by 1000 with a pre-multiplication threshold that saturates delta at
`2147483647`, clamps remote frame to `2147483647`, and stores `clampi(remote -
local, -2147483648, 2147483647)`. The final clamp is equivalent on reachable
valid frames because the difference cannot exceed ±2147483647. Pinned method
names `send_quality_report`, `on_quality_report`, `on_quality_reply`,
`ping_millis` and `network_stats` are absent locally while
`update_local_frame_advantage` exists. This scope drives the timing, clock and
lifecycle status keys it reads (`last_quality_us`, `last_send_us`,
`last_recv_us`, `clock_origin_us`, `interrupted`, timing gauges, etc.) and
checks absent `network_stats`; `disconnect_shutdown` asserts absence of the 13
lifecycle keys on lifecycle-disabled endpoints, while the enabled 33-key shape
is asserted by `test_input_endpoint.gd::datagram_budget_accounting`
(3838-3846), outside this scope's mapped suites. The new 517-assertion
`quality_rtt_advantage` case pins wire (including same-length wrong-kind
`quality_token` rejection), timer/clamp, signed receive and single
reply, refusal matrix, resume ordering, pressure retry, stateless RTT across
wide/signed tokens and rewind, BUSY/WRONG_STATE/invalid/NULL guards, fps-60 RTT
boundaries 32/33/34/50/99/100, i32 delta saturation, remote clamp with nonzero
local frame and upper advantage saturation. Mapped cases are
`test_endpoint_lifecycle.gd::{quality_rtt_advantage, quality, pacing,
strict_timers, capacity}`, `test_peer_lifecycle.gd::{statistics,
pacing_aggregate}` and `test_protocol_codec.gd::{golden, truncation}`;
`malformed` does not patch kinds 5/6 and is not mapped. Focused and mapped runs
at seed 1701 pass twice per pin at two fresh processes: focused
`quality_rtt_advantage = 517`. The three mapped suites run 44 suite-case
records (13 endpoint, 19 peer, 12 codec) with all cases (including unmapped ones
such as `malformed`), totaling 30233 assertions per repeat with 0 failures
(endpoint 4252, peer 19868, codec 6113); the nine ledger-mapped `port_test_ids`
are a subset totaling 1935 assertions per repeat. Thirty-six targeted
production mutants across `endpoint_lifecycle.gd`, `input_endpoint.gd`,
`protocol_codec.gd` and `protocol_validation.gd` fail named assertions
(`TOTAL 36 SURVIVED/0`; restore clean; `progress/session-784-mutants.log`),
including removal of the `packet[6] != kind` check in `quality_token`
(`protocol_codec.gd:113`), with two equivalences recorded separately. The new
ledger scope is `intentional-divergence`/`divergent` and adds no supported
identity; the ledger-derived coverage supported-identity count remains 84/84.
See the
[inventory scope](reference/INVENTORY.md#scoped-quality-rtt-and-frame-advantage-audit).
