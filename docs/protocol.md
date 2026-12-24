# Godot protocol codec v1

The [GDScript codec](../addons/fortress_rollback/protocol/protocol_codec.gd)
serializes bounded messages for fixed rosters of 2–8 players. It provides the
byte boundary for [fixed-membership sessions](peer-session.md). The peer
endpoints own synchronization, retransmission, acknowledgements, timeouts and
remote input acceptance.

The GDScript codec and the native backend use separate wire formats. The native
backend uses the pinned Fortress protocol v6. The
[upstream fixture inventory](reference/INVENTORY.md#scoped-wire-fixture-audit)
records which upstream layouts are active and which are retained for rejection
checks.

Every integer uses fixed-width little-endian encoding. No Variant,
JSON, float, engine object serialization or compressed input encoding occurs.
Unsigned 64/128-bit identities, tokens, digests and checksums remain exact
byte arrays; never convert them to signed integers or JSON numbers.

## Public API

Import `protocol_codec.gd` and `protocol_types.gd`. The types script defines
`Message`, `Config`, `Limits`, `Status`, `Result`, `Kind` and `Code`.

| Operation | Result |
| --- | --- |
| `encode(message, limits)` | `Result.code`, owned `Result.bytes` on success |
| `decode(packet, limits)` | `Result.code`, owned `Result.message` on success |
| `decode_encoded(encoded, limits)` | Decodes bytes from a successful `encode` result; a failed encode code is returned unchanged and no bytes are decoded |
| `semantic_projection(message, limits)` | `Result.code`, owned `Result.projection` fields for layout-independent oracle comparison |
| `encode_config(config, limits)` | Canonical owned configuration bytes |
| `configuration_matches(first, second, limits)` | True only for valid, byte-equal configurations |

Public boundary arguments deliberately accept `Variant` to reject wrong types
with `INVALID_TYPE` instead of producing an engine conversion error. Records
and their fields are typed; callers construct the appropriate records first.
Errors return empty bytes and a null message. Failures do not mutate input
records, packets or limits. All successful output bytes and decoded fields
own their storage. Encoding observes the record at call time and retains no
references to it after returning.

`Limits` must explicitly match the roster cardinality and fixed input width.
Defaults are 2 players, one-byte inputs, 128 input frames and 65536 packet
bytes. Hard ceilings are 8 players, 65536 input bytes per player, 65535 frames
per input packet and 1048576 packet bytes. Packet capacity must be at least
44 bytes. The actual encoded message must fit the configured packet cap;
not every combination of individually valid maxima can fit one packet.
Applications split redundant input history into complete bounded packets.

Optional `expected_session_id` (16 bytes), `expected_sender_id` (8 bytes) and
`expected_connection_id` (8 bytes) reject mismatches with `IDENTITY_MISMATCH`.
An empty expectation disables that check for setup/offline inspection.
Production receive paths must supply the active session/connection and the
transport-attributed sender. These identities are opaque; the codec accepts
all bit patterns, including zero. Allocation of fresh identities and mapping
roster slots to authenticated transport senders belong to the endpoint.

## Envelope

| Offset | Field | Width |
| --- | --- | --- |
| 0 | ASCII `FRGP` | 4 bytes |
| 4 | Layout version, exactly 3 | u16 |
| 6 | Message kind | u8 |
| 7 | Flags, exactly 0 | u8 |
| 8 | Session identity | 16 bytes |
| 24 | Sender identity | 8 bytes |
| 32 | Connection incarnation identity | 8 bytes |
| 40 | Payload length, excluding header | u32 |
| 44 | Payload | Declared length |

The header length is 44 bytes. The declared payload must consume the complete
packet. Unknown versions, kinds, flags and trailing bytes are rejected.
Layout-version agreement is separate from the synchronization payload's
minimum semantic compatibility version. The codec preserves all u8 semantic
versions so the endpoint can diagnose incompatibility. Layout version 2 adds
`queue_capacity` to the configuration and `max_packet_bytes` to synchronization
messages, so version 1 peers are rejected. Layout version 3 adds the
coordinated drop barrier's survivor roster digest as a trailing bounded u64 of
every barrier payload, so version 2 peers are rejected and a mixed-layout
mesh can never negotiate. No
fallback negotiation is implemented.

## Message payloads

Fields appear left to right, without padding. `i32 frame` accepts
`0..2147483647`; nullable frames additionally accept `-1`. Other negative
values are invalid. A checksum frame and an input start frame are never null.

| Kind | Name | Payload |
| --- | --- | --- |
| 1 | `SYNC_REQUEST` | token[16], min_compat_version:u8, features:u32, configuration, config_digest[8], max_packet_bytes:u32 |
| 2 | `SYNC_REPLY` | Same layout; token echoes the request token |
| 3 | `INPUT` | start_frame:i32, ack_frame:i32, frame_count:u16, player_count:u8, players[player_count], status_count:u8, statuses[status_count], data_length:u32, data[data_length] |
| 4 | `INPUT_ACK` | ack_frame:i32, nullable |
| 5 | `QUALITY_REPORT` | frame_advantage:i16, token[16] |
| 6 | `QUALITY_REPLY` | token[16], echoes report token |
| 7 | `CHECKSUM_REPORT` | frame:i32, checksum[16] |
| 8 | `KEEP_ALIVE` | Empty |
| 9 | `GOODBYE` | reason:u8 |
| 10 | `FLOOR_REQUEST` | round_seq:u32 |
| 11 | `FLOOR_REPLY` | round_seq:u32, count:u8, floors[count]:i32, nullable |
| 12 | `DROP_BARRIER` | phase:u8, stage:u8, reason:u8, reserved:u8, coordinator:u16, coordinator_generation:u16, operation:u32, target_set_digest:u64, cut:i32, nullable, bound:i32, nullable, available_through:i32, nullable, cut_digest:u64, chunk_index:u16, chunk_count:u16, witnessed:u8, reserved:u8, target_bytes:u32, target_bytes[target_bytes], value_bytes:u32, value_bytes[value_bytes], participants_digest:u64 |

The codec preserves all u32 feature masks for endpoint agreement checks.
Input flights carry the same semantics the pinned upstream gives them: the
receiver decodes each flight against the row one frame before its
`start_frame` (the zeroed seed when nothing has arrived yet), so a flight
whose reference row was never held stages nothing and re-acks the receiver's
high-water — its piggyback acknowledgement and status merge are still
consumed. An endpoint that stages past a missing reference acks frames the
source never verified, and the mesh's acknowledged prefix diverges under any
withheld-then-released schedule (the wrap-flood delay corpus caught exactly
this; `test_input_endpoint.gd::reference_skip` pins it).
The retained-history drop tier uses feature bit `1`; bounded donor transfer adds
bit `2`. Player sessions enabling `CONTINUE` now require both bits before gameplay.
Upgrade all match participants together. Other unknown local bits are refused.
Parsing a feature bit does not enable its behavior. `GOODBYE.reason` preserves
all u8 values; policy maps known reasons and handles unknown reasons explicitly.

`DROP_BARRIER` carries the coordinated drop of a departed peer. Its phase is
`1` for the prepare, `2` for a survivor's report, `3` for the backfill of the
frozen value, `4` for the commit and `5` for the abort. Its stage is `1` for
an inventory report, `2` for a certificate and `3` for the committed
acknowledgement. Stage `5` selects historical transfer: PREPARE names the donor
and plan; BACKFILL carries historical chunks. The operation identity names the coordinator slot, the
coordinator's connected era, the operation sequence and the digest of the
target set; an older identity never joins the agreement. The cut is the frame
the sender proposes or accepts, the bound is the oldest frame the sender can
still freeze and `available_through` is the frame through which the sender
still retains the departed slot's inputs. The target list names the departed
peer's slots in increasing order, each with its connected era, and the value
bytes carry one bounded chunk of the frozen value during BACKFILL.
INVENTORY and READY reports instead carry an exact retained-history inventory:
u8 version `1`, u8 target count, then ordered `(slot:u8, from:i32, through:i32)`
rows. `(-1, -1)` means unavailable history. There are at most eight rows (74 bytes);
an interval spans at most the agreed queue capacity plus one reclaimed frame.
Report-phase messages carry the sender's departure attestation in the first
byte of the former reserved trailer: `1` when its own endpoint for the target
latched a departure (the silence flag or a terminated endpoint) and `0`
otherwise. INVENTORY and READY consume that attestation; the other report
stages carry `0` there, as does every non-report phase. Any other value fails
the decode. The attestation is a Godot-side extension;
the pinned source's coordinated-drop tier carries no such field, so
pinned-source comparisons stay bound to their recorded boundaries and do not
project it. A peer built before this field reads the trailer as one reserved
`u16` and decodes a zero-attestation report unchanged; it refuses a report
whose attestation is `1`. The wire therefore offers no version gate, and a
session must upgrade all participants together instead of relying on packet
rejection.
INVENTORY's `chunk_count` advertises its safe historical payload budget in 16-byte
units (1–64). READY retains the original interval's start and covers every original
receipt plus the cut; a completed donor transfer may extend its end. Unknown,
incomplete, conflicting or insufficient inventories cannot authorize COMMIT.

A stage-5 PREPARE keeps the operation identity, uses `bound` as the first missing
frame and `cut` as the last, and carries `(donor_slot:u8, chunk_bytes:u16)`.
The selected donor must be a surviving roster member. Stage-5 BACKFILL repeats
that range, names the donor in `available_through` and carries an indexed byte
slice of frame-major, target-ordered inputs. Every chunk has the exact planned
length and count. At most 64 chunks of at most 1024 bytes are retained; arbitrary
byte boundaries support inputs wider than a chunk. This plan is immutable for
the operation. Its `cut_digest` also announces the final candidate once available;
a separate candidate packet cannot take the donor's publication slot. Data arriving
before its plan is ignored and recovered by retry. The barrier is a Godot-scoped
tier. The pinned source keeps its coordinated drop in a different byte layout.
The codec fixtures include a witnessed inventory report, a donor plan and a
history chunk for the Godot layout.

An input packet carries at least one complete frame and one slot. `players`
contains strictly increasing, unique slot indices in the fixed roster.
Data is frame-major, then listed-player-major, with `Limits.input_width` bytes
per player sample. Its length must equal
`frame_count * players.size() * input_width`; no partial sample is accepted.
The last included frame may reach 2147483647 but cannot overflow it.
`ack_frame` is the peer's cumulative receipt acknowledgement, independent of
the packet's input start; `-1` means no acknowledged frame.

Every input carries exactly one status for every roster slot, in slot order.
A status is `disconnected:u8` (exactly 0 or 1), `last_frame:i32` (nullable),
`epoch:u16`, totaling 7 bytes. The epoch survives encoding unchanged.
A floor reply likewise requires exactly one nullable frame for every slot.
Codec success does not authorize a status transition, a floor advance or a
slot's input: freshness, ownership, duplicate/reordered data, ACK bounds,
round sequence and lifecycle checks remain endpoint responsibilities.

## Events

Protocol endpoints publish owned event dictionaries with a lowercase `kind`.
The handshake emits `synchronizing` (`total`, `count`, `total_requests_sent`,
`elapsed_ms`), `synchronized`, `sync_timeout` (`elapsed_ms`) and `incompatible`
(`reason` with `field`, `ours` and `theirs`). The input endpoint emits
`network_interrupted` (`disconnect_timeout_ms`), `network_resumed`,
`disconnected` (`reason`), `inputs_received` (`start_frame`, `frame_count`),
`input_failed` (`frame`), `checksum_received` (`frame`, `checksum`),
`drop_barrier` (the complete barrier payload) and the reserved fatal
`event_capacity_exceeded` (`terminal_cause`). `inputs_received` summarizes the
newly staged contiguous rows from one accepted packet; a replay that adds one
frame reports only that frame. Accepted rows reach the retention callback and
status gossip stays in endpoint state.

A peer session adds `peer` to published endpoint events and consumes
`checksum_received` and `drop_barrier` internally. It also publishes
`wait_recommendation`, `input_delay_recommendation` and `goodbye_backpressure`
diagnostics; a retained fatal event can gain `close_failures`.

Event queues are bounded. Drain them every service turn; a drain consumes each
event once and returns owned values. A lifecycle-enabled endpoint that
overflows publishes the reserved fatal `event_capacity_exceeded` diagnostic
(`terminal_cause`) and terminates that endpoint. Without lifecycle options, the
same overflow returns `BACKPRESSURE` without a fatal event, so the caller must
drain and retry. A peer session terminates the fixed-membership match on
overflow and publishes the fatal capacity diagnostic only when it has not
already retained a different fatal cause.

A remote Goodbye and a local close both map to `disconnected` with integer
reasons; a timeout uses `"timeout"`. The [protocol event
audit](reference/INVENTORY.md#protocol-event-variants) records the pinned
`Event<T>` mapping and the reviewed representation differences: internal
per-player input events become user-visible summaries, renamed or extra fields,
integer goodbye reasons, no string formatter and additional endpoint
diagnostics.

## Canonical configuration

| Field | Encoding | Accepted values |
| --- | --- | --- |
| player_count | u8 | 2–8, independently of the local player's configuration |
| input_width | u32 | 1–65536, independently of the local input width |
| fps | u32 | 1–4294967295 |
| max_prediction | u16 | 0–128 |
| input_delay | u16 | 0–65535 |
| desync_interval | u32 | 0 disables detection; otherwise positive |
| input_format | u32 | Positive application input format version |
| snapshot_format | u32 | Positive application snapshot format version |
| checksum_algorithm | u32 | Positive application checksum algorithm identifier |
| queue_capacity | u32 | 2–65536; must equal the session `queue_capacity` |
| neutral_input | input_width bytes | Exact width, owned bytes |
| roster | player_count × 8 bytes | Slot-ordered peer identities |

The projection contains kind, identities and exactly the fields relevant to that
kind. Wide byte fields use lowercase hex strings; bounded numeric fields stay
integers. Slots/statuses/floors retain array order. Returned nested arrays and
dictionaries are newly constructed; no record storage is exposed.

The fixed configuration part is 33 bytes. Roster entries can repeat because one endpoint
may own several player slots. Transport identities are never renumbered during
a live session. The input width uses u32 so the local engine's supported
65536-byte input domain remains representable.

Handshake dimensions are bounded before reading variable bytes, then compared
by the endpoint. This allows player-count and input-width mismatch events.
Gameplay input/status/floor geometry still uses the agreed `Limits` values.

`config_digest` is an opaque application-supplied 8-byte compatibility digest
for additional game agreement beyond these explicit fields. It is preserved
without hashing, integer conversion or inferred authentication. The endpoint
must compare both canonical configuration bytes and this digest, alongside
version/features and a matching echoed token, before declaring synchronization.
Equal digests do not replace exact comparison of the explicit configuration.

`max_packet_bytes` (44–1048576) is the largest packet the sender accepts. Peers
may differ: each endpoint sizes input batches to fit the smaller of its own
limit and the smallest limit in the remote's accepted replies.

The codec validates representation and bounds; it does not declare a peer's
configuration agreed or a cryptographic checksum valid.

The [`arbitrary_bytes` case](../tests/unit/test_protocol_codec.gd) adds a
fixed-seed deterministic corpus of short, header-shaped, length-edge and
INPUT-shaped packets under bounded limits, including supported-version,
supported-kind, zero-flag envelopes for every malformed declared-length mode.
Every decode returns a typed code, accepted packets re-encode byte-identically,
and rejected results own no payload. Real `FortressInputEndpoint` samples cover malformed bytes plus
codec-valid INPUT envelopes refused for wrong slots, wrong connection,
unsupported status or conflicting history; every refusal leaves endpoint
state, outbox, events and transitions unchanged. The Rust libFuzzer wrapper
remains a development-only tooling obligation (#30/#34).

## Bounded parsing

Packet size is rejected before a packet copy or reader is allocated. Writers
validate records and compute exact payload size before allocating output.
Readers check every primitive and byte slice against remaining bytes. Variable
counts are compared with configured bounds before constructing collections:
config width/cardinality before neutral/roster bytes; player/frame counts before
input bytes; status/floor counts before records. A declared input byte count
must match complete sample geometry before copying. All arithmetic operands
are capped so products remain within signed-64 range. Malformed prefixes,
invalid flags, reserved sentinels and excess bytes return typed errors without
assertions or partially decoded records.

## Pinned source audit and scope

The semantic reference is Fortress
`25e8020d1a5fd40c4f16b37f97b5ec5329a8566d`, particularly
`src/network/messages.rs` and the bounded decoder in `src/network/codec.rs`
(SHA-256 `541ecdd64e20e23fe21c6e7df3cc52b2f5adc03bcf88749e759ed2cb6b7ece43`).

| Pinned family | Godot v1 decision |
| --- | --- |
| Header sentinel/version/flags/conn_id | Explicit Godot header, plus session and sender; connection identity widened to opaque 8 bytes |
| SyncRequest/SyncReply | Preserve challenge/echo, minimum compatibility, features, configuration and wide digest; injected challenge widened to 16 bytes |
| SessionConfigBlock | Preserve player count/input width/fps/prediction/desync interval; add delay, game formats, queue capacity, neutral bytes and ordered roster |
| Input/InputAck/ConnectionStatus | Preserve input start, cumulative ACK and every roster status including epoch; complete uncompressed samples replace Rust compressed bytes |
| QualityReport/QualityReply | Preserve signed i16 advantage and full 128-bit ping/pong token |
| ChecksumReport | Preserve full frame domain and u128 checksum bytes |
| KeepAlive/Goodbye | Preserve empty keepalive and u8 terminal reason |
| FloorRequest/FloorReply | Preserve u32 round sequence and all nullable roster floors |
| DropPrepare/DropReport/DropBackfill/DropCommit/DropAbort | Deferred coordinated graceful-drop tier; the Godot scoped `DROP_BARRIER` kind carries its own layout |
| JoinRequest/StateSnapshot/StateSnapshotAck/ReactivateSlot/ReactivateSlotAck/JoinCommitted/JoinAborted | Deferred snapshot transfer, hot join and reactivation; unknown kinds rejected |

Floor/status representation does not advertise recovery or coordinated drop
support. The first session tier terminates on unrecoverable history loss and
keeps a fixed roster. Compression, fragmentation/snapshot transport, spectators,
hot join and transparent recovery remain outside this codec release.

[Independent golden fixtures](../tests/fixtures/protocol/golden.json) encode
all twelve kinds with a separate Python fixed-width layout. The
[codec suite](../tests/unit/test_protocol_codec.gd) checks those bytes, ownership,
malformed prefixes/counts, negotiated bounds and semantic field preservation.
Runtime endpoint integration and supported native/browser release validation
remain separate roadmap gates.

## Translated rejection controls

The pinned `src/network/codec.rs` controls below define semantic rejection
classes; Godot tests translate them into this layout instead of passing Rust
bincode packets to a different decoder.

| Pinned control | Godot boundary |
| --- | --- |
| `decode_message_rejects_every_truncated_handshake_field` | Every shorter prefix of each supported packet fails |
| `decode_message_rejects_every_invalid_v2_header_before_body_decode` | Bad magic, version, flags and unknown kind fail |
| `decode_message_rejects_input_bytes_length_that_exceeds_packet_bytes` | Data count must match complete sample geometry and remaining packet bytes |
| `decode_message_rejects_negative_connection_status_frame` | Status frame less than -1 fails |
| `decode_message_rejects_negative_floor_reply_frame` | Floor frame less than -1 fails |
| `decode_message_rejects_negative_checksum_frame` | Any negative checksum frame fails |
| `decode_message_allows_null_connection_status_and_floor_frames` | Nullable fields preserve -1 |
| `decode_message_accepts_maximum_frame_for_all_d12_fields` | Signed-i32 maximum frame is preserved |
| `decode_message_rejects_trailing_bytes` | Envelope/body must consume exactly the packet |
| `decode_message_recognizes_disabled_hot_join_discriminants` | Pinned hot-join discriminants have no local equivalents; local 10..12 are floor/drop and kinds outside 1..12 are rejected |
| `classify_wire_bytes_uses_stable_reject_precedence` | Local decode returns exact typed codes instead of a diagnostic classifier |
| `decode_message_rejects_vec_length_that_exceeds_packet_bytes` | Every variable count is checked against remaining bytes and configured bounds before copying elements or allocating |
| `frame_decoder_accepts_every_single_split_of_prefix_and_payload` | Not applicable: datagrams have no stream length prefix or frame reassembly |
| `depth_limited_decode_rejects_beyond_limit_accepts_below` | Excluded: game state is opaque bytes and is never recursively deserialized |
| `every_protocol_v6_variant_has_immutable_exact_bytes` | All 23 pinned v6 packets are refused and never reach endpoint state |

Godot never accepts a pinned v6 packet. [The pinned v6 fixture](../tests/fixtures/protocol/pinned_v6.json)
copies all 23 exact byte arrays with the source revision, source digest and a canonical content
digest. `scripts/reference/test_pinned_v6_fixture.py` verifies that digest and compares every byte
to the pinned `wire_golden_v6.rs`. The reference-baseline job sets
`FORTRESS_REQUIRE_PINNED_SOURCE=1`, so a missing source fails there; the contracts job runs the
digest and skips the source comparison. `bounded_wire_admission` requires
every raw packet to return `INVALID_PACKET`; the source checks the minimum header and magic before
body decode (`protocol_codec.gd:49-55,71`). With the magic substituted, the case requires the local
version fence, and it leaves endpoint status, outbox, events and transitions unchanged. The same case
pins the decode error taxonomy and the encode invalid-message/OK paths, every variable-length count
fence, nullable and maximum frame domains, canonical re-encode and hostile packet-size boundaries. The pinned stream
`FrameDecoder` and its 64 MiB stream cap, and the serde recursion-depth fence,
have no local runtime path because the Godot transport is datagram-oriented and
its state is opaque caller-owned bytes. The diagnostic classifier likewise has
no local equivalent; callers receive typed decode codes directly.

Rust's default `Input.start_frame = -1` with empty bytes is representable there,
but the supported pending-input/nudge send paths supply actual complete frames.
Godot v1 deliberately requires positive frame count and nonnull start. ACK-only
and keepalive traffic have dedicated kinds. This restriction is not a claim of
whole-library parity or drop/hot-join support. Independent semantic fixtures
and the projection distinguish field preservation from mere byte roundtrip.
