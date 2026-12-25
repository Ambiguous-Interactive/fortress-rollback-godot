# Upstream source inventory

The [parity ledger](parity-ledger.json) is a reproducible **source-family discovery
baseline and reviewed applicability record**, advancing [B2 / issue 13](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/13).
All 401 classified source families carry a reviewed decision (see the
[completed source applicability audit](#completed-source-applicability-audit));
45 families remain explicitly deferred to owning issues and still block release.
Executed port coverage is a separate gate: release certification requires
passing receipts and coverage bundles, not ledger decisions alone.
The pinned Fortress revision is `25e8020d1a5fd40c4f16b37f97b5ec5329a8566d`.

The snapshot contains 741 upstream files, including hidden files, and 401 classified
source/documentation/verification families. Each file has a SHA-256 hash. Classified
records additionally bind their source revision, source identity, provisional
protected behavior, owning task/epic, and lexical discovery markers. Cargo feature
maps are extracted from every Cargo manifest without evaluating feature gates.
Formal model support includes the verification manifest and tool scripts, and
formal model files include TLA+, SMT-LIB and Lean source.

## Reproduction and drift checks

First obtain the verified archive using the reference fetch workflow. The scanner
reads the extracted cache without executing upstream code or modifying it:

```sh
python3 scripts/reference/fetch.py
python3 scripts/reference/inventory.py
python3 -m unittest discover -s scripts/reference -p test_inventory.py -v
```

The discovery check must pass against the pinned extraction. Release coverage
uses `coverage.py --release` with an audited ledger and results from actual
port suites. Scoped mappings can bind native Godot receipts, Python
unittest verdicts and the Godot-backed spectator model receipt. The [coverage verifier](README.md#coverage-certification) from
[#55](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/55)
checks the result bundle against the ledger's supported claims and requires
pinned-revision applicability decisions for an audit marked complete. The
[release qualification task](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44)
will produce these bundles.

`--root`, `--pins`, and `--ledger` allow isolated verification. `--write` creates a
new ledger only and refuses overwriting an existing file. For a reviewed baseline
upgrade, generate a separate candidate file, inspect added/removed/changed identities,
then reconcile decisions and retain retired evidence before replacing the baseline.
This tool does not silently reconcile or delete old applicability decisions.

Every file participates in drift detection, including unknown extensions and
unclassified files. Additions, deletions, renames, inline test changes and feature
changes fail verification. A rename appears as deletion plus addition; matching
semantics across a rename is a review task. Symlinks fail scanning. Classifier or
marker changes also invalidate the baseline even if source files are unchanged.
The scanner does not independently authenticate its input tree during initial
creation: the verified fetch establishes provenance; subsequent scans check exact
file contents against the committed baseline.

## Schema and limits

`inventory.files` is the exhaustive file/hash map. `inventory.records` contains
source-family records identified as `fortress:<archive-relative-path>`; source
identity is independent of line numbers. `markers` are `[kind, line, source text]`
lexical candidates. Markers discover public declarations, all Rust function names,
test attributes, property/fuzz macros, cfg/default candidates, documentation fences,
allocation references and formal declarations. Rust test candidates include
namespaced test attributes and same-line `cfg_attr` test candidates. Resolving
module paths, macro expansion, visibility, nested cfg inheritance and assertion
semantics requires a source audit.
Hashes preserve the entire file even when lexical extraction misses a construct.
Documentation fences may contain non-Rust code or intentionally failing examples.
No marker is counted as a passing test or individually reviewed contract.

`decisions` is keyed by source identity and includes status, applicability,
rationale, port test IDs and review evidence. Allowed statuses are `pending`,
`covered`, `deferred`, `not-applicable` and `intentional-divergence`. The generator
starts every decision as `pending` with `unknown` applicability and no mapped port
test IDs; the completed audit replaces those unreviewed defaults with reviewed
decisions. The ledger maps executable scopes for queues, configuration, saved state,
sync-test, handshake wire/token representation, request admission, configuration agreement, retry/timeout diagnostics, trace recorder bounds and trace event schema, input frame byte shape, input and ACK admission, protocol event variants, running peer liveness and spectator startup.
Owning tasks are conservative routing suggestions, explicitly provisional; unknown
sources stay assigned to B2 instead of disappearing. Known-failure, legacy-wire,
regression and witness artifacts keep reviewed status and provenance, including
Loom/Kani/SMT and allocation-related assets. Rust-specific execution mechanisms
are not grounds for discarding behavioral obligations.

A family decision can include a `scopes` object keyed by stable behavior
names. Each scope has its own decision, the pinned family SHA-256 and the
line numbers of discovered source markers. It inherits the family's owning
task. A coverage receipt can certify a named scope after the verifier
recreates the inventory from the archive and binds every mapped test to
executed evidence. Family review and release gates still apply.

## Scoped queue source audit

The [pinned ordinary queue audit](../input-queue.md#pinned-ordinary-queue-applicability)
records delay prefill and changes, identical and conflicting insertion, lookup,
and retained slot reuse in `src/input_queue/mod.rs`. Each scope binds the pinned
source digest and discovered source markers to named cases from
`res://tests/unit/test_input_queue.gd`. The
[coverage verifier](README.md#coverage-certification) checks those cases against
the actual receipts on Godot 4.3 and 4.7.2.

The [pinned rollback-floor audit](../input-queue.md#pinned-rollback-floor-applicability)
binds full-ring reclamation, atomic delay reclamation and contiguous retained
lookup to exact queue cases. The reclamation decision also binds the
`res://tests/unit/test_rollback.gd::global_floor` session case, which checks
recovery while one remote queue advances ahead of another.

The [pinned prediction reentry audit](../input-queue.md#pinned-prediction-reentry-applicability)
binds the skipped reentry and matching final arrival regression to an exact
Godot queue case and a pinned Rust differential schedule.

The [pinned repeat-last regression](../input-queue.md#pinned-repeat-last-regression)
binds the archived one-byte seed and its queue property to the Godot
`repeat_last_after_prune` case. Both editor coverage bundles certify the
case. The pinned differential runner compares distant reads after pruning
and ring wrap in both queue implementations.

The [pinned frozen-queue audit](../input-queue.md#pinned-frozen-queue-applicability)
binds the frozen delay no-op and transactional retained-cut lookup to separate
Godot queue cases. `certified_freeze` adds direct certified-value coverage for
`freeze_with_value`, `simulated_input` and `retained_simulated_input`. An
expert session case checks the rollback floor independently, and
`test_peer_drop_history.gd::freeze_validation_edges` pins the public session
freeze validation edges and replay tail.

The [strategy audit](../input-queue.md#prediction-strategy-applicability)
records executable repeat-last coverage and reviewed applicability for blank
prediction, custom strategies and Rust trait behavior. Both decisions are
recorded in the ledger; other freeze behavior, membership recovery, the rest of
the prediction lifecycle and formal obligations remain explicit limits in their
family decisions.

## Scoped configuration audit

The [pinned session configuration audit](session-configuration.md) traces the
six configuration sources, their effective builder defaults and feature guards.
Two native cases bind the Godot defaults and boundaries to actual Rust
observations. The ledger records the common behavior and the reviewed
differences in queue headroom, check distance, prediction cap and checksum
configuration. Other source families are reviewed in the completed audit below.

## Scoped protocol construction preflight audit

The pinned construction gate lives in `src/network/protocol/mod.rs`
(SHA-256 `0e9f53032736ac9823f2ce22b59b3056ac8cc0f8667aef68c3f2cc3cd14d9e49`) and
`src/lib.rs` (SHA-256
`4101b6c9d9532274060adb5449e4ef36bdc112b6f437b877c586df71baf99680`), both at
revision `25e8020d1a5fd40c4f16b37f97b5ec5329a8566d`.
`UdpProtocol::new` (mod.rs:882-1103) validates the sync and protocol configuration
and the disconnect timing (896-898), samples the injected or real clock (900-904),
sorts handles and validates the default input wire size before any storage is
built (906-908), maps `DesyncDetection::Off` to interval 0 while rejecting
`On { interval: 0 }` as `ConfigValueOutOfRange` with `min: 1`, `max: u32::MAX` and
`actual: 0` (909-921), narrows the five `SessionConfigBlock` fields (922-928), seeds
`Pcg32` from `ProtocolConfig::protocol_rng_seed` when present (930-931), and draws
a v1 connection id from the seeded or thread-local RNG (933-937). Only then does it
reserve the per-player status and floor caches and build the zeroed receive
reference and last-acked input (942-969).

`draw_valid_conn_id` (mod.rs:645-652) loops until `is_valid_conn_id` accepts a
draw, so rejected ids are consumed and never reused. `is_valid_conn_id`
(`src/lib.rs:310-312`) requires a nonzero value and a nonzero low 16 bits;
`next_conn_id` (`src/lib.rs:313-320`) is the feature-gated hot-join rearm step and
stays outside this scope. The pinned tests pin the shape predicate, determinism
and the no-seed fallback: `connection_id_generation_rejects_every_forbidden_shape`
(mod.rs:9332-9340) consumes `[0, 0x1234_0000]` and accepts `0xABCD_1234`;
`protocol_with_same_seed_produces_same_conn_id` (9342-9369) requires the same
seed to reproduce the same id; `protocol_with_different_seeds_produces_different_conn_ids`
(9371-9395) requires different seeds to differ; `protocol_without_seed_still_works`
(9397-9419) requires nonzero and nonzero low16 without a seed;
`protocol_conn_id_is_always_v1_valid` (9857-9873) checks 100 seeds; and
`prop_conn_id_is_valid` (11405-11421) and `prop_conn_id_deterministic` (11423-11449)
repeat the shape and determinism properties under proptest. `PartialEq for
UdpProtocol` (mod.rs:639-643) compares only `peer_addr`, so two endpoints to the
same socket address are equal regardless of handles, configuration or state;
`protocol_equality_is_by_peer_address` (8380-8406) pins equal and unequal addresses.
The local endpoint has no object value equality and no generated identity: these
are representation exclusions, not behaviour claims.

The construction-time input fence is `validate_protocol_input_wire_sizes`
(mod.rs:861-869): `validate_default_input_wire_size` (823-837) serializes
`T::Input::default()` and rejects a zero-byte encoding with
`SerializationErrorKind::InputSerializedSizeZero`; `validate_input_frame_wire_size`
(839-859) computes `input_size * player_count` with `checked_mul`, maps overflow to
`InputSerializedFrameTooLarge { frame_len: usize::MAX, max: 64 MiB }`, and rejects a
product above `rle::DEFAULT_MAX_DECODED_LEN` (`src/rle.rs:56`) with the actual length
and cap; the aggregate helper checks the received player count and the local player
count. `protocol_new_rejects_zero_byte_input_type` (mod.rs:9779-9802),
`protocol_input_frame_wire_size_rejects_frame_larger_than_decode_cap` (9804-9826)
and `protocol_new_rejects_local_input_frame_larger_than_decode_cap` (9828-9854)
execute those errors. The `input_batch_decoded_byte_limit_with_cap` helpers
(778-821) are the adjacent construction formula, but their runtime use stays with
the [input send scope](#scoped-input-send-and-retransmission-audit).

The GDScript endpoint is a reviewed intentional divergence.
[`FortressHandshake.configure`](../../addons/fortress_rollback/protocol/handshake.gd)
is the identity gate. `_valid_local` (321-335) requires a `SYNC_REQUEST` kind, a
nonzero eight-byte remote sender, a nonzero eight-byte local sender, a nonzero
sixteen-byte session, a nonzero eight-byte connection, distinct senders,
compatibility version 1, only `FEATURE_HISTORY_DROP`, a valid configuration, an
input delay within the shared queue budget, and a roster whose eight-byte
identities are all nonzero and include both senders. Any byte position may be the
only nonzero byte; there is no low-16 rule. `_nonzero` (312-319) enforces the exact
width. Configuration then encodes and decodes an owned copy with the configured
packet cap before freezing (32-35), so the 127-byte two-player request must fit the
cap. The guidance is already published in [the handshake contract](../handshake.md#api)
and its [traffic gates](../handshake.md#agreement-and-traffic-gates); this scope
maps upstream construction behaviour to that contract rather than restating it.

[`FortressInputEndpoint.configure`](../../addons/fortress_rollback/protocol/input_endpoint.gd)
is the geometry gate. After variant, configuration and option validation
(36-47), it derives the local and remote slot sets from the roster (48-56), requires
both to be nonempty, and requires the handshake packet cap to fit a complete row:
`max_packet_bytes >= 60 + max(local_slots, remote_slots) + 7 * player_count +
max(local_slots * input_width, remote_slots * input_width)` (57-61). It then
requires retained geometry to fit the configured byte budget:
`(max_pending_frames + 1) * local_width + max_received_frames * remote_width <=
max_buffer_bytes` (62-63), before invoking the handshake identity gate (64-67;
source order, not observable through the public API because every preflight
refusal returns `INVALID_ARGUMENT`).
`FortressProtocolValidation.config`
(`protocol_validation.gd:31-50`) bounds the scalar domains: 2-8 players, input
width 1-65536, FPS 1-`u32::MAX`, prediction 0-128, delay 0-65535, desync interval
0-`u32::MAX`, queue capacity 2-65536, nonzero format identifiers, neutral input
width equal to the input width, and exact roster cardinality with eight-byte
identities. `input_endpoint_types.gd:62-81` bounds the queue options: input frames
1-128, buffer bytes 1-16777216, and pending, received, outbox, event and transition
counts 1-4096.

The two new cases map those gates without reclaiming the wire, token, request,
send, ownership, capacity, datagram or configuration scopes. `identity_preflight`
(`tests/unit/test_handshake.gd`) pins the identity matrix as data rows: zero and
wrong-width remote sender, local sender, session and connection ids; equal
senders; non-request kinds; compatibility version 0/2; unknown feature bits;
zero, wrong-width, missing roster identities; high-byte-only and
free-form identities accepted; a near-miss sender differing only in an interior byte
accepted, so equality compares all eight bytes; every refusal leaving
`status() == {}` and not latching; and the request bytes preserving a free-form
session/sender/connection. `construction_geometry`
(`tests/unit/test_input_endpoint.gd`) pins the remaining config domains
(width/player/neutral/roster/FPS/prediction/delay/queue/desync/format edges),
the direct `FortressInputEndpointTypes.valid_options` table for all five
1-4096 queue bounds plus input-frame and buffer edges, configure wiring for the
outbox/event/transition bounds, the exact retained-budget boundaries 135/134 and
81/80, handshake-refusal propagation (`min_compat_version`, feature mask, zero
session/connection), max-field preservation, and refusal atomicity. The packet-cap
geometry (`185/186`, the 44/1048576 validity edges and the 127-byte minimum) and
the 175/174 send minimum remain with `datagram_budget_accounting` and
`input_send_retransmission`; the public API cannot distinguish which refusal gate
fired, so this case claims the conjunction rather than an order. The local fences
replace the pinned zero-input/64 MiB frame checks: the maximum local row is
`7 * 65536 = 448 KiB`, so the pinned 64 MiB rejection has no local runtime path,
while the 1 MiB packet cap and the 16 MiB retained budget are enforced.

Focused evidence on both pins at seed 1701: `identity_preflight` passed 108 assertions and `construction_geometry` passed 187 assertions per fresh process, with two fresh processes per invocation and two invocations per pin, 0 failures; the full `test_handshake.gd` suite passed 2438 assertions and the full `test_input_endpoint.gd` suite passed 2284 assertions per fresh process on both pins, with 18 and 20 cases. Thirty targeted production mutants failed named assertions (`TOTAL 30 SURVIVED/0`), with seven argued equivalences and two validator-defense aborts recorded separately. The
complete suites and the gate evidence are recorded in the session report. The new
ledger scope is intentional-divergence/divergent and adds no supported identity,
so the ledger-derived supported count remains 84/84. The audit's latent unchecked-result gap was fixed as #787.
`FortressProtocolCodec.decode_encoded` propagates a failed encode and returns the
decode failure, so no caller can latch an empty or non-canonical result. All three
configure paths now route the local round trip through one protected
`_decode_local` step and return `INVALID_ARGUMENT` before any state:
`FortressHandshake.configure`, `FortressInputEndpoint.configure` and
`FortressPeerSession._configure` (the history-drop path). The endpoint builds its
limits locally and latches `_limits`, `_local` and `_handshake` only after the
gate succeeds, so a refusal leaves the instance reconfigure-able.
`test_protocol_codec.gd::decode_gate` pins the gate's accepted canonical round trip,
the propagated encode code, and truncated/empty/magic/body-length refusals.
`test_handshake.gd::decode_preflight`, `test_input_endpoint.gd::decode_preflight`
and `test_peer_session.gd::decode_preflight` each use a fail-once subclass that
overrides only `_decode_local`, so the real public `configure` path proves the
`INVALID_ARGUMENT` refusal and the successful second configure. The handshake
and input-endpoint cases also assert an empty status; the peer-session
unconfigured status is a fresh status object rather than a dictionary.
A protected decode-step seam is the only test override; no production flag or static hook was added.

## Scoped snapshot and sync-test audit

The ledger binds dense snapshot retention, owned state and orderly rewind to
three sources at the pinned Fortress revision. These scopes advance
[#13](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/13),
[#27](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/27) and
[#28](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/28).

| Pinned source | SHA-256 | Behavior |
| --- | --- | --- |
| [`saved_states.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sync_layer/saved_states.rs) | `5417b2a84c8b49b5a699d8f4ceebc3f59ce3b0100a6daf496c59bd260aa0d94a` | The bounded ring maps nonnegative frames to reusable cells. The Godot history checks the stored frame and generation when exposing state. |
| [`game_state_cell.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sync_layer/game_state_cell.rs) | `0367a0bc9c5f29482eb365648be4080be420a945b590e786fe1219631914b6b1` | A successful save replaces the payload and metadata. Godot owns serialized bytes and preserves the previous slot on a failed save. Rust cells share references and can hold an absent payload. |
| [`sync_test_session.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/sync_test_session.rs) | `1a884a05029ae633c513c5adc339ab43899712123b74ea76923b1057ad9f05d2` | Sync-test issues a LOAD after the check distance and saves before the later resimulated advances. Godot publishes the new frame after the final request acknowledgement. |

With four snapshot slots and check distance two, the public expert test
reaches frame six and loads `S(4)` from the slot first used for `S(0)`.
Acknowledging a request from the first batch returns `STALE_REQUEST` and
leaves LOAD active. The complete reader restores bytes `01020304`.
The frame stays at six through every outstanding request and reaches seven
after the final acknowledgement, with bytes `01020304050607`.
Reading three of the four saved bytes and acknowledging success reports
`SNAPSHOT_FAILED` at LOAD frame four. The reader expires, the session stays
at frame six and the batch exposes no further requests.
[Expert test](../../tests/unit/test_session.gd)

```sh
python3 scripts/run_godot_tests.py --godot "$editor" --seed 1701 --jobs 4 \
    --suite res://tests/unit/test_session.gd --suite res://tests/unit/test_snapshot_history.gd \
    --suite res://tests/unit/test_driver.gd --suite res://tests/unit/test_rollback.gd \
    --results "$evidence/native.json"
python3 scripts/reference/inventory.py
```

Godot 4.3 and 4.7.2 each passed 33 cases in both fresh runs. The wrapped LOAD
case checked 145 assertions per run. A local control that accepted unread
bytes returned `OK` at the incomplete LOAD acknowledgement, then published
frame seven with five additional requests. The test rejected that run.

In the verified upstream source, the no-feature Rust library tests filtered
to `saved_states::`, `game_state_cell::` and `sync_test_session::` reported
19, 28 and 51 passes with zero failures. Reproduce with
`cargo +1.99.1 test --offline --locked --no-default-features --lib "$scope" -- --test-threads=1`
from the archive checkout for each filter. The scoped Godot evidence covers
the dense byte-backed path and its request acknowledgement.

### Sparse save mode

The pinned [SaveMode](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/config.rs#L1429)
defaults to `EveryFrame`. A P2P caller opts into Sparse with
[`with_save_mode`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/builder.rs#L774)
or the deprecated boolean setter. The
[P2P constructor](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L6247)
forces `EveryFrame` for a zero prediction window.

The [sparse refresh](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L16317)
checks the age of the last save against the prediction window. It saves the
current boundary if confirmed. Otherwise it replays to capture a confirmed
boundary. During [rollback](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L14457),
if the tracked checkpoint is later than the first wrong input, sparse mode
looks for an earlier valid checkpoint within the window. The pinned tests
cover a missing checkpoint, a retained-floor search, an exact checksum
miss, and conversion to dense mode in lockstep.

The [native peer](../../experiments/gdextension/src/peer.rs) uses the
default P2P builder save mode. Its [sync-test binding](../../experiments/gdextension/src/extension.rs)
starts the separate upstream sync-test session. The GDScript peer saves
dense prediction boundaries. The ledger excludes sparse checkpoint cadence
and selection from GDScript parity while retaining exact LOAD rejection as
a common requirement.

### Shared state cells

The [production cell and clone](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sync_layer/game_state_cell.rs#L64)
share a payload and its metadata through `Arc<Mutex<_>>`. The native
[dispatcher](../../experiments/gdextension/src/extension.rs) copies Godot
bytes into the Rust cell and reads an owned `Vec<u8>` through `load()`
before calling the game. An absent payload fails the request. The GDScript
[snapshot history](../../addons/fortress_rollback/core/snapshot_history.gd)
owns bytes and exposes expiring request views. Retained views cannot observe
or alter a later save. The ledger excludes Rust shared ownership and locking
from GDScript parity. The Kani `Rc<RefCell<_>>` cell and Loom access path
are separate verification representations.

The verified archive SHA-256 is
`ae67b3b5be6f9061e53356cf1c1402c4d2c30991e0bd2aafd66c7d986df32856`.
From the pinned archive, using the shared Cargo target and Rust 1.99.1:

```sh
cargo +1.99.1 test --offline --locked --no-default-features --lib sparse -- --test-threads=1
cargo +1.99.1 test --offline --locked --no-default-features --lib game_state_cell:: -- --test-threads=1
for test in load_frame_rejects_a_cleared_but_frame_stamped_cell test_game_state_cell_clone; do
    cargo +1.99.1 test --offline --locked --no-default-features --lib \
        "sync_layer::sync_layer_tests::$test" -- --exact --test-threads=1
done
```

The commands reported 13, 28, 1 and 1 passes with zero failures. The first
count includes an unrelated sparse player-handle test. The cell tests
observe one clone seeing another's replacement, absent payload handling,
and the sync layer's rejection when a stamped cell loses its payload.
The normal library test run covers the production representation.

### Snapshot storage family decisions

| Pinned family | Runtime contract and applicability |
| --- | --- |
| [GameStateCell](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sync_layer/game_state_cell.rs) | The cell begins without a payload. Save publishes the frame, optional payload and optional checksum under one lock. A null-frame save fails without replacing the cell. Calls to `data()` borrow the stored value. The mutable accessor requires callers to preserve gameplay-affecting data. `load()` clones the value, and `load_or_err()` adds a missing-payload error. Rust's Debug and cloned handles expose the Rust representation. Godot commits owned bytes and uses expiring views. Enabled checksums must contain exactly 16 bytes. An empty committed payload is valid and remains distinct from an unavailable frame. |
| [SavedStates](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sync_layer/saved_states.rs) | A checked constructor reserves prediction plus one cell. The convenience constructor falls back to one cell after reporting allocation failure. Negative frames and a manually cleared backing vector return errors. Lookup wraps by capacity and returns a shared cell, leaving exact tag checks to the sync layer. Godot rejects invalid configuration before replacing storage. Exact frame and generation admission belongs to its history API. |

The whole-family decisions record the representation differences. The
supported scopes bind the shared storage obligations to executed cases.
The `round_trip` case loads all three retained slots by frame and original
generation after ten writes. It checks each payload and checksum. The
`validation` case starts with a one-slot history for zero prediction. It
verifies a save and load at frame zero, replaces it with an empty snapshot at
the largest valid frame, and checks rejection outside the signed 32-bit frame
domain. The `failures` and `ownership` cases protect
atomic publication and owned results. The `metadata_queries` case (181
assertions per repetition on both pins) pins query-only metadata without
opening a view: `has_snapshot` rejects unconfigured, out-of-range (negative and
2147483648), unwritten, overwritten and active-view frames and accepts
retained frames; `inspect` and `generation_for` return matching generation and
owned bytes/checksum copies with typed `NOT_CONFIGURED`, `FRAME_RANGE`, `BUSY`,
`HISTORY_UNAVAILABLE` and `OK` codes. `retained_checksums` sorts frame entries
after ring wrap, returns owned 16-byte checksum copies, omits checksum-free
entries when checksums are disabled, returns empty while a save or load view is
active, drops overwritten entries, and clears on reconfigure while every
prior generation is refused. Mutating returned arrays, dictionaries, bytes or
checksums cannot alter retained history. The same case pins exact cap
boundaries: 65,536 slots accepted, 65,537 refused; 16,777,216 snapshot bytes
(16 MiB) accepted, 16,777,217 refused; and a 67,108,864-byte (64 MiB) storage
budget accepted, 67,108,865 refused.

From the pinned source, the normal library suite reports
`19 passed; 0 failed` for the storage container:

```sh
cargo +1.99.1 test --offline --locked --no-default-features --lib saved_states:: -- --test-threads=1
```

For the negative control, both the save and lookup index select slot zero.
On Godot 4.3, both fresh runs fail the assertion
`all three adjacent slots remain present after wrap`.

### Exact LOAD rejection

`test_session.gd::wrapped_load` opens the same public expert batch with a
healthy slot, an incomplete reader and a reused slot. For the reused slot
it publishes `S(8)` into the slot that held `S(4)` after the plan opens.
Request lookup refuses to expose LOAD, reports `HISTORY_UNAVAILABLE` at
LOAD frame four, terminates the session and leaves the public frame at six.
The healthy batch still restores `S(4)` and publishes frame seven.

Both editors run the case via the native command above. The coverage
producer and verifier bind it to the pinned `load_frame` source and the
executed receipt. A narrow negative control uses the modulo slot directly
in `begin_load`. It exposes a LOAD for the stale slot and fails
`stale slot exposes no LOAD callback` in both fresh processes on Godot 4.3.
The complete sync-layer and session family decisions are recorded in the completed audit below.

### Distance-one comparison

The pinned Rust [advance](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/sync_test_session.rs#L215)
and [rewind](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/sync_test_session.rs#L599)
paths first save the current boundary after replay when the distance is one.
There is no interior replayed save at that distance. Godot saves the boundary
before LOAD and compares the two saves before ADVANCE of new input. This uses
one extra SAVE and the existing two comparison and history slots at the
minimum window. The divergence is local to the sync-test request sequence.

In the delayed two-player case, operation 13 starts at frame two. Rust issues
`LOAD(1), ADVANCE(1), SAVE(2), ADVANCE(2)`. Godot first issues `SAVE(2)` with
bytes `02000000ffffffffffffffff`, matching both the subsequent SAVE and the
independent history. `scripts/oracle/launch.py --offline --godot "$editor"`
runs this comparison for two through eight players and both state formats.
An omitted pre-rewind SAVE must fail at that operation.

The `test_diagnostic_trace.gd::distance_one` driver test holds both checksums
constant and changes the restored value. On the original code, the first
rewind returns `OK` and advances to frame three. The fixed contract requires
`DESYNC` at frame two before applying input two. The test also crosses ring
wrap and checks a healthy control against uninterrupted simulation.

## Scoped pacing and network statistics audit

The pinned TimeSync source starts both windows with zeros. A valid frame
replaces the slot at frame modulo window size. A negative or null frame leaves
the window unchanged and records a Rust violation. The full window contributes
to the sum even during startup. The signed difference of the two sums divided
by twice the window size truncates toward zero. Rust uses 128-bit sums, and
its constructors normalize zero capacity to one. Its convenience constructor
falls back to one slot on allocation failure. Godot uses 64-bit sums with a
4,096-slot cap and rejects zero and oversized windows during configuration.
Both default to 30. Rust also supplies named window-size presets.
[Pinned TimeSync](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/time_sync.rs).

Pacing selects the maximum average of the connected remote endpoints. Rust's
per-handle fold repeats a multi-handle endpoint's contribution. Godot folds
once per retained endpoint. It excludes departed endpoints, preserves negative
advice when a remote remains, and publishes zero with no remaining remotes.
A recommendation needs at least three frames of positive advantage and
a frame strictly beyond the next recommendation boundary. The runtime reports
advice to the caller and leaves the step cadence under caller control.
[Pinned aggregation](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L16275-L16315).

The Rust statistics struct exposes UDP-equivalent offered demand, the latest
integer RTT, local and remote frame skew, and optional compared checksum
fields. Its display/debug representation is Rust-specific. Godot exposes
integer RTT and skew through endpoint status. It reports the retained input
queue and checksum verification separately. Its diagnostic view owns its
values, omits connection identities, and can show gauges before a whole second
has elapsed. The Godot facade has no UDP-equivalent demand or optional
checksum aggregate in the Rust stats layout.
[Pinned statistics](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/network_stats.rs),
[Godot statistics](../peer-lifecycle.md#timing-and-interruption),
[source observation boundaries](../oracle-p2p.md#lifecycle-observations).

The Godot `pacing` case checks zero-filled warmup, frame-slot sampling, and
numeric/configuration bounds. The `pacing_aggregate` case uses genuine encoded
quality reports in a six-player room with three endpoints. The two remote
averages are -4 and -7 after signed integer truncation. Session status and
diagnostics both publish -4. The `statistics` case observes a 37 ms round trip,
checks that diagnostic data is detached, and exercises positive advice without
skipping simulation. The `continue` case crosses a timeout, keeps advancing, and
checks that both outputs report zero after the last remote has left. On the
unchanged production code, both editor pins report `-2147483648` for the final
two fields, with the continuation itself passing. The fixed code preserves the
pacing and continuation controls.

Run these tests with the matching Godot 4.3 or 4.7.2 editor and distinct receipt
paths. The [coverage commands](README.md#coverage-certification) bind the outer
fresh-process repetitions and their inner repeats to the reviewed source.

```sh
python3 scripts/run_godot_tests.py --godot "$editor" --jobs 1 --seed 1701 \
    --suite res://tests/unit/test_endpoint_lifecycle.gd \
    --suite res://tests/unit/test_peer_lifecycle.gd \
    --suite res://tests/unit/test_peer_drop.gd --results "$evidence/pacing.json"
```

From the verified archive, the following Rust 1.99.1 filters report
`31 passed`, `2 passed`, and `10 passed`, respectively, with zero failures.
The Kani window and arithmetic harnesses remain source-side obligations.

```sh
for filter in time_sync:: max_frame_advantage network_stats::; do
    PROPTEST_RNG_SEED=1701 cargo +1.99.1 test --offline --locked --no-default-features --lib "$filter" -- --test-threads=1
done
```

The following runs use the committed [TLC jar](../../scripts/oracle/tools/tla2tools-94d0c507.jar)
and unmodified source models/configurations in a disposable directory.
`pacing_formal.py` also executes the pinned `FrameAdvantageAggregation.tla`/`.cfg`
pair and its fold mutant in scratch on both editor pins.

```sh
for model in TimeSync FrameAdvantageAggregation; do
    java -XX:+UseParallelGC -cp "$jar" tlc2.TLC -cleanup -deadlock -workers 1 -config "$model.cfg" "$model.tla"
done
```

| Model | Bounds and result | Limits of the runtime correspondence |
| --- | --- | --- |
| [TimeSync](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/specs/tla/TimeSync.cfg) | Two independent endpoints, window 2, max frame 3, advantage -1 to 1. TLC reported 104,976 distinct states, 0 queued, and no errors. | The configuration checks invariants and leaves the convergence property disabled. TLC's `(-3) \div 4` is -1. Rust and Godot signed division truncate toward zero. Exact negative fractional averages need a different projection. |
| [FrameAdvantageAggregation](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/specs/tla/FrameAdvantageAggregation.cfg) | Three abstract remotes, one with two handles, advantage -4 to 4, recommendation threshold 3. TLC reported 26,244 distinct states, 0 queued, exit 0. `pacing_formal.py` rejects a fold mutant that includes disconnected endpoints with exit 12 at `FoldMatchesMaxSemantic` and no parse/tool error. | The model allows a subset of an endpoint's handles to disconnect independently. Godot retires the endpoint as a unit in this witness. The model abstracts each window to an average and does not model the recommendation cooldown. The runtime trace projects the pinned fold but not the model's own `Next` relation or three-remote/partial-handle states. |

The four upstream model files above describe the bounded source-side checks.
The observed Godot pacing check uses the pinned window domain and sum from
`TimeSync.tla` and the pinned fold from `FrameAdvantageAggregation.tla`. Its
[adapter](../../scripts/oracle/tla/PacingObservedTrace.tla) adds signed
truncation, whole-endpoint retirement and the strict recommendation cooldown;
it instances the pinned fold to check `FoldMatchesMaxSemantic` on observed rows.

Run the check with Java 17 on Godot 4.3 and 4.7.2, using a distinct output path
for each version.

```sh
python3 scripts/oracle/pacing_formal.py --godot "$editor" --output "$evidence/pacing-formal-$version"
```

The mesh has five player slots and three endpoints. The observed endpoint
owns slots 0 and 1. The remotes own slots 2–3 and 4, respectively. The two-slot
windows start at zero. The model admits estimates from −16 to 16 and observes
the content of every local and remote slot, the last sample frame, and the
cached average. It consumes the endpoint estimates as inputs. The observer
supplies the remote estimates by replacing that field in real encoded quality
reports. The local estimates come from the session. The model omits gameplay
input values, input acknowledgments, RTT estimation, clock-to-frame
conversion, packet timing, and the drop agreement's internal rounds and
retained history. The observer uses zero input delay, bounded packet drains,
and a synthetic clock that advances 1,001 µs per multiplayer frame. It checks
the affected handles through the confirmed input row after solo continuation.

The aggregate and advice for a step use the windows before it submits that
frame's sample. Advice stays quiet at two frames of advantage and first
publishes three skip frames at simulation frame 4. Frame 64 equals the
cooldown boundary and stays quiet. Frame 65 publishes three again. Both
departures finish at simulation frame 66. The final two-slot departure leaves
the retired endpoint's cached average at three, while both session gauges
immediately report zero. The solo step advances to frame 67.

The same launcher executes the unmodified aggregation model/config in scratch:
900,877 states generated, 26,244 distinct states, 0 queued, exit 0. The
disconnected-inclusion fold mutant (`handleConnected` guard removed) is
rejected with exit 12 and exactly `Error: Invariant FoldMatchesMaxSemantic is
violated.` (471 generated, 230 distinct, 215 queued), with no parse or tool
error. The receipt records the module, config, mutant and log digests. Python
tests in `scripts/oracle/test_pacing_formal.py` pin the strict outcome parser,
mutant anchor and mocked run sequence.

The runtime projection has two remotes: handles [2,3] (one two-handle endpoint)
and [4], from the five-player ownership [0,0,1,1,2]. The adapter's `NULL_REC=0`
and held `lastRecommendation=0` are outside the configured 3..16 emittable
recommendation range, so the sentinel mapping satisfies the pinned model
assumption; the adapter checks the advice threshold and cooldown while the
positive configuration checks `RecommendationPositive`. The observed trace
exercises the multi-handle max fold, signed truncation and disconnected-endpoint
exclusion, but not partial-handle disconnection or the model's `SetAverage`,
`SetConnectedCount` and `RecommendWait` transitions.

| TLC trace on each editor pin | Result |
| --- | --- |
| Observed runtime | 69 transitions consumed, 70 distinct states, zero left on queue |
| Floor the initial negative fraction | Transition 1 rejected. The first endpoint reports −1 from −7 / 4, and the control reports −2. |
| Include the retired endpoint | Transition 68 rejected. The control reports three with no active remote. |
| Recommend at the cooldown boundary | Transition 65 rejected. The control emits at simulation frame 64. |

The runner compares two fresh Godot processes on each pin. TLC follows one
indexed schedule with no fairness assumptions or branching search beyond the
observed schedule. The receipt binds the trace, checks, aggregation model
files, mutant and tools to the run. This check covers the pacing projection of
this schedule.

## Frame records, event drains and checksum health

The source families below use the Fortress pin at the top of this inventory.
The ledger records the GDScript contract separately from the original Rust
representation. The optional binding still uses the upstream implementation.

| Pinned source family | GDScript contract and evidence |
| --- | --- |
| [`frame_info.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/frame_info.rs) | Rust's typed state can have no payload or checksum, and a default cell has the null frame. Godot rejects invalid frame requests and distinguishes an unpublished slot from a published zero-byte save. A save owns its bytes and optional fixed-width checksum. The queue uses configured neutral bytes for the initial input. Its tagged lookup checks the frame, while prediction correction compares the input bytes at the requested frame. |
| [`event_drain.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/event_drain.rs) | Rust reserves bounded queues, then prefers to evict routine events and preserves survivor order. Its drain borrows the queue and can iterate from either end. The Godot peer preserves publication order and hands callers owned events once. Overflow terminates the match and adds one reserved diagnostic with bounded terminal causes. The native binding drains upstream events internally and projects selected events into its session receipt. |
| [`sync_health.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/sync_health.rs) | Rust exposes a per-handle enum with pending, matched and divergent states. Its health check can inspect eligible pending reports before the event drain. A latched mismatch can clear when its confirmed history is rewritten. The Godot peer reports verification counts by endpoint. An accepted mismatch terminates advancement and retains the frame and both checksum values in diagnostics after the event is drained. A count is historical and cannot establish current-frame agreement. |

The frame-record scopes use the snapshot `validation` and `ownership` cases
and the input queue's `delay`, `prediction`, and `validation` cases. The
Rust traits, formatting, generic payloads and copy semantics stay with the
upstream types. The [peer lifecycle cases](../../tests/unit/test_peer_lifecycle.gd)
exercise the event and health scopes through the public peer API:

- `event_capacity` fills a two-entry queue with a real interruption and
  recovery. A new interruption yields the reserved overflow diagnostic after
  those two events. The next drain is empty. The same case exercises the
  bounded terminal causes with one and two remote endpoints.
- `minimum_mesh_checksums` withholds one endpoint's reports while the other
  endpoint keeps comparing. Verification from the first endpoint cannot
  appear under the withheld endpoint's identity.
- `real_desync` drives a different game checksum on one peer and checks that
  the terminal diagnosis survives the event drain and changes to a returned copy.

The scoped coverage verifier binds the four common behaviors to named cases.
A Godot 4.3 control that collected the two ordinary events in reverse order
failed the publication order assertion in both fresh runs. Unmodified event
publication passed on Godot 4.3 and 4.7.2. The Rust property and model
obligations retain their own source families, including confirmed-history
rewrite and health-state transitions.

## Scoped wire fixture audit

The pinned Rust decoder accepts protocol v6. The active v6 fixture suite pins
each message kind and checks rejection when hot join is disabled. The released
v1 through v5 arrays remain immutable and exercise version rejection before
feature dispatch. The unversioned 0.9.0 packets preserve a separate case for
legacy header classification and rejection. The Rust test results and archived
byte identities for the v1 through v6 suites are in the pin review.
[Decoder](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/codec.rs#L1713),
[pin review](pin-reviews/fortress-v6-evidence.md#decision-223),
[legacy source](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/wire_golden_legacy_0_9.rs#L161).

The GDScript codec uses its own wire layout and exact fixtures. Its
[protocol contract](../protocol.md) owns variant classification and rejection
before state mutation. The native backend runs the upstream codec directly.
The ledger records the historical fixture files and the real UDP classification
tests as whole-family divergences. Rust emits transport violation details for
unsupported v1 and likely unversioned legacy traffic. Godot reports an invalid
packet at the handshake boundary.

| Fixture sources at the pinned archive | Executed Rust obligations |
| --- | --- |
| `src/network/wire_golden_v1.rs` | Tests the compatible subset of generic body decodes and rejects every frozen v1 packet at version admission. The disabled-feature test sends the archived hot-join kinds. |
| `src/network/wire_golden_v2.rs` through `wire_golden_v5.rs` | Each file rejects every frozen packet at version admission. The disabled-feature tests check version refusal before feature dispatch. |
| `src/network/wire_golden_legacy_0_9.rs` | The 17 unversioned packets are classified by the test-only header helper and rejected by the current decoder. Wrong magic and the complete v1 set fail legacy classification. |
| `tests/network/wire_golden_legacy_0_9.rs` and `tests/network/protocol_version.rs` | The raw-UDP test uses a recorded legacy SyncRequest and verifies one diagnostic followed by timeout. The second UDP case checks a v1 header and one version diagnostic. Both remain in synchronization. |

From the pinned archive, Rust 1.99.1 reports `16 passed` with hot join
disabled and `10 passed` with it enabled. Each count includes the active v6
control. The separate UDP target reports `2 passed`. All report zero
failures.

```sh
cargo +1.99.1 test --offline --locked --no-default-features --lib wire_golden_ -- --test-threads=1
cargo +1.99.1 test --offline --locked --no-default-features --features hot-join --lib wire_golden_ -- --test-threads=1
cargo +1.99.1 test --offline --locked --no-default-features --test network protocol_version:: -- --test-threads=1
```

The Godot `test_handshake.gd::time` case sends three pinned specimens through
the byte handshake. It uses the legacy `LEGACY_SYNC_REQUEST`, v1 `SYNC_REPLY`
and v5 `DROP_PREPARE`. It also sends otherwise valid Godot replies with an
earlier layout version, a later layout version, or wrong magic. Each
reply carries the live token. Both fresh Godot 4.3 runs fail the refusal and
state assertions when the decoder skips header validation. With the decoder
restored, all three replies are refused before any state or queued work
changes. The original timeout fires once, and a valid reply with the same
token still makes progress. The active v6 fixture family and full codec
coverage remain under P1.

## Scoped bounded wire codec audit

The pinned source is `src/network/codec.rs` (SHA-256
`541ecdd64e20e23fe21c6e7df3cc52b2f5adc03bcf88749e759ed2cb6b7ece43`) with the
recursion fence in `src/network/codec_depth.rs` (SHA-256
`a2c33df1a307dfa10990f01dbbc2a40f860a75c2de3f4613501aae3fceb00eb1`). This is
the receive gate for every peer-controlled message body; it is the first codec
scope and it complements the fixture, input-byte, ACK, retransmission, datagram,
quality, checksum and floor scopes rather than reclaiming them.

The pinned envelope is a two-byte sentinel `[0xF5, 0x52]` (`src/lib.rs:307`), an
exactly v6 version byte (`src/lib.rs:308,527`; check at `codec.rs:1713-1721`), a
zero flags byte (`1722-1727`), a connection id that is nonzero with a nonzero low
16 bits (`1728-1733`; `src/lib.rs:310-312`), and a four-byte little-endian body
variant (`1740`). Variants 0 through 22 are defined; 10 through 16 are recognized
and rejected when hot join is disabled (`1799-1804`) and other values are
unknown (`1841-1846`). A decode that leaves any byte unconsumed is rejected
(`1849-1854`). `classify_wire_bytes` (`315-349`) is diagnostic only: it reports a
best-effort legacy suspicion, bad sentinel, unsupported version, unknown flags or
malformed, and has no accepted outcome; the stable precedence is pinned by
`2509-2549`. The source comment says valid v2 bytes fall through to malformed, but a v2
fixture packet with a nonzero legacy tail reaches the version branch as
unsupported version; the pinned test covers legacy, bad sentinel, a later
version, flags, a one-byte packet, a sentinel-collision legacy packet and a valid
v6 keepalive, not v2.

| Pinned boundary | Citation | Godot witness and divergence |
| --- | --- | --- |
| Bounded length prefixes | `read_usize` rejects u64 above usize (`636-646`); `ensure_length_within_remaining` rejects a `checked_mul` footprint above the saturating remaining bytes before reservation (`697-714`) | The local reader rejects every primitive and slice against remaining bytes (`protocol_reader.gd:16-49`); counts are compared with configured bounds before allocation (`protocol_validation.gd:62-170`) |
| Input body | u64 status count bounded by 7-byte entries, then start/ack/`u64` byte count (`772-821`) | Local first validates start non-null, ack nullable, frame count, strictly increasing players, exact status count, frame domain and exact `frames * players * width` data through shared predicates (`protocol_validation.gd:74-77,134-170`) |
| Floor/status/drop vectors | Floors 4 bytes each (`823-844`); prepare targets 4 and participants 2 (`909-951`); report receipts 10 (`966-1001`); backfill bytes via `take_bytes` (`1003-1029`); abort targets 4 (`1820-1827`) | Local checks seed counts before copying and validates nullable frames, exact floor cardinality, strictly increasing in-range target slots and the 4096-byte payload cap in `body_size` (`protocol_validation.gd:100-131,134-170`) |
| Snapshot vectors | State bytes 1, bridge inputs 1, bridge statuses 7, certified dropped 2, basis events 8 with a 64-event hard cap; canonical sorted unique basis with non-null nonnegative floors and slot <= u16 (`1067-1233`; `messages.rs:345,358-394`) | Snapshot and hot-join kinds are deferred and rejected by the local fixed-roster codec, so this remains a source-observed exclusion rather than a local field parser |
| Frame domain | `read_frame` accepts every nonnegative i32 through `i32::MAX`, plus only `Frame::NULL` (-1) for a nullable field (`605-618`); status, floor, drop and basis-floor fields are nullable, checksum and basis-event floors are not (`660-668`, `823-844`, `966-1029`, `1811-1815`, `1166`, `1187-1192`, `1755-1759`) | Local `frame` matches the same domain (`protocol_validation.gd:7-8`), but the codec enforces roster/cardinality at decode time; pinned `Input.start_frame`/`ack_frame` are raw `read_i32` with no decode sign check (`772-821`), so local non-null start is stricter |
| Boolean and scalar widths | Booleans only 0/1 (`624-634`); fixed little-endian u16/u32/u64/i16/i32/u128 reads (`579-624`); hot-join handles/counts are bounded to u16 (`649-658`) | Local `protocol_reader.gd` is little-endian fixed width and rejects short reads; `protocol_validation.gd:11-50` bounds every configured scalar |
| Stream frame decoder | Four-byte little-endian prefix, nonzero, `1..=DEFAULT_MAX_FRAME_LEN` (64 MiB), reserve before copy, partial prefix/payload buffering, one message per push, exact consumed, poison until reset, `finish` partials, `buffered_len` (`546`, `1380-1588`; tests `2183-2367`) | Not applicable: the local transport is datagram-oriented and carries its own body-length word in the 44-byte header, so no stream reassembly or prefix poisoning path exists |
| Generic bounded decode and recursion depth | `MAX_BOUNDED_DECODE_LEN` is 64 MiB (`1893`), `decode_bounded` applies the byte cap and depth seed (`1937-1972`), over-cap input is rejected before decode (`2016-2026`); `MAX_DECODE_DEPTH` is 128 (`codec_depth.rs:55`), the wrapper increments per container (`233-310`, `390-435`) and tests cover transparency, exact limit, map/variant recursion and copy-input hiding (`793-1021`) | Excluded: local game state is opaque caller-owned bytes and is never recursively deserialized, so a serde call-stack fence has no runtime path; the local packet cap and body geometry are the applicable byte fences |
| Pinned v6 exact packets | 23 exact variant fixtures (`wire_golden_v6.rs:18-130`), an immutable-byte test (`379-381`) and disabled hot-join recognition (`385-391`) | `tests/fixtures/protocol/pinned_v6.json` records the source revision, source digest and canonical content digest; `scripts/reference/test_pinned_v6_fixture.py` verifies the content digest and compares every byte to the pinned source; the reference-baseline job sets `FORTRESS_REQUIRE_PINNED_SOURCE=1` so a missing source fails there, while the contracts job runs the digest and skips the source comparison. `bounded_wire_admission` requires every raw packet to return `INVALID_PACKET`; the source checks the minimum header and magic before body decode (`protocol_codec.gd:49-55,71`), then the case requires the local version fence with the magic substituted, and no packet reaches endpoint state |

The local FRGP v3 codec is a reviewed intentional divergence. `protocol_codec.gd:8-10` fixes a
44-byte header with magic `FRGP`, little-endian version 3, kind 1 through 12, zero reserved flags,
16-byte session, 8-byte sender, 8-byte connection and a four-byte body length. `decode` (`44-76`)
checks type, limits, packet cap, minimum header, magic, version, kind, flags, declared body length,
expected identity, body validity and exact consumption, returning `INVALID_TYPE`,
`INVALID_LIMITS`, `LIMIT_EXCEEDED`, `INVALID_PACKET`, `UNSUPPORTED_VERSION`, `UNSUPPORTED_KIND` or
`IDENTITY_MISMATCH`; `protocol_validation.gd:62-170` owns the per-kind geometry. A lifecycle-enabled
endpoint maps any decode failure to `INVALID_PACKET` before state, outbox, events or
transitions change (`input_endpoint.gd:166-176`). The local format is not the pinned bincode layout, does not accept
a v6 packet, has no diagnostic classifier or stream framer, and deliberately validates roster and
cardinality earlier than the pinned session layer.

The new `tests/unit/test_protocol_codec.gd::bounded_wire_admission` case pins the decode
error taxonomy and encode invalid-message/OK paths, all 23 pinned v6 refusals, frame-domain
boundaries, hostile variable-length counts, canonical re-encode, and endpoint atomicity over
representative malformed packets. The
older `golden`, `truncation`, `malformed`, `limits`, `types`, `ownership`, `semantics` and
`hostile_bytes` cases remain the byte/semantic sweep and seeded mutation fuzz; they are mapped
alongside the new case where truthful.

## Scoped SignalFish lifecycle audit

The [membership contract](../signalfish-membership.md#freeze-membership-and-configure-a-peer)
links the pinned SDK and server lifecycle code. The SDK filters roster events
using the server epoch. Its public binary signal omits per-packet epochs, so
the adapter requires a new rollback lifetime after an accepted reconnect of a
frozen member. The existing [lifecycle witnesses](../signalfish-membership.md#room-departure-and-process-death-end-the-session)
track the observable restart fence. Transparent replacement remains S4 work.
This source inspection covers the roster and binary-signal boundary.

## Scoped input frame byte shape audit

The pinned [input bytes module](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/input_bytes.rs)
(SHA-256 `a0560e47e27f97cd6ccda1b54f662b36422eccab85fa4e58182c288a196ec1af`) owns the
internal `InputBytes { frame: Frame, bytes: Vec<u8> }` staging type. `bytes`
concatenates one serialized `Config::Input` per present player in ascending
`PlayerHandle` order. The `InputSource` trait exposes lookup plus
`serializable_len` for pre-reservation; `InputBytes` owns the ascending-handle
walk. `try_from_inputs` measures the default serialized length once,
rejects zero length, requires every present player's encoded length to match it
(`InternalErrorKind::InputEncodeLengthMismatch`), records the first non-NULL input
frame, and warns but continues when present players disagree on the frame. A
failure produces no partial bytes. `try_to_player_inputs_exact` is all-or-nothing:
zero players, a non-divisible length, out-of-range slices, trailing bytes and decode
failure are distinct errors, and each slice gets one bounded decode that must
consume it fully. The legacy test-only `to_player_inputs` logs and returns an empty
vector on failure; the exact API returns `Err` and discards already decoded entries.
It is not the contract. `zeroed` allocates `default_size * players` zero
bytes with `Frame::NULL`, returns empty bytes for zero players, and reports overflow
and allocation failures as structured errors.

Inline upstream tests cover zeroed sizes and zero players, `from_inputs` single,
multiple, empty, partial and first non-null frame, map/slot ordering equivalence and
pre-reserve, variable-width per-player rejection, padded slices in both conversion
APIs, allocating length-bomb rejection, byte-range arithmetic overflow, clone
independence, null and maximum frames, large player count, maximum input, order
preservation and a complex roundtrip. Kani proves frame and bytes preservation,
clone independence, slice bounds, divisibility, zero players, non-divisible
rejection, first non-null selection, null detection, empty input and extreme frames.
These are harness proofs, not executed runtime receipts.

The GDScript wire contract is fixed-width: one `limits.input_width` record per remote
slot, concatenated for each frame. `protocol_codec.gd::_read_input` validates the
shared `protocol_validation.gd` INPUT geometry: `input_header_valid` checks frame
and player counts, frame domains, `start_frame + frame_count - 1 <= 2147483647` and
a nullable ack before the bounded player slice; `input_players_valid` and
`input_status_valid` check player content and status ranges. Exact status count
(`limits.player_count`) and
`byte_count == frame_count * players.size() * limits.input_width` are checked
before status records or data are copied. `protocol_validation.gd::input_valid`
composes the same predicates for encode sizing. `input_endpoint.gd::_receive_frames`
requires the exact remote roster, slices each frame at `remote_slots * input_width`,
rejects whole-packet conflicts, stages only contiguous new frames and bounds retained
history.

The local representation is a reviewed divergence. The pinned `InputBytes`
boundary stores equal-width serialized records: each present player's encoded
length must match the default width, and packet-level delta/RLE compression is a
later pinned protocol step. The local wire uses raw fixed-width records and omits
that separate delta/RLE compression, replaces the per-player trailing-byte checks
with an exact aggregate length check, derives frame metadata from
`start_frame + index` instead of `InputBytes.frame`, and has no partial-result
decode API. Both implementations reject a zero-player input: the pinned
conversion returns `ZeroPlayers` for an explicit zero count, while the local
decoder rejects a packet whose named-player list is empty (`_read_input` and
`body_size`). The local minimum roster of two is a separate bound. Ascending
per-player ordering, exact row partitioning, whole-batch rejection and bounded
lengths are preserved. This scope does not claim the RLE decoded-byte budget or
the `src/network/protocol/mod.rs` input admission path.

[`input_batch_shape`](../../tests/unit/test_input_endpoint.gd) pins a canonical
97-byte two-frame packet and named field offsets (header 44; body-length offset 40,
start offset 44, ack offset 48, frame_count offset 52, players count offset 54,
players 55..57, statuses count offset 58, statuses 59..86, byte_count offset 87,
data 91..96). It checks the exact 28-byte status
region with last_frame values -1, 7, 2147483647 and 0 plus their decoded count,
last_frame, disconnected and epoch fields, exact three-byte sink rows and cumulative
ACK 1, real caller mutation isolation (a mutable packet copy is zeroed after receipt
and both sink rows and received history must retain their pre-mutation values),
encoder rejection of an over-long row and a truncated row list, negative and
overflowing start frames, and unsorted, duplicate and out-of-range players. Decoder
rejection covers a structurally consistent 91-byte zero-frame packet, three frames
with six data bytes, a structurally consistent 88-byte zero-player packet, three
statuses, a short byte count, an appended packet whose header body length is 54, a
96-byte truncated packet whose header body length is 52, an ack frame of -2, a
status flag of 2, a first status last_frame of -2, `max_input_frames=1`, and
`player_count=2` with three named players. `_read_input` and `body_size` share the
`input_header_valid` lower bounds through `protocol_validation.gd`, so both decode
and encode reject those shapes. The structurally consistent packets exercise the
intended guards without an incidental arithmetic mismatch. A wrong roster and a missing remote slot return
`INVALID_PACKET` without
a sink call or ACK; a duplicate batch is idempotent; a conflicting batch rejects the
whole packet and leaves a pending local frame and its piggyback ACK untouched. The
case passes 79 assertions per repeat in two fresh processes on both pins:

```sh
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.3/Godot_v4.3-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --filter input_batch_shape --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.7.2/Godot_v4.7.2-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --filter input_batch_shape --jobs 1
```

Both pins printed `{"passed": true}`. Twenty-two targeted production mutants across
`_read_input`, the writer, the `body_size` `INPUT` branch and `_receive_frames`
each fail named assertions; the record is machine-local. The
[coverage certification](README.md#coverage-certification) recipe already includes
this suite on both pins.

## Scoped input and ACK admission audit

The pinned [`classify_ack_frame`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L1812-L1868)
ignores a NULL ACK, an invalid negative ACK, an ACK at or below a valid last
acknowledged frame, an ACK with no pending output and an ACK above the newest
pending frame. [`apply_classified_ack_frame`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L1880-L1902)
removes every pending frame through the ACK and stores the last removed row as
the acknowledged input. The [input handler](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2929-L3161)
classifies one piggybacked ACK before admission, rejects a wrong status count or
invalid start frame before changing state, merges connection-status gossip
before the gap check, and rejects a too-large gap without staging input or
applying its piggyback ACK. A missing decode reference, such as a stale
retransmission whose reference row was pruned, still applies the piggyback ACK
and re-ACKs the contiguous high-water. Successful decode applies the ACK only
after the whole batch validates, stages each new frame, emits one event per
player row and sends the cumulative ACK. A decode or frame-overflow failure
rejects the whole batch without applying its ACK, while gossip already merged
stays applied. [`on_input_ack`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L3163-L3166)
applies the same rule to standalone ACKs. Connected status gossip is monotone
maximum; disconnected gossip converges downward toward the minimum freeze
frame.

The GDScript byte endpoint decodes the complete packet before changing state. A
malformed body, wrong status count, invalid ACK or status frame, negative start,
overflowing start plus frame count, or wrong player list returns `INVALID_PACKET`.
`receive` requires the exact remote player roster and rejects disconnected or
nonzero-epoch statuses with `UNSUPPORTED_KIND`. It processes gameplay only
while running; a synchronizing endpoint without a mismatch validates and
discards an unordered gameplay packet with `OK`, and other non-running states
return `WRONG_STATE`.
[`_receive_frames`](../../addons/fortress_rollback/protocol/input_endpoint.gd)
rejects a differing retained row with `CONFLICT` before merging gossip or
applying its ACK. It stages consecutive new frames, re-ACKs the retained
high-water on a too-large gap, and clears staging on a missing mid-stream
reference while applying its piggyback ACK and re-ACKing the high-water.
Connected gossip merges the maximum `last_frame`; stale lower gossip cannot
rewind it. Accepted inputs queue one cumulative ACK and record one
`receive_input` transition with a `gap`, `reference`, `duplicate` or `progress`
disposition. ACK admission ignores NULL, stale and future frames, removes every
pending frame through and including a sent ACK frame and stores the last
released row.

The local differences are reviewed divergences. The future-ACK boundary is the
highest transmitted frame (`last_sent_frame`), not the newest queued frame
(`pending_output.back()` in the pinned classifier), so an ACK for a retained
but unsent frame is ignored locally until a retry transmits it. The local
endpoint queues a cumulative re-ACK on a too-large gap; the pinned handler
returns without queuing one. The pinned classifier handles any `Frame` value
and logs a warning for an invalid one, while the local wire decoder rejects an
invalid ACK frame with `INVALID_PACKET` before `_ack` runs. The local endpoint
has no test-only ACK classification counter or violation observer; one exact
`receive_input` transition and one cumulative ACK expose the accepted path.
Local raw fixed-width rows have no RLE/delta decode, decoded-byte budget or
per-player serialization decode failure. Frame overflow is rejected by the
shared `protocol_validation.gd::input_header_valid` geometry before endpoint
admission. Conflict
rejection refuses the whole packet and preserves ACK and gossip; connected
gossip is monotone maximum, and disconnected or epoch statuses remain
unsupported. A non-lifecycle capacity refusal returns `BACKPRESSURE` and
preserves pending output and the piggyback ACK for retry after drain; a
lifecycle event-capacity overflow records `event_capacity_exceeded` and
terminates the endpoint, so draining cannot resume it. A sink refusal also
terminates the endpoint and preserves pending output and the unapplied
piggyback ACK.

[`input_ack_admission`](../../tests/unit/test_input_endpoint.gd) drives three
pending local frames through standalone NULL, malformed (-2 wire), future,
inclusive, stale and no-pending ACKs. It applies piggyback ACKs on valid,
duplicate, too-large-gap and missing-reference inputs with fresh, lower and
higher gossip, and rejects a conflicting retained row while preserving fresh
connected gossip, pending output and the ACK floor. It proves a non-lifecycle
capacity refusal reserves no sink call or ACK, sink refusal keeps only the
accepted prefix with no ACK or piggyback consumption, and an ACK for an unsent
frame is ignored until a retry transmits the row. It admits the maximum valid single-frame
start frame as a gap. Seven malformed admissions (disconnected and epoch
statuses, wrong status count, NULL, negative and overflowing start frames, and
an invalid status frame) each preserve state, pending output, ACK floor, sink
and queues. The case passes 236 assertions per repeat in two fresh processes on
both pins:

```sh
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.3/Godot_v4.3-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --filter input_ack_admission --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.7.2/Godot_v4.7.2-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --filter input_ack_admission --jobs 1
```

Both pins printed `{"passed": true}`. Twenty-six targeted production mutants
across `_ack`, `_receive_frames`, `receive`, `_status_code`, `_capacity` and
`protocol_validation.gd` each fail named assertions; the record is
machine-local. The [coverage certification](README.md#coverage-certification)
recipe already includes this suite on both pins.

## Scoped input send and retransmission audit

The pinned send and decode-budget contract lives in
[`src/network/protocol/mod.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs)
(SHA-256 `0e9f53032736ac9823f2ce22b59b3056ac8cc0f8667aef68c3f2cc3cd14d9e49`).
[`input_batch_decoded_byte_limit_with_cap`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L778-L786)
computes `reference_len.checked_mul(pending_output_limit)` and returns
`min(product, decoded_byte_cap)` or `None` on overflow.
[`input_batch_decoded_byte_limit`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L788-L796)
passes `rle::DEFAULT_MAX_DECODED_LEN` (64 MiB); `pending_output_limit`
defaults to 128 and `ProtocolConfig::MAX_PENDING_OUTPUT_LIMIT` is
`compression::MAX_DELTA_DECODED_FRAMES` (4096).
[`input_batch_len_for_limits`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L799-L821)
returns `Some(0)` for a zero reference length, otherwise
`min(pending_len, pending_output_limit, floor(max_decoded_input_bytes / reference_len))`;
overflow is `None`. Public configuration validates `pending_output_limit`
within `1..=4096` and rejects out-of-range values rather than clamping them.
[`peer_metrics_records_input_compression_bytes`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L7286)
and
[`input_batch_len_for_limits_clamps_to_decoded_byte_cap`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L10187)
cover metrics and the byte-limited helper.

[`send_input`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L1927-L1970)
rejects a full pending queue (>= `pending_output_limit`) with a `Disconnected`
event and no send, and rejects serialized rows whose width differs from the
decoded reference width. The
[variable-width test](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L10211)
covers the refusal and the
[full-queue test](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L10027)
covers the disconnect.
[`send_pending_output`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2094-L2215)
does nothing with empty pending output. With a front row it checks that a
non-NULL `last_acked_input.frame + 1` equals the front frame, computes the batch
length with the decoded-byte cap, rejects zero batch or overflow without
queuing, encodes the selected prefix with XOR delta against
`last_acked_input.bytes` followed by RLE, sets `start_frame = front.frame` and
`ack_frame = last_recv_frame()`, copies the current `connect_status` array,
records pre/post-compression byte metrics, queues one `Input`, and updates
`last_input_send_time`. Every error path returns without mutating or queuing;
the pinned tests at
[5362](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L5362),
[10077](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L10077)
and
[10133](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L10133)
cover overflow, empty batch, configured-prefix and decoded-byte-cap prefixes.

[`on_input`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2929-L3160)
uses the receive budget
`input_batch_decoded_byte_limit(decode_inp.bytes.len(), pending_output_limit)`;
overflow rejects without staging or applying the piggyback ACK. It decodes with
`decode_with_max_len` against that budget, delta decode caps frame buffers at
4096, and an empty decode reference, non-multiple delta data or more than 4096
frames rejects. RLE run headers carry no payload bytes, so a tiny hostile packet
can claim an enormous decoded length; `decode_with_max_len` rejects it. A zero
budget (`pending_output_limit = 0`, which public configuration rejects) with an
empty encoded body decodes to zero frames and therefore still applies the
piggyback ACK and sends an `InputAck` on the defensive path. Gossip already
merged stays applied. The pinned
[overflow test](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L8678)
and
[RLE default-cap test](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L8724)
cover the rejection paths.

Running retry pacing in [`poll`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L1665-L1810)
is due strictly after `running_retry_interval` since `running_last_input_recv`;
`poll` calls `send_pending_output` and then resets the pacer to `now` even when
pending output was empty. `on_input` resets the pacer to `now` only when at least
one NEW frame is staged; decodable duplicates, connect-status nudges, gap
drops, missing-reference packets, standalone ACKs and local sends do not reset
it. Liveness and disconnect time use a separate `last_recv_time` clock refreshed
by dispatched packets after state, connection and unbound-Goodbye filtering,
not gated on new input staging. A connect-status
[nudge](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2317-L2347)
while enabled, with empty pending output, a valid `last_acked_input.frame`, and
both `now - last_input_send_time` and `now - last_nudge_time` strictly greater
than the keepalive interval queues one self-referencing duplicate `Input` for
the last acked frame with current statuses and received ACK floor, sets
`last_nudge_time` only when queued, and replaces the bare keepalive. Real input
queueing refreshes `last_input_send_time`; the nudge does not, and non-empty
pending output takes priority. The pinned
[retry-pacer test](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L8115)
covers reset-on-new-frame,
[nudge-shaped receiver test](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L8029)
covers stale duplicate handling, and the poll/nudge tests cover timer boundaries.

The GDScript endpoint is a reviewed divergence.
[`input_endpoint.gd`](../../addons/fortress_rollback/protocol/input_endpoint.gd)
sends raw fixed-width rows with no XOR delta/RLE, no `last_acked_input` byte
reference width, no decoded-byte budget, no 64 MiB cap, no
`MAX_DELTA_DECODED_FRAMES`, no per-player serialized decode failure, no
pre/post-compression metrics and no violation observer.
`protocol_codec.gd::_read_input` checks the exact raw aggregate
`byte_count == frame_count * players.size() * input_width` before copying data,
using the shared `protocol_validation.gd` geometry; `max_packet_bytes`
(44..1048576) bounds the packet before decode. `configure` checks
`max_packet_bytes >= overhead + max(local_width, remote_width)` with
`overhead = 60 + max(local_slots, remote_slots) + 7 * player_count`, plus
retained geometry; the handshake also requires the cap to fit its 175-byte
eight-player `SYNC_REQUEST`, so 175 is accepted and 174 rejected for the
fixture roster. `_send_pending` uses
`overhead = 60 + local_slots + 7 * player_count`,
`width = local_slots * input_width`,
`packet_bytes = min(local max_packet_bytes, remote_packet_bytes)` and
`count = clampi((packet_bytes - overhead) / width, 1, max_input_frames)`.
Batches send the oldest sorted pending prefix and local submission enforces
contiguous frames and exact local width. `_send_input` sets `start_frame`,
`ack_frame = last_received_frame`, current full-roster statuses, local players,
`frame_count`, concatenated data, updates `last_sent_frame = max(...)` and
`_send_pending` sets `last_input_send_us = now`. `_ack` rejects ACK frames above
`last_sent_frame` (documented divergence). Running retry uses
`last_input_progress_us` initialized by `begin` (not `configure`) and due
strictly after the interval; `poll` merges optional statuses, records
`retry` with `sent`/`empty`, sets progress to `now` even when pending is empty,
and commits atomically. `_receive_frames` resets progress only when `staged` is
non-empty; decodable duplicate, gap, missing-reference and standalone ACK
packets and fresh local sends do not. Non-lifecycle capacity refusal returns
`BACKPRESSURE`, preserving state, clocks, pending output, outbox, events and
transitions; a same-clock retry after draining succeeds. Lifecycle
event-capacity exhaustion terminates the endpoint and records
`event_capacity_exceeded` instead, as documented in the preceding audit.
Local status nudge policy remains covered by the mapped `status_nudge` and
`status_nudge_transitions` cases.

[`input_send_retransmission`](../../tests/unit/test_input_endpoint.gd) asserts
the eight-player multi-slot configure boundary (175 accepted, 174 rejected),
wrong-width submit and `submit_frames` rejections, cap 175 seven-frame 172-byte
packet with 49-byte row data, local cap 200 with remote cap 181 truncating ten
queued frames to eight (179 bytes, 56-byte data, `last_sent_frame = 7`),
`max_input_frames = 2` truncating four frames to two (137 bytes), unsent ACK
suppression until retry and inclusive prefix release, four-phase send/ACK/retry
transition records, full packet field contents with caller mutation isolation
and identical retry bytes without duplicated sink or history, updated statuses
on a later retry, strict retry equality and one-microsecond boundaries, reset
rules for new staged frames versus decodable duplicate, gap, missing-reference
(`max_received_frames = 1`), standalone ACK and fresh local sends, idle retry
clock advancement, non-lifecycle outbox and transition capacity refusals
preserving every status field and queue with same-clock recovery, and
raw-decode divergence: a four-frame inbound batch accepted with
`max_pending_frames = 1` and `max_received_frames = 2` retains keys `[2,3]`
with cumulative ACK 3, raw byte `0x05` is retained literally as `[5]`, and a
structurally consistent 77-byte packet declaring a two-byte compressed body for
one raw frame returns `INVALID_PACKET` with unchanged state, sink, outbox,
events and transitions. The case passes 180 assertions per repeat
in two fresh processes on both pins:

```sh
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.3/Godot_v4.3-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --filter input_send_retransmission --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.7.2/Godot_v4.7.2-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --filter input_send_retransmission --jobs 1
```

Both pins printed `{"passed": true}`. Twenty-nine targeted production mutants
across `input_endpoint.gd` each fail named assertions; none survives. The
record is machine-local. The [coverage certification](README.md#coverage-certification)
recipe already includes this suite on both pins.

## Scoped connect-status convergence audit

The pinned connect-status contract lives in
[`src/network/messages.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/messages.rs#L13-L59):
`ConnectionStatus` has `disconnected: bool`, `last_frame: Frame` and `epoch: u16`,
with `WIRE_LEN = 7` and default `{false, Frame::NULL, 0}`. The doc comment says
the spectator session is the only epoch consumer and the player-mesh
confirmed/freeze folds ignore epoch.
[`decode_connection_status`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/codec.rs#L660-L668)
reads the flag, nullable frame and epoch. The pinned
[`decode_message_roundtrips_every_body_variant`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/codec.rs#L2615-L2709)
test (lines 2615-2709; function at 2616) carries the epoch `513` and `7`
fixtures at lines 2635-2647 and asserts generic and manual round-trips at
2700-2708 (assertion lines 2705-2706).

In [`src/network/protocol/mod.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs)
(SHA-256 `0e9f53032736ac9823f2ce22b59b3056ac8cc0f8667aef68c3f2cc3cd14d9e49`),
[`merge_peer_connect_status`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2855-L2911)
ignores epoch: it never reads or copies the sender field, so the cached epoch
stays 0, and the `hot-join` reactivation seed preserves the cache with
`..*status` at 3813-3826. Per-slot rules (2883-2908) are: both connected use
maximum `last_frame`; both disconnected use minimum `last_frame`; local
connected with remote disconnected adopts `remote.last_frame` exactly (it may
be lower or higher); local disconnected with remote connected keeps the local
freeze frame and does not resurrect; all three disconnected paths set
`disconnected = true`.
[`peer_connect_status_has_disconnect`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L1418-L1420)
is monotone true once any cached slot disconnects and folds into the merge at
2858, 2908 and 2910. The cache is seeded connected at `Frame::NULL` (943-949)
and [`peer_connect_status`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L1468-L1473)
returns it.
[`on_input`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2929-L3160)
classifies the piggybacked ACK, rejects a wrong status count (2940-2949) and
invalid start frame (2951-2959) before changing state, merges gossip at 2970
before both decode-skip paths (the gap early return at 2979-2988 and the
missing-reference branch at 2999-3159), and keeps that merge on a later body
decode failure (3023-3031). `Event::Input` carries
`packet_connect_status_snapshot(&body.peer_connect_status)` at 3121-3134
(helper 2913-2927), the sender's raw packet statuses including epoch rather
than the merged cache. The feature-gated
`#[cfg(feature = "hot-join")]` reactivation floor at 2873-2880 skips remote
disconnected gossip with `last_frame < floor`; default builds do not enable
`hot-join` (`Cargo.toml` `[features]` has no default enabling it), so the
default merge has no floor. That feature-gated behavior is out of scope and
tracked by #50.

Pinned tests cover the default contract: 5703 both-disconnected lowering, 5722
stale higher disconnect, 5735 and 5755 first-disconnect adoption (higher and
lower), 5775 no resurrection by stale connected gossip, 5789 connected
monotonicity, 6538 merge before gap return, 6592 decode guard false only for a
stale pruned reference, 6676 low start with a present reference, 6718 hoisted
merge does not un-converge freeze, and 8771 atomic wrong-status-length
rejection. Feature-gated floor tests at 5826, 5873 and 5915 are not
default-contract evidence.

The GDScript endpoint is a reviewed intentional divergence.
[`input_endpoint.gd`](../../addons/fortress_rollback/protocol/input_endpoint.gd)
`configure` (84-102) initializes per-slot `peer_statuses` and `connect_statuses`
entries to `{disconnected: false, last_frame: -1, epoch: 0}`; the case pins
default cache shape and observable cache independence. After the list-shape
check, `_status_code` (402-410) visits slots in order: a slot's non-`T.Status`
entry, invalid nullable frame or out-of-range epoch returns `INVALID_ARGUMENT`;
a valid-shaped `disconnected = true` or nonzero-epoch slot returns
`UNSUPPORTED_KIND`. It returns on the first failing slot, so an earlier slot's
kind failure beats a later slot's range failure while same-slot range validation
beats the kind check. `poll` validates only non-empty status lists; an empty
Array is its accepted no-status default and leaves the cache unchanged, while
`submit` and `submit_frames` require the exact roster length and reject `[]`
with `INVALID_ARGUMENT`. Outside `running`, `poll` validates supplied non-empty
statuses but returns the handshake poll result without merging valid connected
statuses into `connect_statuses`; invalid disconnected or nonzero-epoch
non-empty lists still return `UNSUPPORTED_KIND`. While running, `poll` merges
supplied statuses into `connect_statuses` at line 141. The four independent
callers (`poll` 129, `receive` 193, `submit` 229, `submit_frames` 267) validate
before planning and reject atomically before any state mutation or commit;
`_receive_frames` is a defensive repeat at 480 that runs after `receive` builds
an uncommitted plan at line 204 and after the running-state gate.
`_merge_statuses` (472-474) updates only `last_frame` to `maxi(existing,
incoming)` in the named cache; it never touches `disconnected` or `epoch`. It
merges `connect_statuses` at poll 141, duplicate submit 238, submit 249 and
`submit_frames` 284, and merges `peer_statuses` at `_receive_frames` 515 for
progress, duplicate, gap and undecodable/missing-reference packets after the
retained-row conflict check at 488-489 returns `CONFLICT` before merging. Local
gap and missing-reference packets still commit connected gossip; a capacity
refusal at 529-531 discards planned gossip; a sink refusal at 533-548 assigns
the planned state (including merged gossip) with `terminated = true`, publishes
no ACK and keeps the accepted prefix; any non-`inputs_received` planned events
(for example lifecycle `network_resumed`) are emitted before `input_failed`.
`_send_input` (443-456) builds each wire `T.Status` fresh with only `last_frame`
copied from `connect_statuses`, so outgoing statuses always have
`disconnected = false` and `epoch = 0`, and `peer_statuses` never feeds packets.
`protocol_codec.gd` and `protocol_validation.gd` preserve disconnect flags and
epochs `0..65535` on the wire (7 bytes per status; `test_protocol_codec.gd`
covers epoch 65535 and this scope's case pins epoch 513's raw wire bytes) while
requiring exact roster status count and valid nullable frames; decoded INPUT
statuses are therefore guaranteed valid shape/range, so `_status_code` on a
decoded INPUT can return only `OK` or `UNSUPPORTED_KIND`. `receive` decodes the
whole packet first, so malformed wire shape, wrong status count, invalid status
frame or start frame, invalid ACK or wrong players return `INVALID_PACKET`
before endpoint state or gossip merge; `INVALID_ARGUMENT` applies to
caller-supplied status lists and a non-byte attributed sender, never decoded
wire INPUT fields. A decoded packet with any disconnected or nonzero-epoch
status returns `UNSUPPORTED_KIND` before handshake-state handling and merges no
slot, even when another slot carries fresh connected gossip.

Reviewed differences: pinned implements connected max plus both-disconnected
freeze minimum, first-disconnect freeze adoption, sticky non-resurrect
disconnected state, monotone has-disconnect and merge-before-skip ordering;
local implements only connected max on separate caches and rejects disconnect
and nonzero-epoch statuses atomically. Pinned epoch rides the wire but the
player-mesh ignores it and preserves cached epoch 0; local codec preserves epoch
wire bytes, the endpoint rejects nonzero epochs on received and caller-supplied
statuses and emits epoch 0. Local raw codec/shape failures and retained-row
`CONFLICT` reject before merging gossip (gap and missing-reference still merge
connected gossip), while pinned wrong length/start reject before its merge but
a later decode/frame-overflow failure keeps merged gossip. Pinned `Event::Input`
carries the raw packet status snapshot; local `status()` exposes separate
`peer_statuses` and `connect_statuses` and `inputs_received` has no full status
vector. Local caller status lists use `INVALID_ARGUMENT` for shape, type and range and
`UNSUPPORTED_KIND` for valid-shaped disconnected/nonzero-epoch, while malformed
wire shape/count/frame/start/ACK/players returns `INVALID_PACKET` and a decoded
wire INPUT with disconnected/nonzero-epoch statuses returns `UNSUPPORTED_KIND`;
`INVALID_ARGUMENT` never applies to decoded wire INPUT fields. Status validation
checks slots in order with same-slot range-before-kind precedence, and every
rejection occurs atomically before any state mutation or commit; the
synchronizing-state ordering and poll empty-list boundaries are now pinned in
the case.

The 225-assertion
[`connect_status_convergence`](../../tests/unit/test_input_endpoint.gd) case
pins default cache shape and observable cache independence,
`submit`/`submit_frames`/`poll` `connect_statuses` maximum merge, stale-lower
non-rewind, duplicate equal merge, differing duplicate `CONFLICT` preservation,
caller and status-view mutation isolation, received `peer_statuses` maximum and
cache separation with four-slot all-slot merges on progress, gap and
missing-reference packets, a synchronizing-state fixture where `poll` ignores
valid connected statuses while validating non-empty disconnected/epoch lists and
`receive` rejects disconnected/epoch wire INPUTs before discarding a valid
connected INPUT, explicit `poll` empty-list and `submit`/`submit_frames`
empty-list rejection boundaries, a 15-entry invalid caller-status table over all
three status surfaces plus four precedence rows (two same-slot range-before-kind
rows and two mixed-slot first-failing-slot rows), and five encoded wire INPUT
rejections (disconnected on one slot with fresh connected gossip on another,
epochs 1/513/65535, and disconnected+epoch) checking codec round-trip, raw
epoch bytes, `UNSUPPORTED_KIND`, unchanged
caches/pending/ACK floor/received/frontier/sink/outbox/events/transitions, and a
valid connected follow-up. The mapped 236-assertion
[`input_ack_admission`](../../tests/unit/test_input_endpoint.gd) case covers
single-slot admission and malformed admission (including disconnected and
nonzero-epoch statuses) atomically. Focused and full-suite runs at seed 1701
pass on both pins twice (two fresh processes per invocation):

```sh
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.3/Godot_v4.3-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --filter connect_status_convergence --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.7.2/Godot_v4.7.2-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --filter connect_status_convergence --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.3/Godot_v4.3-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.7.2/Godot_v4.7.2-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --jobs 1
```

Both pins reported `connect_status_convergence=225` and
`input_ack_admission=236` in both fresh-process repeats; the full suite ran 15
cases with 0 failures on both pins. Twenty-six targeted production mutants
across `_status_code` branches and code swaps, the four independent status
validation call sites (`poll`, `receive`, `submit`, `submit_frames`) plus the
combined receive/_receive_frames gate mutant, `_merge_statuses`
maximum/overwrite/default/slot loop, `_send_input` status copy/peer/flag
emission, `configure` status defaults, and `_receive_frames` gap/missing-
reference merge omissions each fail named assertions; no mutant survives. An
isolated `_receive_frames:480` status-gate removal is equivalent on every
reachable public path because `receive:193` validates the same statuses first;
the combined mutant covers the shared gate, and that equivalence argument is
recorded in the machine-local log (`TOTAL 26 SURVIVED/0`; record:
`progress/session-779-mutants.log`).

## Scoped floor-round admission and freshness audit

The pinned contract lives in
[`src/network/messages.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/messages.rs#L253-L288)
(`FloorRequest { round_seq: u32 }` and
`FloorReply { round_seq: u32, floors: Vec<Frame> }`) and
[`src/network/protocol/mod.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs)
(SHA-256 `0e9f53032736ac9823f2ce22b59b3056ac8cc0f8667aef68c3f2cc3cd14d9e49`).
At lines 61-85, `FLOOR_ROUND_SERIAL_HALF_RANGE = 1 << 31` and
`floor_round_seq_is_newer(candidate, baseline)` returns false for candidate 0,
true for baseline 0, else `distance = candidate.wrapping_sub(baseline);
distance != 0 && distance < HALF_RANGE`; an exact half-range distance is
unordered both ways. `next_floor_round_seq` adds one and skips reserved zero
(`u32::MAX` wraps to `1`). Construction (943-1031) seeds `round_floor` with
`num_players` copies of `Frame::NULL`, zeroes `floor_request_seq`,
`floor_reply_seq` and `floor_prune_seq`, and initializes
`floor_request_needed = false`, `last_floor_request_time = now`,
`pending_floor_request = None` and `floor_round_was_running = false`.
`handle_message` (2502-2607) counts every delivered packet before filtering,
ignores all messages in Shutdown and drops a nonzero bound connection-id
mismatch; `message_allowed_in_current_state` (2609-2637) admits
`FloorRequest`/`FloorReply` only in Running (Initializing/Synchronizing admit
only SyncRequest/SyncReply/Goodbye and a hot-join TargetAck; Disconnected
admits SyncRequest and TargetAck; Shutdown admits none). An admitted packet
refreshes `last_recv_time`; in Running after a warning it clears
`disconnect_notify_sent` and emits `NetworkResumed` before dispatch. In Running
`poll` (floor block 1756-1762), `floor_request_needed` with a strict
`saturating_duration_since(last_floor_request_time) > keepalive_interval`
sends a request and refreshes the timer; requests are issued continuously after
freshness and use a dedicated timer so quality/keepalive cannot starve them.
`set_floor_request_needed` (3189-3191) stores the flag.
`detect_prune_transition` (3200-3205) returns
`floor_round_was_running && !is_running()` and stores the current running state,
firing once on a running-to-pruned edge and not re-firing while pruned.
`send_floor_request` (3209-3215) bumps `floor_request_seq` through
`next_floor_round_seq` and queues a stamped request. `on_floor_request`
(3224-3235) drops reserved `round_seq == 0` and records newest-serial-wins when
none is pending or the incoming seq is serial-newer; equal/older does not
clobber. `has_pending_floor_request` (3238-3240) peeks and
`take_pending_floor_request` (3243-3245) drains. `send_floor_reply` (3249-3254)
echoes the sequence with copied floors and does not check completeness at send.
`on_floor_reply` (3292-3332) drops the whole reply with every floor-round field
untouched unless three guards pass in order: echoed `round_seq` is serial-newer
than `floor_reply_seq`; solicitation holds (reject when `floor_reply_seq == 0`
and `body.round_seq > floor_request_seq`, otherwise reject when
`floor_round_seq_is_newer(body.round_seq, floor_request_seq)`); and
`body.floors.len() >= round_floor.len()`. An accepted reply copies slots
`0..num_players`, ignores excess entries, sets `floor_reply_seq` and checks
invariants. `round_floor` (3337-3342) returns the cached slot or `Frame::NULL`;
`floor_round_is_fresh` (3348-3350) is
`serial-newer(floor_reply_seq, floor_prune_seq)`; `floor_round_diagnostic`
(3353-3359) returns `(floor_request_seq, floor_reply_seq, floor_prune_seq)`;
`reset_floor_freshness` (3365-3368) snapshots
`floor_prune_seq = floor_request_seq`. The invariant checker (3385-3416) is
active only under debug assertions or `feature = "paranoid"`, reports
Critical/Invariant violations through `report_violation!` without panicking and
is a no-op in ordinary release builds; the test-only
`set_round_floor_for_tests` (1435-1447) is out of scope beyond this citation.

Pinned wire: `messages.rs` `encoded_len` (766-862; `LEN_PREFIX = 8` at 770)
computes a floor payload of 4 bytes for a request and `4 + 8 + len*4` for a
reply, then adds the 4-byte discriminant at 862, so a floor body is 8 bytes for
a request and `16 + 4*len` for a reply; `codec.rs::decode_floor_reply`
(823-844) reads a
u32 sequence and a length-prefixed `Vec<Frame>` bounded by remaining packet
bytes, accepts any length (short/excess are endpoint decisions) and allows
`Frame::NULL` while rejecting negative frames below `-1`; variant cases 8/9 are
at 1765/1768. Pinned tests: 5337 prune/length invariant drift, 5985 newer
accepted and postdates prune to fresh, 6026 half-range unordered, 6046
stale/duplicate dropped, 6090 unsolicited dropped, 6140 incomplete dropped,
6190 excess accepted/trailing ignored, 6219 request recorded/echoed,
6262 older request does not clobber newer pending, 6300 wrap accepts post-wrap
and rejects stale pre-wrap reply, 6336 pending request serial order across
wrap, 6357 test seed keeps request seq consistent, 6408 invariant across
send/reply/prune sequence, 6463 invalid serial state reported, 6490 prune edge
fires once, and 7677 poll waits until strictly after interval. Hot-join
reactivation floor tests 5826/5873/5915 are feature-gated and outside this
scope. Pinned `codec.rs` tests 3583, 3609 and 3647 cover nullable, maximum and
negative floor frames, and fixtures 2687-2693 include a `FloorReply`.

The local codec is in `addons/fortress_rollback/protocol/protocol_codec.gd` and
`protocol_validation.gd`: `_write_body` (174-179) writes `round_seq` u32 and,
for `FLOOR_REPLY`, a one-byte count and each floor as signed i32; `_read_body`
(249-257) reads the sequence, rejects a count other than `limits.player_count`
by marking the reader invalid, and reads that many signed i32 floors.
`body_size` (106-116) validates `round_seq` in `0..4294967295`, a 4-byte
request body and, for `FLOOR_REPLY`, exact
`floors.size() == bounds.player_count` with every nullable frame in
`-1..2147483647`, returning `5 + 4 * floors.size()`. Short, empty and excess
floor vectors are therefore rejected at encode (`INVALID_MESSAGE`) and raw
decode mutations (`INVALID_PACKET`), unlike the pinned variable-length wire
vector; `T.Message.floors` is a `PackedInt32Array` and the local reader is
signed, so positive overflow above `2147483647` is not representable through
the floor field while values below `-1` are rejected. The existing mapped
`test_protocol_codec.gd::golden` and `malformed` cases exercise kinds 10/11
round-trip and malformed wire bounds.

`addons/fortress_rollback/protocol/input_endpoint.gd` has no floor-round state
or timers: status lacks `round_floor`, `floor_request_seq`, `floor_reply_seq`,
`floor_prune_seq`, `floor_request_needed`, `last_floor_request_time`,
`pending_floor_request` and `floor_round_was_running`, and the endpoint lacks
every pinned floor method. `receive` (162-216) order is `_gate` (configured,
not terminated, integer nondecreasing clock) -> attributed sender -> codec
decode -> header session/sender -> sync routing -> nonzero/bound connection ->
INPUT roster/status -> line 196-197 kind refusal (`UNSUPPORTED_KIND` for every
other kind when lifecycle is disabled), before handshake-state branching. With
lifecycle disabled, valid `FloorRequest`/`FloorReply` return `UNSUPPORTED_KIND`
in running, configured-initializing and begun-synchronizing states with
unchanged status/outbox/events/transitions/sink and `TERMINATED` once
terminated; wrong attributed sender, foreign header sender/session, zero or
bound-mismatched connection and malformed wire floor packets return
`WRONG_SOURCE`, `WRONG_CONNECTION` or `INVALID_PACKET` before the kind refusal;
an earlier clock returns `INVALID_ARGUMENT`; calls use nondecreasing timestamps
and a submitted frame's connected follow-up `INPUT_ACK` remains admissible and
releases the pending frame. With lifecycle enabled, initialized-not-begun
returns `WRONG_STATE`; synchronizing without mismatch returns `OK` and
discards valid floor kinds unchanged while a malformed floor packet stays
`INVALID_PACKET`; synchronizing with a sticky handshake mismatch returns
`WRONG_STATE`; a running interrupted endpoint returns `UNSUPPORTED_KIND`
because `endpoint_lifecycle.gd::receive_control` reaches its default branch
(127-128) after `received(plan)` mutates only the uncommitted plan, so
`receive` returns the error without `_commit` and liveness, interrupted state,
state, clock, outbox, events, transitions and sink stay unchanged; a later
valid keepalive is accepted, refreshes liveness and emits one
`network_resumed`; closed terminated lifecycle endpoints return `TERMINATED`.
`endpoint_lifecycle.gd::poll` queues only `QUALITY_REPORT`/`KEEP_ALIVE` packets
on its timers plus `network_interrupted`/`disconnected` liveness events on
silence, and has no `FloorRequest` branch. Fixed-membership local sessions exclude the N≥4
relay-floor round machinery ([peer session](../peer-session.md)).

The reviewed divergence is `intentional-divergence`/`divergent`: pinned
implements wrapping serial-ordered request/reply plumbing with bootstrap
solicitation guard, complete-vector rewrite, excess-entry tolerance,
post-prune freshness snapshots, prune-edge detection, continuous
keepalive-cadence emission and debug/paranoid invariant diagnostics; local
preserves wire kinds 10/11 and nullable/shape validation in its own FRGP layout
but requires exact roster-length floor vectors and refuses floor kinds at the
endpoint without any floor state, timers, freshness or prune API.

The 172-assertion
[`floor_round_admission`](../../tests/unit/test_input_endpoint.gd) case pins
request round-trips at sequences 0, 1 and 4294967295 with exact 48-byte
packets, 4-byte bodies and little-endian raw bytes, out-of-range sequence,
truncation and trailing rejects; 2-slot `[-1, 2147483647]` and 4-slot
`[-1, 0, 17, 2147483647]` reply round-trips with exact 57/13 and 65/21
packet/body layouts, raw count/sequence/floor bytes, invalid frame and vector
rejects at encode and raw decode including well-formed zero-, one- and
three-entry vectors under exact roster validation; monotonic clock progression
across refusal, precedence, malformed and ACK calls; lifecycle-disabled running,
initializing,
synchronizing and terminated boundaries plus source/session/connection/malformed
precedence, clock and `INPUT_ACK` follow-up; lifecycle-enabled initializing,
synchronizing (clean and sticky mismatch), running interrupted atomic refusal
with liveness resume and terminated gate; floor-free poll cadence and absent
status keys/methods. Focused and full-suite runs at seed 1701 pass twice per pin
(two fresh processes per invocation):

```sh
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.3/Godot_v4.3-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --filter floor_round_admission --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.7.2/Godot_v4.7.2-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --filter floor_round_admission --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.3/Godot_v4.3-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --suite res://tests/unit/test_protocol_codec.gd --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.7.2/Godot_v4.7.2-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --suite res://tests/unit/test_protocol_codec.gd --jobs 1
```

Both pins reported `floor_round_admission=172` in both fresh-process repeats;
the mapped 25 cases (16 in `test_input_endpoint.gd` and 9 in
`test_protocol_codec.gd`, with `golden` at 78 and `malformed` at 23 assertions
per repeat) passed with 0 failures on both pins. Twenty-six targeted
production mutants across `input_endpoint.gd`, `endpoint_lifecycle.gd`,
`protocol_codec.gd` and `protocol_validation.gd` (line-196 gate removal/code
swap and per-kind omissions, source/session/connection precedence,
synchronizing discard, receive commit-on-error, lifecycle default OK and
liveness removal, codec floor sequence/count/loop/null/count-equality and
validation frame-range/floor-count/size/round-seq checks) each fail named
assertions; no mutant survives (`TOTAL 26 SURVIVED/0`; machine-local record:
`progress/session-780-mutants.log`; restore check clean).

## Scoped checksum report admission and retention audit

The pinned contract lives in
[`src/network/messages.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/messages.rs#L200-L227)
(`ChecksumReport { checksum: u128, frame: Frame, basis_token: u64 }`), with
the decoder accepting non-negative frames through `i32::MAX`, rejecting
`Frame::NULL`, and treating `basis_token` as the additive token of frozen-slot
converged boundaries at or below the frame; a checksum compares only with a
local history entry carrying the same token. `encoded_len` at 791 is
`16 + FRAME + 8`, or 28 body bytes. `src/network/codec.rs:1755-1759` decodes
variant `6` with a non-null frame and basis token; the positive maximum
checksum vector at `codec.rs:3630-3637` round-trips, and
`decode_message_rejects_negative_checksum_frame` (function at 3665, test at
3664-3681) rejects `Frame::NULL` and `Frame::new(-2)`. The v6 wire fixture at
`src/network/wire_golden_v6.rs:193-198` carries checksum `0x2122...2F30`,
frame `88` and basis token `0x0102030405060708`.

[`src/network/protocol/mod.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs)
(SHA-256 `0e9f53032736ac9823f2ce22b59b3056ac8cc0f8667aef68c3f2cc3cd14d9e49`)
declares `pending_checksums` and parallel `pending_checksum_basis_tokens`
maps at 521-529, initialized empty at 1071-1074 and hard-capped at
`ProtocolConfig::max_checksum_history` regardless of report order; 1211-1228
exposes `pending_checksums_len` in `PeerMetrics`. `on_checksum_report`
(3419-3464) uses `DesyncDetection::On` interval or reports one
`Warning`/`Configuration` violation with interval `1` when desync detection is
off; that pinned warning branch at 3423-3427 remains source-observed and
untested upstream, and the pinned test comment at 6845 explicitly says the
warning cannot be tested there. The local interval-zero disabled counterpart
is pinned below. On saturation at `max_history` the handler computes
`frames_to_subtract = history_frames.saturating_sub(1).saturating_mul(interval_frames)`
with saturating `i32` conversion, retains entries `>= safe_frame_sub!(body.frame,
frames_to_subtract, ...)` in both maps, inserts `body.frame -> checksum` and
`body.frame -> basis_token`, then unconditionally pops lowest frames while over
the cap, removing the matching basis token. `pending_checksum_basis_token`
(3470-3474) returns the stored token or `0`. `send_checksum_report`
(3562-3574) queues the full report through `queue_message` with no state or
schedule guard; `p2p_session.rs:17171-17202` supplies the cadence and token as
context only. `handle_message` (2502-2564) counts packets before filtering,
ignores Shutdown, filters nonzero bound connection-id mismatch, and dispatches
after the state filter; `message_allowed_in_current_state` (2609-2636) admits
`ChecksumReport` only in Running. State admission at 2609-2636 and admitted
packet liveness refresh at 2547 are source-observed and shared with the
existing `receive-refresh-and-resume` and accepted-request scopes; an admitted
Running packet refreshes `last_recv_time` and after an interruption warning
emits `NetworkResumed` before dispatch. Pinned tests `6834`, `6858`, `6916`,
`6975`, `7325`, `8360` and the `INV-PROTO-7` property block at 11638-11733
cover storage, cap, basis-token pruning, descending streams, metrics and
queueing only.
`handle_message_drops_gameplay_messages_while_synchronizing_without_side_effects`
at 5091 includes a `ChecksumReport` in its drop matrix, and
`network_resumed_event_after_interrupt` at 5192 exercises the shared
admitted-packet resume path with `KeepAlive`; neither tests a desync-off
warning. The pinned config default 32 (`src/sessions/config.rs:716`) and
validation rejecting `< 1` while accepting large values (918-927, tests
2273/2297/2320) are owned by the separate
[configuration scope](#scoped-configuration-audit) decision
`checksum-history-default-and-upper-bound`; this audit does not restate that
divergence.

Local [`protocol_types.gd`](../../addons/fortress_rollback/protocol/protocol_types.gd)
defines FRGP v3 kind `CHECKSUM_REPORT = 7` (11-24); `Message` (72-116) carries
`frame: int` and `checksum: PackedByteArray` with no `basis_token` member.
`protocol_validation.gd:100-101` returns body size 20 only for non-null
`frame(message.frame, false)` and `checksum.size() == 16`, else `-1`.
`protocol_codec.gd:169-171` writes signed i32 frame then checksum bytes and
`244-246` reads them; the 44-byte FRGP v3 header puts body offset at 44, body
length at 40 and kind at 6, so the packet is 64 bytes with a 20-byte body,
little-endian frame at 44..47, checksum at 48..63 and no basis-token or
trailing bytes. The `golden.json` key `7` fixture is the
frame=2147483647/checksum token fixture; mapped codec cases `golden`,
`malformed` and `truncation` pass 78, 23 and 1137 assertions per repeat, with
`malformed` patching offset 44 to `0xffffffff` and `truncation` sweeping
truncated and trailing packets. Frame and checksum domains match: accept
`0..2147483647` and 16 bytes, reject null/negative/overflow and wrong widths as
`INVALID_MESSAGE` encode or `INVALID_PACKET` raw decode.

[`input_endpoint.gd`](../../addons/fortress_rollback/protocol/input_endpoint.gd)
`send_checksum` (636-649) calls `_gate` (390-399) for `BUSY`, unconfigured
`WRONG_STATE`, terminated `TERMINATED` and invalid-clock `INVALID_ARGUMENT`;
requires lifecycle enabled and handshake state `running` else `WRONG_STATE`;
validates integer, non-null frame and 16-byte `PackedByteArray` checksum else
`INVALID_ARGUMENT`; builds one local-layout report with local identity, copies
checksum bytes and appends one packet before commit, with no event or
transition trace. `_commit` (590-612) refreshes `last_send_us` when lifecycle
is enabled and outbox is non-empty; refused sends preserve all queues and
state. No cadence, frame-zero, alignment, basis-token or desync guard exists.
`receive` (162-216) orders `_gate`, attributed sender type/equality, decode,
header session/sender, sync routing, nonzero and bound connection id, INPUT
roster/status, then lines 196-197 refuse every kind other than INPUT/INPUT_ACK
with `UNSUPPORTED_KIND` when lifecycle is disabled before handshake-state
branching. Disabled running, configured-initializing and begun-synchronizing
states refuse atomically and keep malformed/source/connection precedence;
terminated returns `TERMINATED`. Lifecycle-enabled initializing/not-begun
returns `WRONG_STATE`; synchronizing without mismatch returns `OK` with
complete liveness/clock/state preservation; sticky-mismatch synchronizing
returns `WRONG_STATE`; terminated returns `TERMINATED`. Running uses
[`endpoint_lifecycle.gd`](../../addons/fortress_rollback/protocol/endpoint_lifecycle.gd)
`receive_control` (78-129): `received(plan)` (71-76) first refreshes
`last_recv_us` and clears `interrupted` with `network_resumed`, then the
checksum branch (97-98) appends an owned `checksum_received` event; no outbox,
transition, pending map, desync-off warning, cap or interval/frame/future/
conflict validation exists, so repeated/conflicting/off-grid/high reports all
return `OK` with independent events. The endpoint status lacks
`pending_checksums`, `pending_checksum_basis_tokens` and
`pending_checksums_len`, and it lacks `pending_checksum_basis_token` and
`send_checksum_report` while exposing `send_checksum`. Lifecycle event-capacity
overflow follows `_commit` (590-612): it terminates, stores `now_us` as the
attempted clock, reserves fatal `event_capacity_exceeded` with
`terminal_cause`, returns `BACKPRESSURE` and publishes prior events plus the
fatal event on drain. Combined interruption and overflow is reviewed atomic
terminal refusal: overflow commits only terminal flags/clock and the reserved
fatal event, leaving committed `last_recv_us`, `last_send_us` and
`interrupted` unchanged; the fatal `terminal_cause` carries the uncommitted
`[network_resumed, checksum_received]` plan. That queue contract stays the
reviewed event-surface decision
([protocol event variants](#protocol-event-variants)) and the lifecycle
contract ([peer lifecycle](../peer-lifecycle.md#game-checksums)).

Local retention and comparison live in
[`FortressPeerChecksums`](../../addons/fortress_rollback/core/peer_checksums.gd),
configured by
[`peer_session.gd`](../../addons/fortress_rollback/core/peer_session.gd#L176-L183)
with interval (or `0` when lifecycle/desync disabled), lifecycle
`max_checksum_frames` (default 128, validated `1..4096` at
`lifecycle_types.gd:21,38-40`) and `max_ahead = max_prediction_frames +
max_input_delay(config)`. `configure` (18-26) sets `_next = interval`,
per-peer remote maps, `_sent = -1` and `_verified = 0`. `receive` (29-47) has
exact precedence: interval 0 returns `OK` without storage; abandoned peer
returns `OK` without storage; invalid reports (negative or `> FRAME_MAX`
frame, checksum width not 16, off-grid `frame % interval != 0`, or frame 0)
return `PROTOCOL_FAILED`/`invalid_checksum_report`; future reports above
`mini(FRAME_MAX, current + max_ahead)` return `future_checksum_report`; then
stale `frame < _floor()` returns `OK`; same-frame equal checksums return
idempotent `OK`, changed ones return `conflicting_checksum_report`;
`reports.size() >= capacity` returns `checksum_capacity_exceeded`; otherwise
it stores `checksum.duplicate()`; failures carry owned peer bytes (148-150).
`peer_session.gd:1048-1055` `_collect_events` turns every non-OK tracker result
(`invalid_checksum_report`, `future_checksum_report`,
`conflicting_checksum_report` and `checksum_capacity_exceeded`) into
`_fatal_event = _owned_event(_checksums.failure)` and `_core.terminate(code)`,
so every non-OK tracker result terminates the fixed-membership session;
`scheduled` history-unavailable failure also terminates through
`peer_session.gd:1153-1155` and `_checksum_failure` at `1203-1208`.
`checksum_invalid` proves the frame-zero and off-grid receive path end-to-end.
`scheduled` (51-75) uses strict
confirmed/ceiling and current bounds (`_next <= min(confirmed_frame,
confirmation_ceiling)` and `_next <= current_frame`), retains saved checksums
into bounded local history evicting the lowest local frame at capacity and
returns an owned duplicate; a late boundary with `_next < current_frame` and
`pending_rollback_frame == -1` records
`HISTORY_UNAVAILABLE`/`checksum_history_unavailable` at `_next` and returns
`{}`, while `pending_rollback_frame != -1` with `_next > pending_rollback_frame`
returns `{}` without failure. `needs_send` (78-79) is `_sent < frame`; `sent`
(82-94) updates sent, advances `_next = frame + interval` only when every peer
has sent `>= frame`, then prunes remote reports below `_floor()`;
`abandon` (99-102) pins sent to `FRAME_MAX`, clears peer reports and marks
abandoned; `compare` (105-134) compares frames strictly below
`min(confirmed_frame, confirmation_ceiling)`: matching reports erase the
remote entry and increment bounded `_verified`, while a mismatch returns
`DESYNC` with exact owned `{kind:"desync_detected", peer, frame,
local_checksum, remote_checksum}`, retains the mismatched report and leaves
`_verified` unchanged; `status` (137-141) returns exact `next_frame`,
`local_frames`, per-peer `remote_frames` counts and `verified_reports`;
`_floor` (144-145) is `maxi(interval, _next - capacity * interval)`. No local
message or tracker record carries a basis token. Fixed-membership sessions use
this tracker for scheduled cadence and comparison (context:
[peer lifecycle](../peer-lifecycle.md#game-checksums)). Mapped
`test_peer_lifecycle.gd` cases `healthy_exchange`, `real_desync`,
`checksum_conflict`, `checksum_future`, `checksum_invalid`, `stale_checksum`
and `checksum_capacity` pass 1823, 618, 56, 54, 72, 278 and 58 assertions per
repeat. The new 13-assertion `test_peer_checksum_repair.gd::disabled_tracker_is_inert`
case configures two remote slots at interval 0 and pins direct disabled
`receive` returning `OK` without storage for valid, conflicting, frame-zero,
wrong-width and far-future reports, `scheduled` returning `{}` without failure,
`compare` returning `OK`, and unchanged `next_frame`, `local_frames`,
`remote_frames` and `verified_reports` status count maps. The new
636-assertion `test_peer_lifecycle.gd::disabled_checksums` case builds real
encoded 2-peer `checksums_enabled = false` and 3-peer `desync_interval = 0`
meshes, runs warmup gameplay, constructs a valid authenticated
`CHECKSUM_REPORT` through the sender endpoint, and delivers it to a running
target: every peer keeps running/`OK`, lifecycle, current/confirmed/pending/
failure fields, tracker status, canonical game bytes and callback-request
counts are unchanged, no event or transition is published, warmup/poll/step
traffic emits no `CHECKSUM_REPORT`, and confirmation never regresses. Both
cases pass 13 and 636 assertions per repeat on both pins at seed 1701. Two
targeted `peer_checksums.gd` mutants (interval-0 receive returning failure and
removing the scheduled interval-0 guard) fail named assertions (5 direct and
37 mesh assertions, and 2 direct assertions, respectively) with restore clean.
The pinned warning branch at 3423-3427 remains source-observed upstream; this
local disabled counterpart does not claim pinned warning coverage.

The reviewed divergence is `intentional-divergence`/`divergent`: pinned wire
body is 28 bytes at discriminant 6 with basis token; local body is 20 bytes at
kind 7 with 44-byte header and no basis token. Pinned send queues without
guards while local `send_checksum` gates clock, lifecycle/state, frame and
checksum and queues one packet with no trace. Pinned `on_checksum_report`
stores into capped pending/basis-token maps with desync-off warning and
interval-window prune; local endpoint has no checksum retention or warning and
returns owned events or `UNSUPPORTED_KIND`/`WRONG_STATE`/`OK` discard/
`TERMINATED` by lifecycle state. Local retention is eagerly validated in
`FortressPeerChecksums` with no basis token, different capacity/default
(config scope), strict `< min(...)` comparison and separate history ownership;
every non-OK tracker result terminates the fixed-membership session through
`peer_session.gd:1048-1055`. The wire, endpoint and end-to-end frame-zero
divergence are documented in the
[input exchange](../input-exchange.md#checksum-report-admission-and-retention-divergence).

The 220-assertion
[`checksum_report_retention`](../../tests/unit/test_input_endpoint.gd) case
(split into `_checksum_wire_checks`, `_checksum_endpoint_checks` and
`_checksum_tracker_checks` with explicit `checksum`/`short_checksum` inputs)
pins wire round-trips at frames 0, 1, 305419896 and 2147483647 with exact
64-byte packets, 20-byte bodies, little-endian offset-44 frame bytes,
offset-48..64 checksum bytes and no trailing basis token; invalid encode
frames `-1/-2/2147483648/4294967295` and widths `0/15/17`; raw decode
null/negative frame mutations, truncation/trailing, 63/64 packet cap and
framing-consistent 63-byte packets declaring a 19-byte body plus 65-byte
packets declaring a 21-byte body (both `INVALID_PACKET`);
zero/0xff public-boundary ownership; send state/clock/frame/checksum refusals
with preserved status/queues, successful sends at frames 0/3/2147483647 with
exact packets and `last_send_us` refresh, outbox cap 1 `BACKPRESSURE`
preservation and same/next-clock retry; receive lifecycle running
frame 0/off-grid/high/repeated/conflicting owned events, liveness refresh and
absent pinned keys/methods, interrupted `[network_resumed, checksum_received]`
order, event-cap-1 fatal `BACKPRESSURE` preserving the prior event,
earlier-clock/type/source/header/malformed/connection precedence,
disabled-state atomic `UNSUPPORTED_KIND` and terminated gate, lifecycle
initializing/synchronizing/mismatch/terminated gates, and combined
interruption+overflow with `max_events=1`: `BACKPRESSURE`, terminated state,
attempted `now_us` 600000, unchanged committed `last_recv_us` 1/
`last_send_us` 500002/`interrupted` true, and drained `network_interrupted`
plus `event_capacity_exceeded` whose `terminal_cause` is `[network_resumed,
checksum_received]`; a drained one-slot variant removes the queued interruption
event while still interrupted before the receipt and asserts `BACKPRESSURE`,
only the fatal diagnostic with both planned causes, unchanged receive
clock/interruption and advanced operation clock. Tracker assertions cover initial status, interval-zero
disabled acceptance, owned invalid failures, future equality and overflow,
raised-floor precedence (off-grid 75 and future 70 still fail rather than
stale `OK`), idempotent duplicate/storage ownership/conflict, capacity,
`needs_send`/`sent` all-peer/floor/prune/stale/at-floor boundaries, abandon
clear/flag/sent, floor formula, status counts and owned fail peer. Direct
`scheduled`/`compare` assertions use test-only `ChecksumStatus`/`ChecksumSource`
stub objects (matching `peer_checksums.gd:54`'s `RefCounted` status contract)
covering confirmed/ceiling strict bounds and equality, owned returned/local
checksum storage against later source mutation, lowest-frame capacity
eviction, late missing-boundary failure `{kind:"checksum_history_unavailable",
frame:10}`, rollback exemption returning `{}` without failure, compare strict
`< min(confirmed_frame, confirmation_ceiling)` exclusion at exact confirmed
and ceiling bounds, matching compare erasure/bounded increment, and owned
`desync_detected` mismatch diagnostics with retained remote report and
unchanged `verified_reports`, and mutating both diagnostic checksum fields
before re-running compare confirms they do not alias tracker storage. The mapped 72-assertion `checksum_invalid`
case captures a real report, rewrites frame 0 (and a second mesh's off-grid
`current_frame + 1` with interval 10) into valid encoded `CHECKSUM_REPORT`
packets and delivers them through real mesh receive, asserting endpoint `OK`,
session `lifecycle == TERMINATED`/`reason == PROTOCOL_FAILED` and drained
`invalid_checksum_report` events. Focused and full mapped runs at seed 1701
pass twice per pin (each invocation runs two fresh processes) with 0 failures:

```sh
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.3/Godot_v4.3-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --filter checksum_report_retention --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.7.2/Godot_v4.7.2-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --filter checksum_report_retention --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.3/Godot_v4.3-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --suite res://tests/unit/test_protocol_codec.gd \
  --suite res://tests/unit/test_peer_lifecycle.gd --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.7.2/Godot_v4.7.2-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --suite res://tests/unit/test_protocol_codec.gd \
  --suite res://tests/unit/test_peer_lifecycle.gd --jobs 1
```

Both pins reported `checksum_report_retention=220` and `checksum_invalid=72`
in every repeat; the mapped 43 suite-case records (17
`test_input_endpoint.gd`, 17 `test_peer_lifecycle.gd` and 9
`test_protocol_codec.gd`) passed with 0 failures on both pins, including
`golden=78`, `malformed=23`, `truncation=1137`, `healthy_exchange=1823`,
`real_desync=618`, `checksum_conflict=56`, `checksum_future=54`,
`stale_checksum=278`, `checksum_capacity=58` and `checksum_invalid=72`.
Forty-one targeted production mutants across `input_endpoint.gd`,
`endpoint_lifecycle.gd`, `protocol_codec.gd`, `protocol_validation.gd` and
`peer_checksums.gd` each fail named assertions; no mutant survives
(`TOTAL 41 SURVIVED/0`; machine-local record:
`progress/session-781-mutants.log`; restore check clean). That includes the new
overflow plan-commit, scheduled strict-bound/rollback/eviction and compare
boundary/mismatch/verified mutants. Unobservable aliases are recorded as
equivalent rather than claimed as killed mutants: removing
`input_endpoint.gd:651` or `endpoint_lifecycle.gd:98` `.duplicate()`, and
switching `put_32`/`put_u32` or signed/unsigned codec frame writer/reader
aliases, are observationally equivalent on the validated public boundaries
(packet encoding completes before return, receive decodes a fresh message and
drain deep-copies events, and validation admits only `0..2147483647` while
rejecting high-bit decode as `INVALID_PACKET`). The mutation log records those
three arguments under `EQUIVALENT (not counted)`.

## Scoped datagram budget and message accounting audit

The pinned source is
[`src/network/protocol/mod.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs)
(SHA-256 `0e9f53032736ac9823f2ce22b59b3056ac8cc0f8667aef68c3f2cc3cd14d9e49`).
Constants at 89-93 define `UDP_HEADER_SIZE = 28`,
`PORTABLE_DATAGRAM_PAYLOAD_THRESHOLD = 1200` and
`IPV4_UDP_PAYLOAD_FRAGMENTATION_THRESHOLD = 1472`. `Message::encoded_len`
([`messages.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/messages.rs#L756-L863),
899-911) is arithmetic: an 8-byte header plus a 4-byte variant tag plus the
payload (for example `Input` uses two 8-byte collection lengths, two 4-byte
frames, 7 bytes per `ConnectionStatus` at `messages.rs:44-49` and raw input
bytes; `ChecksumReport` at 791 is `16 + 4 + 8 = 28` body bytes). The property
test at
[`codec.rs:3388-3403`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/codec.rs#L3388-L3403)
(function 3395) asserts `encoded_len == encode(..).len()` for every message
variant, and `messages.rs:1322-1334` pins the 36-byte v1 `Input` layout. No
path rejects, truncates or fragments a message at either threshold.

`queue_message` (mod.rs:2439-2496) computes the full `encoded_len`. An inclusive
`>= 1200` check at 2447 increments saturating
`portability_risk_messages_sent` (fields 501-507, zeroed at 1054-1065),
emits one `ViolationSeverity::Warning`/`ViolationKind::NetworkProtocol`
diagnostic when `portability_warning_sent` is false, and latches that flag
true. An inclusive `>= 1472` check at 2464 increments saturating
`fragmentation_risk_messages_sent`, emits one
`ViolationSeverity::Error`/`ViolationKind::NetworkProtocol` diagnostic once
through `fragmentation_alarm_sent`, and latches it. It then increments
saturating `packets_sent`, sets `last_send_time = now()`, adds `encoded_len`
to saturating `bytes_sent`, records one saturating
`messages_sent_by_kind` bucket, and pushes the message to `send_queue`.
`queue_message` itself has no state or queue-cap guard; guards are caller-side
(for example `send_input` Running at 1928-1934 and `queue_goodbye`
Disconnected/Shutdown at 1503-1513). Fields 482-507 also hold
`packets_received`, `bytes_received`, receive-kind counts and input
compression totals. Pinned `mtu_guard_counts_inclusive_boundaries_and_diagnoses_once`
(mod.rs:7101-7143; helper 7073-7099 constructs a real `Input` message at each
exact length) queues 1199/1200/1471/1472: portability is 3
(1200/1471/1472), fragmentation is 1 (1472), and the observer records one
warning containing `encoded_bytes=1200`/`threshold=1200` and one error
containing `encoded_bytes=1472`/`threshold=1472`.
`mtu_fragmentation_counter_saturates` (7145-7166) presets both counters to
`u64::MAX` and flags true, queues a 1472-byte message, and observes both
remain `u64::MAX`. Byte/packet/per-kind saturation is source-observed through
`saturating_add` and `MessageKindCounts::record` (`metrics.rs:985-990`), not
independently tested: `message_kind_counts_record_get_and_total_saturate`
(metrics.rs:1582-1596) uses small counts. Per-endpoint-era warning/alarm reset
is also source-observed; the feature-gated hot-join snapshot test
(mod.rs:7168-7189, `hot-join` only) checks counters on a fresh endpoint.

`handle_message` (mod.rs:2502-2607) increments saturating `packets_received`,
adds `msg.encoded_len()` to saturating `bytes_received`, and records
`messages_received_by_kind` at 2505-2514. This precedes the Shutdown early
return (2516-2520), nonzero connection-id filter (2522-2526),
`message_allowed_in_current_state` filter (2528-2535; helper 2609-2637),
unbound Goodbye filter (2537-2544), liveness refresh (2546-2547),
`NetworkResumed` recovery (2549-2554) and body dispatch (2556-2606). Pinned
`peer_metrics_receive_accounting_counts_every_message_before_filters`
(7232-7283) asserts three wrong-connection-id bodies count packets/bytes/per
kind, and after Shutdown asserts only `packets_received` for the added
KeepAlive (`mod.rs:7274-7282`); the `bytes_received` and
`messages_received_by_kind` increments at 2513-2514 for that Shutdown packet
are source-observed and not asserted by the test.
`handle_message_drops_gameplay_messages_while_synchronizing_without_side_effects`
(5091-5167) covers the state-drop side effects only, not receive counters.
Admitted-packet liveness refresh and resume remain shared with the
[receive-refresh-and-resume scope](#scoped-running-liveness-audit).

`peer_metrics()` (mod.rs:1205-1229) returns a copyable `PeerMetrics` snapshot
valid from construction, with no state or elapsed-time gate. `PeerMetrics`
([`metrics.rs:1004-1138`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/metrics.rs#L1004-L1138))
has 15 fields: u64 counters `bytes_sent`, `bytes_received`, `packets_sent`,
`packets_received`, per-kind `messages_sent_by_kind`/`messages_received_by_kind`
(23 label categories and saturating buckets at `metrics.rs:800-847,950-991`),
`input_bytes_pre_compression`, `input_bytes_post_compression`,
`portability_risk_messages_sent`, `fragmentation_risk_messages_sent`; and
gauges `pending_output_len`, `pending_checksums_len`, `ping_ms` (u128),
`remote_frame_advantage` and `average_frame_advantage` (i32). Byte counts are
exact encoded Fortress payload bytes, excluding UDP/IP headers; sent counts
are enqueue demand rather than socket acceptance, received counts precede
filtering, and each endpoint owns its snapshot. Pinned tests:
`peer_metrics_send_accounting_matches_wire_bytes_and_kinds` (7191-7230)
compares `bytes_sent` with recomputed `encoded_len` for KeepAlive/QualityReply/
InputAck bodies and checks kind totals and zero receive;
`peer_metrics_receive_accounting_counts_every_message_before_filters`
(7232-7283) covers wrong-connection-id pre-filter receive counts and only
the Shutdown packet counter;
`peer_metrics_records_input_compression_bytes` (7286-7322) covers compression
totals; `peer_metrics_snapshot_reports_connection_gauges` (7325-7338) checks
`ping_ms` 42, `remote_frame_advantage` -3, `pending_checksums_len` 2 and
`pending_output_len`; `PeerMetrics::default` zero is checked at
`metrics.rs:1599-1616`. `network_stats()` (mod.rs:1161-1203) stays owned by
the [pacing and network statistics audit](#scoped-pacing-and-network-statistics-audit):
it requires Synchronizing/Running and one whole elapsed second, derives
`kbps_sent` from `bytes_sent + packets_sent * 28`, and reads `send_queue_len`
from `pending_output.len()`. `PeerMetrics` reuses those byte/packet counters
and connection gauges under that scope's ownership; `ping` and the TimeSync
frame-advantage gauges are reviewed there. Input compression totals belong to
the [input send scope](#scoped-input-send-and-retransmission-audit), and
`pending_checksums_len` to the [checksum scope](#scoped-checksum-report-admission-and-retention-audit);
this audit does not re-claim their underlying semantics.
[`P2PSession::peer_metrics`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L11655-L11690)
exposes the endpoint snapshot per remote or spectator handle and errors on
other handles; `P2PSession::metrics` (12452-12456) merges adapter
`SocketMetrics` into `SessionMetrics`. The cited tests do not saturate
bytes/packets/per-kind/compression counters or reset threshold flags for a new
endpoint era; those stay source-observed only.

Local FRGP v3 in [`protocol_codec.gd`](../../addons/fortress_rollback/protocol/protocol_codec.gd#L8-L52)
uses a 44-byte header. [`protocol_validation.gd`](../../addons/fortress_rollback/protocol/protocol_validation.gd#L11-L93)
bounds `max_packet_bytes` to `44..1048576` (11-16), requires `SYNC_REQUEST`/
`SYNC_REPLY` advertised caps in the same range (19-21,71-72), and computes
`INPUT` body size as `16 + players + 7 * statuses + data` (74-93; sync body
at 66-73); [`handshake_types.gd:30-41`](../../addons/fortress_rollback/protocol/handshake_types.gd#L30-L41)
enforces the same `44..1048576` option range at line 37.
[`handshake.gd`](../../addons/fortress_rollback/protocol/handshake.gd#L21-L65)
loads the local cap into codec limits, initializes `remote_packet_bytes` to it
(28-35,51-65), and advertises it in sync packets (258-270); only an accepted
reply lowers it through `min` (198-208), and status/getter expose the result
(156-162). Requests, duplicates, mismatches and failures do not bind it.
Codec encode rejects a body over `max_packet_bytes - 44` with `LIMIT_EXCEEDED`
(21-25), decode rejects a packet over `max_packet_bytes` before allocating a
reader (43-52), and endpoint receive maps codec failure to `INVALID_PACKET`
before state changes ([`input_endpoint.gd:166-176`](../../addons/fortress_rollback/protocol/input_endpoint.gd#L166-L176)).

`FortressInputEndpoint` configure computes `local_width`, `remote_width` and
`overhead = 60 + max(local_slots, remote_slots) + 7 * player_count`, rejects
caps below `overhead + max(widths)` (48-63), and stores the cap in codec
limits (68-73). `_send_pending` (428-440) uses batch width
`local_slots * input_width`, its own overhead
`60 + local_slots + 7 * player_count`, `packet_bytes = min(local cap,
remote_packet_bytes)`, and `count = clampi((packet_bytes - overhead) / width,
1, max_input_frames)`; `_send_input` (443-456) writes one exact INPUT packet
and updates `last_sent_frame`. Local configure rejects a cap below one frame
(`overhead + max(widths)`), so a conforming peer's accepted advertisement fits
at least one frame and `_send_pending` enforces the narrowed cap by truncating
later batches or rejecting over-cap inbound packets. The codec and handshake
advertised-cap validation separately allow `44..1048576`, so a non-conforming
reply can bind a cap below one frame; `_send_pending`'s
`clampi((packet_bytes - overhead) / width, 1, max_input_frames)` floor then
queues one frame encoded against the local cap, so the packet can exceed the
remote's advertised cap (for example, a 44-byte sync advertisement can bind
while the local cap is larger). The peer rejects the over-cap packet and the
retry repeats. These send-path encodes do not latch a caller-visible message
and stay outside the configure decode-gate scope. This remains a reviewed
divergence
from pinned `queue_message`, which only counts/warns/alarms at 1200/1472 and
never fragments or rejects a message. Local has no 1200/1472 thresholds,
portability/fragmentation counters, warning/alarm latches, violation observer,
byte/packet/kind/compression accounting, or `peer_metrics` snapshot.

The standalone (lifecycle-disabled) endpoint status has exactly 20 keys and
the handshake status exactly 13 keys, with no overlap with any of the 15
`PeerMetrics` field names (`input_endpoint.gd:316-327`;
`handshake.gd:156-157`). A lifecycle-enabled endpoint status adds its 13
lifecycle keys for 33 keys total (`endpoint_lifecycle.gd:9-35`), overlapping
the pinned field names only on `remote_frame_advantage` and
`average_frame_advantage`; those reviewed gauges remain owned by the pacing
scope. The endpoint and `FortressPeerSession` expose no `peer_metrics`,
`metrics`, `network_stats`, `socket_metrics`, `push_violation_observer` or
`violations` methods, and their script properties contain no pinned metric
names. Transition records (`input_endpoint.gd:569-578`) carry only
action/disposition/frame/pending data. Session `diagnostics()` peer rows
publish `index`, `state`, `pending_frames`, `last_received_frame`,
`last_acked_frame`, `round_trip_time_ms` and `average_frame_advantage` plus
`dropped`, `departed` or `freeze_frame` where applicable, while the top-level
report publishes `schema`, frame/lifecycle/reason/failure fields,
`frames_ahead`, `statistics` and optional `trace` (`peer_session.gd:640-679`);
those fields and diagnostics remain owned by existing contracts, not a
`PeerMetrics` replacement. Local `statistics` engine counters also belong to
the [pacing and network statistics audit](#scoped-pacing-and-network-statistics-audit). The local contract and divergence are
documented in the
[input exchange](../input-exchange.md#datagram-budget-and-message-accounting-divergence).

The 156-assertion [`datagram_budget_accounting`](../../tests/unit/test_input_endpoint.gd)
case (split into `_datagram_status_checks`, `_datagram_packet_checks` and
`_datagram_bounds_checks`) drives four real endpoint fixtures at exact packet
lengths: 1199 bytes (2-player width 281, 4 frames, local cap 2000/remote 1199),
1200 bytes (width 45, 25 frames, local 1200/remote 2000), 1471 bytes (width
349, 4 frames, local 2000/remote 1471) and 1472 bytes (width 127, 11 frames,
local 1472/remote 2000). Each queues one extra pending frame so a cap that
wrongly allows more frames changes the packet or frontier. It asserts exact
packet size/body length/byte count/data offsets, decoded fields, pending
frontier and clocks, one submit transition and no warning event; exact-cap
encode/decode acceptance, cap-1 and one-byte-over `LIMIT_EXCEEDED`; exact
inbound packet acceptance with full owned sink-map equality, one 48-byte ACK,
`inputs_received` event and no warning; and a local cap of `size - 1`
truncating the send batch to one fewer frame (`size - width`, pending retains
all queued frames) while rejecting the full-size inbound packet atomically
with unchanged status, no sink call, outbox, event or transition. Boundary
checks pin both local-dominant (7 local/1 remote) and remote-dominant (1
local/7 remote) 8-player width-9 configure caps at 185 rejected/186 accepted
(input minimum `123 + 63 = 186`), a remote-dominant tight-cap send at cap 190
yielding a 189-byte, 8-frame, 8-status packet for 9 queued frames with
`last_sent_frame = 7` (local-slot overhead 117, distinguishing a wrong
max-slot overhead 123 that yields 7 frames/180 bytes), handshake options and
codec limits at 43/44/1048576/1048577, accepted advertised sync caps
44/1048576 and rejected 43/1048577, a 127-byte sync request carrying
`max_packet_bytes = 1200`, exact standalone 20-key endpoint and 13-key
handshake status shapes, and the lifecycle-enabled 33-key status overlap on
only `remote_frame_advantage`/`average_frame_advantage`. Focused and mapped
runs at seed 1701 pass twice per pin (each invocation runs two fresh processes)
with 0 failures:

```sh
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.3/Godot_v4.3-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --filter datagram_budget_accounting --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.7.2/Godot_v4.7.2-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --filter datagram_budget_accounting --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.3/Godot_v4.3-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --suite res://tests/unit/test_protocol_codec.gd \
  --suite res://tests/unit/test_handshake.gd --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.7.2/Godot_v4.7.2-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_input_endpoint.gd --suite res://tests/unit/test_protocol_codec.gd \
  --suite res://tests/unit/test_handshake.gd --jobs 1
```

Both pins report `datagram_budget_accounting=156` in every repeat; mapped runs
cover 43 suite-case records (18 `test_input_endpoint.gd`, 16
`test_handshake.gd`, 9 `test_protocol_codec.gd`) with 0 failures. Thirty-two
targeted production mutants across `protocol_codec.gd`, `protocol_validation.gd`,
`handshake_types.gd`, `handshake.gd` and `input_endpoint.gd` each fail named
assertions (`TOTAL 32 SURVIVED/0`; machine-local record:
`progress/session-782-mutants.log`; restore check clean), including the new
remote-dominant configure slot/width local-only and send max-slot overhead
mutants. One alias is recorded
as equivalent rather than counted: in `_send_pending`, replacing
`min(_limits.max_packet_bytes, _handshake.remote_packet_bytes())` with
`_handshake.remote_packet_bytes()` alone is observationally equivalent because
the handshake initializes `remote_packet_bytes` to the same configured local
option stored in `_limits.max_packet_bytes` and accepted replies only lower it
(`handshake.gd:63,208`; `input_endpoint.gd:65`). The mutation log records that
argument under `EQUIVALENT (not counted)`.

## Scoped disconnect, Goodbye and Shutdown lifecycle audit

The pinned source is
[`src/network/protocol/mod.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs)
(SHA-256 `0e9f53032736ac9823f2ce22b59b3056ac8cc0f8667aef68c3f2cc3cd14d9e49`);
the five-state enum lives in
[`state.rs:92-146`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/state.rs#L92-L146).
`ProtocolState` is `Initializing`, `Synchronizing`, `Running`, `Disconnected`
or `Shutdown`. `synchronize()` (mod.rs:1538-1553) moves only `Initializing`
to `Synchronizing`; another state returns `InvalidRequestKind::WrongProtocolState`.
Pinned `synchronize_transitions_to_synchronizing_state` (4217-4231) checks the
queued request and predicates; `prop_synchronize_fails_when_not_initializing`
(11202-11228) checks the second-call error.

`disconnect_remote()` (mod.rs:1480-1491) is a silent local verdict: it returns
unchanged in `Disconnected`/`Shutdown`, otherwise sets `Disconnected` and
`shutdown_started_at = now()`, and never queues Goodbye. `disconnect()` (1493-1497)
calls `queue_goodbye(0)` then `disconnect_remote()`. `queue_goodbye(reason)`
(1499-1514) leaves protocol state unchanged, returns in
`Disconnected`/`Shutdown`, and queues exactly three
`MessageBody::Goodbye(Goodbye { reason })` through `queue_message`; the
packets/bytes/kind counters, saturating additions and send-clock refresh live in
`queue_message` (2439-2496) and are owned by the
[datagram accounting scope](#scoped-datagram-budget-and-message-accounting-audit).
`send_goodbye_now(socket, reason)` (1516-1530) saves `send_queue.len()`, calls
`queue_goodbye`, then pops and sends only the newly queued messages directly on
the socket, bypassing the normal `send_queue` drain; no pinned unit test targets
that method itself (`p2p_session.rs:14003-14017` calls it with reason 0 only
for an explicit user-requested disconnect). Pinned
`disconnect_queues_three_goodbyes_once` (5571-5584) pins double-disconnect
idempotence, state `Disconnected` and three reason-0 Goodbyes;
`remote_disconnect_verdict_never_sends_goodbye` (5587-5599) pins the silent
empty queue; `disconnect_transitions_to_disconnected` (4845-4864) and
`disconnect_when_already_shutdown_does_nothing` (4867-4880) pin the state edges.

`poll` (1665-1810) makes `Initializing` and `Shutdown` no-ops, clears the
drained event queue (1809), emits one `Event::Disconnected` in Running strictly
after `disconnect_timeout` through the shared `disconnect_event_sent` latch
(1792-1798), and moves `Disconnected` to `Shutdown` strictly after
`protocol_config.shutdown_delay` (1800-1806). `shutdown_delay` defaults to 5 s
(`src/sessions/config.rs:711-724`, line 715) and must be nonzero (907-916).
Pinned `poll_returns_events_and_clears_queue` (7345-7370),
`poll_in_disconnected_state_transitions_to_shutdown` (7372-7385) and
`disconnected_shutdown_waits_until_strictly_after_delay` (7388-7417) pin event
draining, the transition and the equality/six-second boundary. Timeout
thresholds and test 7420-7472 stay with the
[running liveness scope](#scoped-running-liveness-audit); test 7420-7472 covers
only the strict timeout threshold (polls at equality and one millisecond after
each boundary, filtering one event). The shared cross-event timeout/Goodbye
`disconnect_event_sent` latch is source-observed; duplicate Goodbye suppression
is exercised by `on_goodbye_emits_exactly_one_goodbye_event` (5502-5515).

`handle_message` (2502-2607) counts every delivered packet before filtering
(2512-2514; owned by the
[datagram scope](#scoped-datagram-budget-and-message-accounting-audit)), returns
without dispatch in `Shutdown` (2516-2520), filters a nonzero bound
connection-id mismatch (2522-2526), and applies
`message_allowed_in_current_state` (2528-2535; helper 2609-2637):
`Initializing`/`Synchronizing` admit `SyncRequest`, `SyncReply`, `Goodbye` and
a hot-join `TargetAck`; `Running` admits every body; `Disconnected` admits only
`SyncRequest` and a `TargetAck`; `Shutdown` admits none. `DropReport` TargetAck
admission stays owned by the coordinated-drop/drop-report scope under #48. An
unbound Goodbye (`remote_conn_id == 0`, 2537-2544) is ignored until an accepted
SyncReply echo binds the connection (2761-2767). Admitted packets update
`last_recv_time` (2546-2547) and, in Running after an interruption warning,
clear the warning latch and emit `Event::NetworkResumed` before dispatch
(2549-2554; dispatch at 2556-2607, Goodbye at 2568); liveness refresh and
resume ordering stay with the
[receive-refresh-and-resume scope](#scoped-running-liveness-audit), and event
variant representation with the
[protocol event surface](#pinned-event-surface). `handle_message` dispatches `on_goodbye` (2674-2679), which
ignores the reason body, emits one `Event::Goodbye` through the source-observed
shared `disconnect_event_sent` latch, and neither changes state nor starts
shutdown. Pinned `on_goodbye_emits_exactly_one_goodbye_event` (5502-5515) pins
duplicate Goodbye suppression only;
`goodbye_during_sync_requires_validated_connection_id_binding` (5518-5568) pins
the remote connection binding; `handle_message_ignores_shutdown_state`
(5006-5022) pins Shutdown silence; and
`synchronizing_and_disconnected_admit_only_target_acks_and_sync_requests`
(4883-4926) pins the state filter. Checksum-report storage, basis tokens and
retention carried by the same receive path stay with the
[checksum report scope](#scoped-checksum-report-admission-and-retention-audit).

Goodbye wire: [`messages.rs:514-517`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/messages.rs#L514-L517)
defines `Goodbye { reason: u8 }`; body `encoded_len` is one byte (823), the
variant mapping is 1386-1387, and codec variant 17 reads one reason byte
(`codec.rs:1805-1807`). Round-trip fixtures include reason 3 (2696) and the
property stream covers every `u8` (3176). The v6 golden fixture is 13 bytes:
an 8-byte header (sentinel/version/flags plus `conn_id`), the 4-byte tag 17 and
the 1-byte reason (`codec.rs:2452-2462`;
[`wire_golden_v6.rs:94-96`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/wire_golden_v6.rs#L94-L96),
242). The pinned `Event::Goodbye` carries no reason field.

Local FRGP v3 is a reviewed intentional divergence. `protocol_types.gd:11-24`
defines kind `GOODBYE = 9`; `Message.reason` is an int (`72-116`, line 93).
`protocol_codec.gd:172-173` writes one reason byte and `247-248` reads one
unsigned byte, with the 44-byte header making a 45-byte packet;
`protocol_validation.gd:104-105` returns body size 1 only for `reason` 0..255
and -1 otherwise. `input_endpoint.gd:688-703` has a single `close(now_us,
reason = 0)` operation that requires an enabled lifecycle and running
handshake else `WRONG_STATE`, validates integer `reason` 0..255 else
`INVALID_ARGUMENT`, `_gate`-checks BUSY/WRONG_STATE/TERMINATED/clock, queues
exactly three encoded GOODBYEs with local session/sender/connection identity,
sets `terminated = true`, publishes `disconnected { reason: int }`, advances
`now_us`, refreshes `last_send_us` on a committed outbox, and records no
transition. Configure at `35-106` disables lifecycle controls when the options
are null or `enabled` is false (`80`). `_commit` (590-612) preserves terminal
state and the disconnected event while returning `BACKPRESSURE` on outbox
pressure without committing partial packets; terminal `_gate` (390-399) rejects
later poll/close/receive calls with `TERMINATED` before clock, reason, source or
decode checks. The endpoint has no protocol-level `queue_goodbye`, `send_goodbye_now` or
`disconnect_remote` method (the inherited `Object.disconnect(signal, callable)`
method is unrelated), no `Disconnected`/`Shutdown` states and no shutdown delay
option.

Local `receive` (`input_endpoint.gd:166-220`) admits GOODBYE in this order:
`_gate` (`390-399`: BUSY, WRONG_STATE, TERMINATED, noninteger/negative/
regressed clock `INVALID_ARGUMENT`), byte attributed sender
(`INVALID_ARGUMENT`) and remote identity (`WRONG_SOURCE`), codec decode
(`INVALID_PACKET`), header session/sender identity (`WRONG_SOURCE`), sync-kind
handshake routing, zero or bound-mismatched connection id
(`WRONG_CONNECTION`), INPUT roster/status checks, the lifecycle-disabled
non-INPUT/INPUT_ACK refusal (`UNSUPPORTED_KIND`, line 196), and the handshake
state branch (`198-203`). Lifecycle-enabled initialized-but-not-begun rejects
`WRONG_STATE`; synchronizing without mismatch returns `OK` and discards without
committing state, liveness, event or outbox changes; synchronizing with a
sticky mismatch returns `WRONG_STATE`; terminated returns `TERMINATED` from the
gate. Lifecycle-disabled initializing and synchronizing also return
`UNSUPPORTED_KIND` before the state branch. In Running,
`endpoint_lifecycle.gd:78-129` calls `received` first (`71-75`: refresh
`last_recv_us`, clear `interrupted`, emit `network_resumed`), then the
`T.Kind.GOODBYE` branch (`99-101`: set `terminated = true`, append
`disconnected { reason: message.reason }`) with no reply packet. Timeout poll
(`45-68`) sets `terminated = true` and appends `disconnected { reason:
"timeout" }` strictly after `disconnect_timeout_us` with no delay or Goodbye;
there is no post-timeout Shutdown window.

`FortressPeerSession.close` (`peer_session.gd:757-784`) validates the gate
(BUSY/WRONG_STATE/TERMINATED/clock) and integer reason 0..255 else
`INVALID_ARGUMENT`, then iterates every open (`_is_gone` false) link and calls
`_endpoint(index).close(now_us, reason)`. For a lifecycle-enabled running link
that endpoint queues three Goodbyes with the caller reason and returns `OK` or
actual `BACKPRESSURE`; a lifecycle-disabled or non-running link returns
`WRONG_STATE` without queueing any Goodbye. `close` records the last non-OK
endpoint code (returning it, `OK` only when every open link accepted close),
still collects local events with `local_close = true`
(`peer_session.gd:1042-1071`, local-close branch `1056-1061`), terminates the
core with `Types.Code.TERMINATED` as a best-effort halt, and finishes a pending
manual batch or `_terminate_links`. `_terminate_links`
(`peer_session.gd:1244-1259`) runs once per session (`_terminal_notified`),
closes every still-running endpoint with reason 255, and records any
`goodbye_backpressure` failures on the fatal event. Mapped
`test_peer_lifecycle.gd::close` (`174-187`) plus `_close_pressure` (`233-308`)
covers explicit close, three packets, remote `PROTOCOL_FAILED` termination,
armed-rollback freeze and outbox/transition/event pressure;
`_disconnect_during_rollback` (`864-889`) covers a real remote Goodbye. The new
`disconnect_shutdown` case adds the reason-255 termination cascade on a live
link from a three-peer HALT timeout witness and pins lifecycle-disabled session
`close` returning `WRONG_STATE` while still terminating with no Goodbye.
Pinned has no session-level integer-reason contract equivalent: `on_goodbye`
drops the reason and explicit session disconnect sends reason 0 through
`send_goodbye_now`.

The new 382-assertion
[`disconnect_shutdown`](../../tests/unit/test_endpoint_lifecycle.gd) case
(`_goodbye_wire_checks`, `_close_checks`, `_receive_goodbye_checks`,
`_endpoint_state_gate_checks`, `_shutdown_delay_checks`,
`_session_close_checks`, `_session_termination_checks`) pins exact 45-byte FRGP
v3 kind-9 packets for reasons 0/7/255, rejected reasons -1/256, truncations
0/43/44, trailing byte, wrong body lengths and raw reason 255; close
state/lifecycle/clock/reason precedence, exact three-packet output, outbox
identity, terminal flag/event/clock/send clock, exact method presence
(`Object.disconnect` true; pinned-specific methods false), outbox-pressure
`BACKPRESSURE` with committed terminal cause, and terminal gates; receive
WRONG_SOURCE/INVALID_ARGUMENT/INVALID_PACKET/WRONG_CONNECTION precedence,
atomic refusals, disabled and enabled initializing/synchronizing/mismatch
behavior including explicit `L.Options.enabled = false` configure/close/
receive and absent lifecycle status keys, running Goodbye reason 0 event and
interruption resume-before-disconnect reason 255, no reply; strict timeout
equality/immediate termination/no shutdown window/no timeout Goodbye;
lifecycle-enabled running peer session close invalid-clock/reason preservation,
successful close with three reason-7 Goodbyes and repeated `TERMINATED`;
lifecycle-disabled session close refusing `WRONG_STATE` while still terminating
with no Goodbye; and three reason-255 Goodbyes from the session termination
witness.
Mapped cases are `test_endpoint_lifecycle.gd::{disconnect_shutdown,
checksum_goodbye, capacity, strict_timers}` (timeout thresholds stay with
`running-silence-thresholds`), `test_protocol_events.gd::event_surface`
(representation stays with the event scope), `test_peer_lifecycle.gd::close`,
and `test_protocol_codec.gd::{golden, truncation}`; `malformed` does not patch
kind 9 and is not mapped. Focused and mapped runs pass twice per pin at seed
1701 (two fresh processes per invocation): focused `disconnect_shutdown=382`;
mapped 38 suite-case records (11 endpoint, 1 event, 17 peer, 9 codec) totaling
11694 assertions per repeat with 0 failures, including `checksum_goodbye=14`,
`capacity=80`, `strict_timers=23`, `event_surface=252`, `close=609`,
`golden=78` and `truncation=1137`.

```sh
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.3/Godot_v4.3-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_endpoint_lifecycle.gd --filter disconnect_shutdown --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.7.2/Godot_v4.7.2-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_endpoint_lifecycle.gd --filter disconnect_shutdown --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.3/Godot_v4.3-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_endpoint_lifecycle.gd --suite res://tests/unit/test_protocol_events.gd \
  --suite res://tests/unit/test_peer_lifecycle.gd --suite res://tests/unit/test_protocol_codec.gd --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.7.2/Godot_v4.7.2-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_endpoint_lifecycle.gd --suite res://tests/unit/test_protocol_events.gd \
  --suite res://tests/unit/test_peer_lifecycle.gd --suite res://tests/unit/test_protocol_codec.gd --jobs 1
```

Thirty-four targeted production mutants across `input_endpoint.gd`,
`endpoint_lifecycle.gd`, `protocol_codec.gd`, `protocol_validation.gd` and
`peer_session.gd` each fail named assertions (`TOTAL 34 SURVIVED/0`; restore
check clean; machine-local record `progress/session-783-mutants.log`), covering
close guards/order/reason boundaries/count/event/clock/packet kind, receive
sender/identity/kind/mismatch/commit/gate paths, explicit disabled lifecycle
configuration, Goodbye and timeout lifecycle branches, codec reason width/value,
validation reason bounds, session termination reason 255/guard, and peer
session close invalid clock/reason preservation checks. Two aliases are
recorded equivalent rather than counted: the inner non-INPUT/ACK
lifecycle-disabled dispatch guard at `input_endpoint.gd:209-211` is unreachable
because line 196 already rejects those bodies before the state branch, and a
signed 1-byte reader flag at `protocol_codec.gd:248` follows the same `get_u8`
path as unsigned. No production code changed and no production defect was
found; best-effort peer-session close matches existing `_close_pressure`, where
`BACKPRESSURE` still terminates the core.

## Scoped quality, RTT and frame-advantage audit

The pinned source is `src/network/protocol/mod.rs`
(SHA-256 `0e9f53032736ac9823f2ce22b59b3056ac8cc0f8667aef68c3f2cc3cd14d9e49`).
`src/network/messages.rs:178-198`
defines `QualityReport { frame_advantage: i16, ping: u128 }` and
`QualityReply { pong: u128 }`; their `encoded_len` values are 18 and 16 bytes
(789-790), and the body-kind mapping is 1364-1371. `codec.rs:1748-1754` maps
variant tags 4 and 5 to `read_i16` plus `read_u128` and `read_u128`; the
`codec.rs:2433-2450` golden fixture is the 30-byte `quality_report`; the
28-byte `quality_reply` expected bytes are `wire_golden_v6.rs:41-44`
(constants at 37-44), round-trip fixtures are at 2662-2669, and
the arbitrary-value property uses `any::<i16>()` at 3146-3155. The Kani
comment at mod.rs:13010 calls `frame_advantage` an `i8` and cites a stale
`mod.rs:886`; the struct, codec and property above establish the actual
`i16` contract.

`ping_epoch_base` is initialized to the construction clock `now` (mod.rs:1067).
`ping_millis` (1114-1124) returns `now().saturating_duration_since(base).as_millis()`,
so a clock reading at construction starts at zero; a reading at or before the
construction baseline saturates to zero, while a backward step that stays above
the baseline still reports the positive elapsed time from that baseline.
Pinned tests `ping_millis_starts_at_zero_with_injected_clock` (9237-9248) and
`ping_millis_tracks_injected_clock_exactly` (9250-9267) cover the zero start
and exact millisecond values; `ping_millis_without_injected_clock_is_monotonic`
(9270-9286) covers only monotonic ordering on a real clock. `poll` checks the
strictly-greater quality interval (1764-1769) before the strict keepalive
interval (1771-1776), so a quality send refreshes `last_send_time` and
suppresses the keepalive. `send_quality_report` (2417-2437) sets
`running_last_quality_report = now()`, stamps `ping_millis()`, clamps
`local_frame_advantage` to `i16::MIN..=i16::MAX` and queues one report;
`queue_message`'s counters and send-clock refresh (2439-2496) stay with the
[datagram accounting scope](#scoped-datagram-budget-and-message-accounting-audit).
Pinned `handle_message` dispatches quality bodies at 2562-2563 after the
Running-only state admission in `message_allowed_in_current_state`
(2609-2637); test `handle_message_drops_gameplay_messages_while_synchronizing_without_side_effects`
(5091-5167) includes a report and reply and asserts no liveness or advantage
side effects while synchronizing. Admitted receive liveness refresh and
resume-before-dispatch ordering (2546-2554) stay with the
[running liveness scope](#scoped-running-liveness-audit), and pre-filter
receive accounting of one QualityReport is pinned at 7243-7269 and owned by
the datagram scope.

`on_quality_report` (3168-3172) assigns the sign-extended `i16` to the `i32`
`remote_frame_advantage` and queues one `QualityReply` with the report's ping
verbatim; pinned `quality_report_triggers_reply` (6797-6827) checks assignment
5 and echoed ping 12345. `on_quality_reply` (3175-3181) resolves every pong
statelessly as `ping_millis().saturating_sub(body.pong)`; pinned
`on_quality_reply_updates_rtt_from_injected_clock` (9289-9307) pins 100->175
ms as 75 and `on_quality_reply_with_future_pong_saturates_to_zero` (9310-9325)
pins `u128::MAX` as zero. There is no pinned direct unit test for
`send_quality_report`'s poll cadence or the receive-side state filter beyond
the tests named above; those pinned paths remain source-observed upstream. The
local poll cadence counterpart is pinned by `quality_cadence` below. Pinned
`network_stats` (1161-1203) and `peer_metrics` (1205-1229) expose RTT and
skew gauges (1191, 1195, 1225-1227); public status/diagnostic RTT exposure stays
with the [network statistics scope](#scoped-pacing-and-network-statistics-audit)
and [quality RTT observation](parity-ledger.json), while
`average_frame_advantage` (1649-1651) and its TimeSync window arithmetic stay
with the [pacing scope](#scoped-pacing-and-network-statistics-audit).

`update_local_frame_advantage` (mod.rs:1126-1159) takes a `Frame` and returns
void. It returns early when the local frame or last received frame is NULL
(1127-1130), then reports an error violation and returns for an invalid frame
(1132-1139); because the NULL check comes first, an invalid local frame with a
NULL remote frame returns without a diagnostic. It computes
`(round_trip_time / 2) * fps / 1000` with checked division/multiplication and
`i32::try_from`, defaulting to `i32::MAX` on failure (1144-1150), clamps the
remote-frame addition through `safe_frame_add!` at `Frame`'s `i32` maximum
(1151-1155), and stores `remote_frame.as_i32().saturating_sub(local_frame)`
(1158). Pinned tests `update_local_frame_advantage_with_null_frames`
(8258-8269) checks both NULL guards,
`update_local_frame_advantage_saturates_peer_influenced_rtt` (8272-8288)
checks `u128::MAX` RTT at `i32::MAX`, and property
`prop_null_frame_in_frame_advantage` (11987-12018) covers NULL frames with
bounded RTT. `update_local_frame_advantage_reports_invalid_local_frame`
(5319-5333) only calls `update_local_frame_advantage(Frame::new(-2))` and
installs no observer or assertion, so the `report_violation!` error path at
1132-1139 is source-observed. The Kani mirrors at 12990-13002 (standalone
`i32::saturating_sub`), 13005-13035 (stale `i8` cast) and 13039-13073
(boolean NULL guard) are standalone mirrors, not production-call evidence, and
do not establish invalid-frame reporting or RTT saturation.

Local FRGP v3 is a reviewed intentional divergence. `protocol_types.gd:11-24`
defines `Kind.QUALITY_REPORT = 5` and `Kind.QUALITY_REPLY = 6`; `Message.token`
is 16 bytes and `frame_advantage` is an int (`72-116`, lines 78 and 90).
`protocol_codec.gd:9` has a 44-byte header already containing the little-endian
`u32` body length at 40-44 (`36`); the report body is 2 signed little-endian
bytes plus 16 token bytes (164-166, 239-241), and the reply body is 16 token
bytes (167-168, 242-243), giving exact packets of 62 and 60 bytes. The shared
header is magic `FRGP`, little-endian version 3, kind tag, zero flags, 16-byte
session, 8-byte sender, 8-byte connection and the body length. `quality_token`
(111-115) extracts offset 46 for reports and 44 for replies only at the exact
packet length and kind. `protocol_validation.gd:96-99` returns body size 18 only
for a 16-byte token and `frame_advantage` in -32768..32767, and 16 only for a
16-byte reply token; invalid widths or bounds return -1 and encode reports
`INVALID_MESSAGE`. Decode checks declared body length against available bytes,
then body shape and trailing bytes, yielding `INVALID_PACKET` atomically.

Local lifecycle timing diverges by taking its clock origin from injected
`begin(now_us)` (`input_endpoint.gd:113-123`, `endpoint_lifecycle.gd:30-35`)
rather than construction. `endpoint_lifecycle.gd:45-68` checks quality strictly
after `quality_report_interval_us` (47), floors elapsed microseconds to integer
milliseconds (`51`), builds a 16-byte little-endian signed-64 token with zero
high half (`38-42`), clamps `local_frame_advantage` to -32768..32767 for the
report (`54`), appends one encoded report, advances both quality and send
clocks (`56-57`), checks keepalive strictly after its interval (`58-60`), and
keeps interruption/timeout events after control sends. `input_endpoint.gd:126-163`
calls `Lifecycle.poll` only while the handshake is running and commits
atomically through `_commit` (590-612). Receive admission in
`input_endpoint.gd:166-220` gates BUSY/WRONG_STATE/TERMINATED and a
nondecreasing nonnegative integer clock (390-399), then source type/identity,
decode, header session/sender, sync routing, connection id, lifecycle-disabled
`UNSUPPORTED_KIND` (196), and handshake state (`198-203`). Running quality
controls call `Lifecycle.receive_control` (`endpoint_lifecycle.gd:78-129`),
which calls `received` first (71-75: refresh receive clock, clear interrupted,
emit `network_resumed`), then for a report assigns signed
`remote_frame_advantage` and queues one `QUALITY_REPLY` with the exact token
(81-85), or for a reply resolves RTT statelessly: floor elapsed ms, read low
u64 as `pong` and high u64 (`93-94`), treat a nonzero high half or negative
signed low half as wider than any representable clock (sets `pong = millis+1`
so the result is zero), and store `max(0, millis - pong)` (`96`). In the
representable clock domain this equals pinned saturating `u128` subtraction;
local rejects any clock rewind with `INVALID_ARGUMENT` instead of saturating a
pre-baseline reading to zero. An outbox-pressure reply reserve fails atomically with
`BACKPRESSURE` and can retry after draining.

`update_local_frame_advantage` (`input_endpoint.gd:623-637`) returns an integer
code: BUSY while a receive callback is active, then WRONG_STATE when the
lifecycle is disabled, the endpoint is unconfigured or it is terminated, then
`INVALID_FRAME` for a non-integer or out-of-range frame, and `OK` preserving the
advantage for NULL local (-1) or NULL remote (-1). Unlike pinned's void early
return on a NULL remote before validity checking, local validates the local
frame first, so an invalid local frame with a NULL remote returns
`INVALID_FRAME`. It floors `round_trip_time_ms / 2`, multiplies by local fps
and divides by 1000, pre-checks the threshold to saturate the delta at
`2147483647` without signed-64 multiplication overflow, clamps remote frame to
`2147483647`, and stores `clampi(remote_frame - frame, -2147483648, 2147483647)`.
On reachable valid frames that final clamp is observationally equivalent to
pinned `saturating_sub`. The method exists while pinned method names
`send_quality_report`, `on_quality_report`, `on_quality_reply`, `ping_millis`
and `network_stats` are absent. This scope drives the timing, clock and
lifecycle status keys it reads (`last_quality_us`, `last_send_us`,
`last_recv_us`, `clock_origin_us`, `interrupted`, timing gauges and others)
and checks absent `network_stats`; `disconnect_shutdown` asserts absence of the
13 lifecycle keys on lifecycle-disabled endpoints, while the enabled 33-key
shape is asserted by `test_input_endpoint.gd::datagram_budget_accounting`
(3838-3846), outside this scope's mapped suites.
The documented contract and divergence are in
[input exchange](../input-exchange.md#quality-rtt-and-frame-advantage-divergence).

The new 517-assertion
[`quality_rtt_advantage`](../../tests/unit/test_endpoint_lifecycle.gd) case
(`_quality_wire_checks`, `_quality_timer_clamp_checks`,
`_quality_receive_checks`, `_quality_refusal_checks`,
`_quality_rtt_checks`, `_quality_advantage_guards`,
`_quality_advantage_math`, `_quality_surface_checks`) pins exact 62/60-byte
kind 5/6 packets, signed i16 round trips at -32768/32767 with encode rejection
outside range, full 16-byte token preservation/echo including full-128 values,
same-length wrong-kind `quality_token` rejection, token widths 0/15/17 and
truncated/zero/short/long/trailing body lengths, atomic endpoint refusal;
nonzero origin and strict quality timer equality/+1 us
with floored millis and quality-before-keepalive suppression, independent
keepalive, and both clamp bounds through public `poll`; signed remote advantage
across -32768,-1,0,1,32767 with verbatim single reply; refusal matrix for
initializing, synchronizing discard, mismatched synchronizing, lifecycle-disabled
running, terminated, wrong source/header identity/connection, decode failure and
regressed clock; resume-before-dispatch; atomic outbox-pressure retry; RTT
equality/one-ms-old/one-ms-new/future/duplicate remeasure, full 128-bit and
signed-low/high-low tokens, representable saturation and clock rewind rejection;
BUSY/WRONG_STATE/invalid-frame/NULL guards, RTT/fps boundaries 32/33/34/50/99/100
for fps 60, i32 delta saturation, remote-frame clamp with nonzero local frame and
upper advantage bound; and absent pinned methods. Mapped cases are
`test_endpoint_lifecycle.gd::{quality_rtt_advantage, quality, pacing,
strict_timers, capacity}`, `test_peer_lifecycle.gd::{statistics,
pacing_aggregate}`, and `test_protocol_codec.gd::{golden, truncation}`;
`malformed` does not patch kinds 5/6 and is not mapped. Focused and mapped runs
at seed 1701 pass twice per pin (two fresh processes per invocation): focused
`quality_rtt_advantage = 517` assertions per repeat. The new 124-assertion
[`quality_cadence`](../../tests/unit/test_endpoint_lifecycle.gd) case runs
three steady-state quality intervals from a nonzero injected origin: each
strict equality poll sends nothing and preserves `last_quality_us`/
`last_send_us`, each +1 us poll sends exactly one quality report, and the send
refreshes both timers so the next due edge moves with it; each report carries
the floored `(now_us - origin) / 1000` token with zero high half and clamps
advantage at +36000 to 32767 and -64000 to -32768 while status keeps the raw
value; a separate configuration pins strict keepalive cadence, quality
suppression of an overdue keepalive, and keepalive resumption after the
quality send; options validation rejects quality intervals 0, -1 and 999 and
accepts 1000, while lifecycle-disabled and synchronizing endpoints emit no
quality or keepalive controls and the synchronizing endpoint leaves
`last_quality_us` at 0. Two targeted `endpoint_lifecycle.gd` cadence mutants
(strict `>` to `>=` and removing the `last_quality_us` refresh) fail 18 and 15
named assertions respectively; restore check clean. Focused runs pass 124
assertions per repeat on both pins at seed 1701. The pinned send-quality poll
cadence remains source-observed upstream; this local deterministic case closes
the local counterpart without claiming pinned direct unit coverage. The three
mapped suites run 44 suite-case records (13 endpoint, 19 peer, 12 codec)
with all cases (including unmapped ones such as `malformed`), totaling 30233
assertions per repeat with 0 failures (endpoint 4252, peer 19868, codec 6113). The nine
ledger-mapped `port_test_ids` are a subset whose assertion sum is 1935 per
repeat (endpoint 517+7+9+23+80, peer 35+49, codec 78+1137; relevant cases
`quality=7`, `pacing=9`, `strict_timers=23`, `capacity=80`, `statistics=35`,
`pacing_aggregate=49`, `golden=78`, `truncation=1137`).

```sh
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.3/Godot_v4.3-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_endpoint_lifecycle.gd --filter quality_rtt_advantage --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.7.2/Godot_v4.7.2-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_endpoint_lifecycle.gd --filter quality_rtt_advantage --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.3/Godot_v4.3-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_endpoint_lifecycle.gd --suite res://tests/unit/test_peer_lifecycle.gd \
  --suite res://tests/unit/test_protocol_codec.gd --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.7.2/Godot_v4.7.2-stable_linux.arm64 --seed 1701 \
  --suite res://tests/unit/test_endpoint_lifecycle.gd --suite res://tests/unit/test_peer_lifecycle.gd \
  --suite res://tests/unit/test_protocol_codec.gd --jobs 1
```

Thirty-six targeted production mutants across `endpoint_lifecycle.gd`,
`input_endpoint.gd`, `protocol_codec.gd` and `protocol_validation.gd` each fail
named assertions (`TOTAL 36 SURVIVED/0`; restore check clean; machine-local
record `progress/session-784-mutants.log`), including removal of the
`packet[6] != kind` check in `quality_token` (`protocol_codec.gd:113`). Two
aliases are recorded equivalent rather than counted: removing
`reply.token.duplicate()` in `endpoint_lifecycle.gd:84` is equivalent because
the reply is encoded immediately into owned bytes, and removing the final
`clampi` in `input_endpoint.gd:636` is equivalent on reachable valid frames
because remote frame and local frame stay within the i32 span before
subtraction. The new ledger scope is `intentional-divergence`/`divergent` and adds no
supported identity; the ledger-derived coverage supported-identity count
remains 84/84.
No production code changed and no production defect was found. Limits: pinned
`network_stats`/`peer_metrics` RTT gauges, TimeSync windows, message accounting
and strict timer boundaries remain with their cross-referenced scopes; pinned
send-quality poll cadence lacks an upstream direct unit test and remains
source-observed; its local counterpart is pinned by `quality_cadence`; the
remaining B2 family decisions are recorded in the completed audit below while
#13 stays open for executed coverage and deferred gaps.

## Pinned event surface

The Rust public event enum declares the variants below. The application
consumes ordered `SaveGameState`, `LoadGameState` and `AdvanceFrame`
requests through the separate request API. The pinned sync-test has an
event drain with no production emitters.

| Public event | Production owner or applicability |
| --- | --- |
| `Synchronizing`, `Synchronized`, `SyncTimeout`, `IncompatibleSession` | The P2P player and spectator sessions translate endpoint handshake events. Mismatch is sticky; timeout reports once while synchronization continues. [Player](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L16604-L16757), [spectator](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_spectator_session.rs#L2194-L2288). |
| `Disconnected`, `NetworkInterrupted`, `NetworkResumed` | Endpoint liveness observations surface through the owning session. [Timer gates](../peer-lifecycle.md#timing-and-interruption). |
| `WaitRecommendation`, `DesyncDetected`, `PeerDropped` | Player session pacing, checksum comparison and committed drop. [P2P oracle](../oracle-p2p.md), [Godot lifecycle](../peer-lifecycle.md). |
| `ReplayDesync`, `SpectatorDivergence` | Replay checksum validation and spectator fail-closed history validation. [Replay emitter](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/replay_session.rs#L294-L322), [spectator emitter](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_spectator_session.rs#L1453-L1479). |
| `InputDelayRecommendation` | The enum permits applications to report a recommendation. Upstream's constructed events in spectator tests live below `cfg(test)`. Godot implements its own recommendation policy. [Rust declaration](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/lib.rs#L1894-L1930), [Godot policy](../integration.md#suggested-input-delay). |
| `JoinRequested`, `PeerJoined` | Both require the Cargo `hot-join` feature. Reserved-slot activation remains [X6](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/50) work for the GDScript backend. [Rust declaration](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/lib.rs#L1952-L1971). |

[Event enum](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/lib.rs#L1813-L1978),
[request enum](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/lib.rs#L2168-L2198),
[sync-test drain](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/sync_test_session.rs#L543-L565).
The [installed native P2P coverage command](README.md#coverage-certification)
maps the fixed-roster driver surface on both Godot pins.

| Rust contract | Public driver observation |
| --- | --- |
| Frame sentinel and ordered save, load and advance | `synchronization` checks current frame 0, confirmation and failure frame -1, then no advance or game work before contact. `ordered_frame_requests` requires restored and corrected game state, original confirmed inputs through frame 47, retained input while stalled, and callback cancellation before the frontier advances. |
| `Synchronizing`, `Synchronized`, `SyncTimeout` | `synchronization` sees a typed wait and confirmation after handshake. `sync_timeout` sees a terminal protocol failure with detail `sync_timeout` after silence. The Rust progress count and Rust timeout continuation policy are outside the driver contract. |
| `NetworkInterrupted`, `NetworkResumed`, `Disconnected` | `interruption_and_resume` checks the projected endpoint ID and resumed confirmation. `disconnected` checks terminal cause, endpoint ID and a stopped retry. The raw warning margin is outside the driver contract. |
| `DesyncDetected` | `desync` starts one peer with different game state and observes a typed terminal checksum failure without another game tick. Checksum payload and first-divergence diagnostics remain separate acceptance. |
| `IncompatibleSession`, `WaitRecommendation`, `InputDelayRecommendation` | The native driver does not expose these Rust event variants. Mixed-backend refusal and application pacing have separate gates in the [launch contract](../native-launch-contract.md). |
| `PeerDropped`, `JoinRequested`, `PeerJoined`, `ReplayDesync`, `SpectatorDivergence` | Coordinated drop, hot join, replay and spectator consumers remain outside fixed-roster native P2P coverage. |

The scoped mapping leaves upstream event production and raw payload parity
in their owning session audits.

### Raw peer synchronization events

The pinned Rust [endpoint](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2774-L2808)
reports accepted roundtrips in `count`, the configured roundtrip target
in `total`, attempts sent so far in `total_requests_sent`, and elapsed
whole milliseconds in `elapsed_ms`. The final accepted reply emits
`Synchronized`. The [P2P dispatcher](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L16507-L16537)
forwards the progress fields and attaches the remote address to both
events. GDScript uses the same field names and publishes that identity as
a byte ID in `peer`.

The [`synchronization_events` case](../../tests/unit/test_peer_session.gd)
drops the first request in each direction, takes one retry, and exchanges
four encoded roundtrips. Each peer exposes the first progress event
while still synchronizing. The final drain has the remaining two
progress events followed by completion for the same remote. Together
the progress events report counts 1–3, send counts 2–4, and elapsed
times of 225, 250 and 275 ms. The next drain is empty.

### Raw peer synchronization timeout

The pinned [P2P dispatcher](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L16738-L16753)
forwards `SyncTimeout { addr, elapsed_ms }`. The
[Rust regression](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/tests/sessions/p2p.rs#L82-L123)
checks the exclusive deadline, one public event and continued synchronization.

The [GDScript case](../../tests/unit/test_peer_session.gd) starts the local
clock at 100,000 μs and tests timeouts of 37,500 and 37,999 μs. The exact
deadline yields an empty drain. One microsecond later the public peer
reports a single `sync_timeout` with the remote byte ID and elapsed
milliseconds of 37 or 38, respectively. A later poll while the remote
is silent yields no second event. Encoded requests leave synchronization
in progress. The replies bring both peers to running and the local peer
publishes `synchronized`. This scope covers the raw fixed-roster session.

### Raw peer incompatibility

The pinned [P2P dispatcher](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L16754-L16757)
forwards `IncompatibleSession { addr, reason }`. The
[Rust endpoint comparison](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L193-L243)
returns the first mismatch as a typed variant with local and remote values.
The fixed-roster GDScript peer publishes `incompatible` with a byte ID in
`peer` and a dictionary containing `field`, `ours` and `theirs` in `reason`.
Rust's `Fps` corresponds to `fps`. Queue capacity, neutral input and roster
have GDScript field names and no dedicated Rust reason variants. Byte
values in the reason are hex strings, including each roster ID.

The [`request_mismatch` case](../../tests/unit/test_peer_session.gd)
sends four valid encoded request configurations. The FPS case also
differs in queue capacity and reports FPS first. The other cases report
queue capacity, roster or neutral input with both values in their original
orientation. A second drain is empty. The GDScript peer rejects a later
request as terminal without publishing another event. Its retained
diagnostics expose the mismatch field and omit the raw values. This scope
covers the raw GDScript session's event surface.

### Raw sync reply incompatibility

The pinned [reply handler](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2699)
compares configuration after accepting the echoed token. Its
[reply regression](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L4727)
keeps synchronization pending after an unmatched echo and records an
FPS mismatch when the reply echoes an outstanding token.

The [`reply_mismatch` case](../../tests/unit/test_peer_session.gd) drives
the encoded reply through the raw GDScript peer. An unmatched echo
leaves synchronization pending without an event or a diagnostic failure.
With the outstanding echo, a reply differing in FPS and queue capacity
reports FPS first with the remote byte ID and the values 60 and 120.
The public drain consumes the event once, and only the sanitized
failure remains after a later compatible reply is refused. In a fresh
fixture, a compatible reply with the outstanding echo completes
synchronization after the same unmatched reply.

### Raw handshake roundtrip accounting

The pinned [synchronize](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L1538) arms the configured roundtrips and sends the first request. [send_sync_request](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2349) counts every request it emits, including retries, and retains a bounded set of live echoes. The [reply handler](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2699-L2818) ignores replies outside synchronization or whose echo matches no live request, binds the remote connection on the first accepted reply, decrements the remaining roundtrips exactly once, publishes progress before sending one follow-up request, and enters `Running` with one `Synchronized` event at zero. The [exhausted-remainder regression](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L5305-L5317) rejects an accepted reply at zero instead of underflowing; the port reaches the same invariant by entering `Running` and ignoring later replies.

The [`roundtrips` case](../../tests/unit/test_handshake.gd) begins with three roundtrips and lets one retry create a second live echo. It accepts the older echo while the newer request is pending and checks that the first reply binds the remote connection. The port also keeps the smaller of the local and peer-advertised packet limit; that limit is a GDScript wire extension, not a pinned reply field, and the case checks it separately. The two progress payloads carry the configured total, counts 1 and 2, sent request counts 2 and 3, and elapsed times 1 and 2 ms because the clock begins above zero and advances before each reply. The final echo publishes `Synchronized` with no additional request. A live echo delivered after `Running` changes no accounting field, outbox entry or event.

The [`echoes` case](../../tests/unit/test_handshake.gd) checks an unknown echo before agreement, a retried colliding token counted as a send without a second outstanding identity, a duplicate accepted echo that neither decrements, poisons, consumes a new token nor drops the live echo, and a consumed token that cannot be sent again. Together the cases cover the pinned reply accounting at the deterministic byte handshake.

The GDScript endpoint takes deterministic caller-supplied tokens instead of generating random request IDs. The observable admission, accounting and receiver-visible event obligations above are supported; the wire layout, packet-limit extension, random request IDs and the retry-warning thresholds remain separate representation decisions.

### Raw handshake request admission

The pinned [message dispatcher](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2502-L2545) counts every delivered packet before filtering, ignores everything after `Shutdown`, filters a mismatched bound connection id, and admits only the kinds allowed in the current protocol state. The [request handler](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2640-L2672) always answers with the local handshake under the request's random id, including after the local handshake failed, and observes the request configuration only while synchronizing. The [first-mismatch observer](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2820-L2828) keeps the first incompatibility and publishes one event; [send_sync_request](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2349-L2353) refuses to retry once the handshake has failed. The [running-answer regression](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L5170-L5189) requires a running endpoint to answer a request.

The [`requests` case](../../tests/unit/test_handshake.gd) checks the port's deterministic byte endpoint with non-default local features, prediction window, FPS, digest and packet limit, and a request that advertises a different packet limit. Before `begin`, a valid request is refused with `WRONG_STATE` and queues nothing. After `begin`, requests with a foreign session or sender, a zero connection id, an unsupported kind or malformed bytes return their typed admission code and leave the status, outbox, events and transitions unchanged. The session and sender checks are the port's wire-identity extension; the pinned dispatcher filters only the bound connection id. Until an accepted reply binds the remote connection, any nonzero peer connection id is admitted, matching the pinned synchronization wildcard. Every admitted request, including a repeated request token, is answered once with the local header, features, configuration and digest under the request token, even after a local mismatch; it never binds the remote connection, packet limit or delay, and it does not advance the roundtrip count. A peer request token that collides with a live outgoing echo neither consumes nor replaces that echo, and the next matching reply still decrements once. An incompatible request publishes one `incompatible` event and keeps the first mismatch; later requests, including one naming a different mismatch field, are still answered, no second event is published, and the failed handshake neither retries nor times out. A running endpoint answers requests without observing them, so a foreign FPS or queue capacity in a running request cannot poison the completed handshake. Answering a request refreshes the retry deadline, matching the pinned queue timestamp.

The GDScript port refuses a request before `begin` instead of answering as the pinned initializing endpoint does; the shipped examples begin the peer before servicing its inbox, and a peer retry recovers a request that arrives inside that window. The port also uses deterministic caller-supplied tokens and its own wire layout, so the pinned random request-id and byte-encoding representation remain separate decisions.

### Raw handshake configuration agreement

The pinned [first-mismatch comparison](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L193-L242) compares the compatibility version, player count, input width, FPS, prediction window, desync interval, feature mask and configuration digest in that order. It returns the first difference with local `ours` and remote `theirs` values. The [precedence regression](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L4599-L4684) changes the compatibility version together with the player count, then changes each remaining field alone, checks every reason and orientation, and requires an equal configuration to agree. The pinned [SessionConfigBlock](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/messages.rs#L87-L114) carries the five upstream fields, while the Godot handshake also agrees on input format, snapshot format, checksum algorithm, queue capacity, neutral-input bytes and ordered roster before comparing its digest. Input delay equality is not compared, but a delay above the shared symmetric queue budget `(queue_capacity - 2 * max_prediction - 2) / 2` (truncating integer division, matching the peer session) is an `input_delay` mismatch; local configuration refuses the same out-of-budget delay.

The [`mismatch` case](../../tests/unit/test_handshake.gd) configures non-default local values with hexadecimal identities, bytes and digest, and builds a remote request and reply that differ from the local message in every field from each precedence position onward. Each one reports only the expected first field with its exact locally oriented `ours` and `theirs` value, emits one incompatibility, stays synchronizing, preserves the pending/consumed tokens, request count, progress, timeout flag, connection, delay binding and packet-limit binding as appropriate, and answers a request without sending a follow-up for a reply. Integer fields keep their integer values; neutral-input bytes and digest bytes use lowercase canonical hexadecimal strings, and roster identities use an ordered array of hexadecimal strings, including a three-slot roster mismatch. An equal configuration with a different in-budget delay and packet limit completes and exposes both peer values. The [`delay_profile` case](../../tests/unit/test_handshake.gd) accepts a request and a reply that differ only in input delay up to the budget, rejects the boundary value one above it on both paths with the oriented mismatch and no delay binding, and reports queue capacity when a delay difference arrives together with a later disagreement. The [`reply_mismatch` case](../../tests/unit/test_peer_session.gd) checks that a peer reply declaring an out-of-budget delay terminates at the handshake instead of reaching running and failing on the first input.

The Godot-only agreement fields, delay budget mismatch and diagnostic forms are deliberate local extensions beyond the pinned `SessionConfigBlock`, while the pinned first-mismatch order, values and acceptance or rejection outcome are the supported contract. The deterministic token representation and packet-limit field remain separate decisions.

### Raw handshake retry and timeout boundaries

The pinned [poll loop](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L1665-L1700) checks synchronization timers only in `Synchronizing` and only while the handshake has not failed. A configured `sync_timeout` is due strictly after the elapsed interval from [synchronize](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L1538-L1553) and emits one `SyncTimeout { elapsed_ms }`; the timeout is diagnostic only and synchronization continues. A retry is due strictly after the last send clock and queues one [request](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2349-L2415). The [packet queue](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2439-L2483) updates the send clock, so every queued request or reply refreshes the retry deadline while rejected, unknown, duplicate and stale replies do not. The [same-poll regression](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L4489-L4522) reports the timeout before the retry; the [failed-handshake regression](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L4757-L4792) suppresses both timers while answering requests, and the [one-shot regression](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L7475-L7533) checks repeated polls.

The [`timers` case](../../tests/unit/test_handshake.gd) begins above zero with distinct retry and timeout intervals. It checks strict equality and one-microsecond-after boundaries, floored timeout milliseconds, one-shot timeout, an independent send clock after a retry, timeout-before-retry transition order in one poll, disabled `-1` and zero timeouts, request-answer and follow-up-request refresh, unknown, duplicate and stale non-refresh, completion by a reply after the deadline without a poll timeout, running-state suppression, and sticky mismatch suppression from both request and reply paths.

The GDScript endpoint keeps its documented local policies for the [handshake bounds](../handshake.md#bounds-and-deliberate-differences): a disabled default timeout, integer microsecond clocks, bounded atomic refusal for invalid callback tokens and queue pressure, and an independent due timeout diagnostic when a retry is refused by capacity. The pinned timer boundaries, ordering, refresh and suppression obligations are the supported scope.

### Raw handshake retry warning thresholds

The pinned [`send_sync_request`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2349-L2386) increments the saturating `sync_requests_sent` counter while the handshake has not failed. It emits a one-shot warning through `report_violation!` when the count is strictly greater than `ProtocolConfig::sync_retry_warning_threshold`, and another one-shot warning when whole `elapsed_ms` from the `synchronize` start is strictly greater than `sync_duration_warning_ms`. The [configuration defaults](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/config.rs#L711-L975) are 10 requests and 3000 ms; competitive is 10/2000, high-latency 20/10000 and debug 5/1000, and both values reject zero. Both checks run only when a request is queued; telemetry never changes handshake state, packets or events.

The GDScript endpoint intentionally has no warning thresholds or violation/logging channel; its [options](../../addons/fortress_rollback/protocol/handshake_types.gd) expose only the nine operational handshake bounds and its status exposes only the thirteen handshake state fields. The [`warnings` case](../../tests/unit/test_handshake.gd) pins that property and status key set, then crosses the pinned default count (request 11) and duration by ordinary retries: starting at 5,000,000 us it polls at 7,999,999 us (2999 floored ms), 8,000,000 us (3000 ms equality), 8,000,001 us (still 3000 ms after flooring) and 8,001,000 us (3001 ms, the first crossing). Every poll must produce only a normal `send_request` transition and packet, with no warning event, timeout, or elapsed diagnostic. It then saturates the request count at `4294967295` and observes that progress reports the saturated count without a warning event. This is a reviewed telemetry divergence: pinned warning emission is not observable locally, while the protocol outcome, options/status shape and saturating count obligations are pinned.

### Raw handshake trace recorder bounds

The pinned [`HandshakeTraceRecorder`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/handshake_trace.rs#L149-L187) implements a fixed-capacity, allocation-free-after-construction recorder and reports [`HandshakeTraceOverflow`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/handshake_trace.rs#L140-L145) when overflowed. `try_new` reserves the full logical capacity and fails allocation structurally; `record` accepts exactly `capacity` snapshots, and the first subsequent record attempt latches terminal overflow and is dropped; `result` returns `Ok(slice)` or `Err(HandshakeTraceOverflow { capacity, recorded })`. [`activate_handshake_trace`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L1293-L1353) runs only in `Initializing`, rejects zero capacity, and records `Activated`; the [session builder validation](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/builder.rs#L297-L308) admits 1 through 64 records. The pinned [overflow regression](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L4526-L4545) returns the explicit two-record capacity result after one over-capacity attempt, and the [activation regression](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L4549-L4583) rejects zero, allocation failure and late activation.

The GDScript endpoint always records its bounded diagnostic transitions without an activation event or opt-in feature. Its `Options.max_transitions` defaults to 1024 and validates 2 through 4096; `begin` requires two records (`begin_synchronization` then `send_request`). When a planned operation would exceed the bound, [`_commit`](../../addons/fortress_rollback/protocol/handshake.gd) returns `BACKPRESSURE` and preserves state, outbox, events and existing transitions; the caller drains transitions and retries. The [`trace_bounds` case](../../tests/unit/test_handshake.gd) validates both capacity bounds and the copied option, records no activation on configure or pre-begin refusal, pins exact post-transition snapshot dictionaries and order across begin, initial send, final reply and a non-empty mismatch reply, checks exact capacity fill, atomic refusal and queue preservation for one-record and multi-record plans, and recovers after drain. It also pins timeout-only diagnostic commit when one transition slot is free after a refused retry (including pending-token pressure), no duplicate timeout on the next refused poll, and no record for packets rejected before dispatch. Records are owned deep copies consumed by `drain_transitions()`, including non-empty nested mismatch dictionaries; the record field shape is documented in the [handshake contract](../handshake.md#bounds-and-deliberate-differences).

These are reviewed recorder divergences: upstream uses opt-in finite reservation with terminal overflow and activation, while the GDScript backend uses an always-on bounded transition queue with atomic recoverable backpressure. Fixed-membership GDScript endpoints have no hot-join rearm path, so the recorder survival case is outside the supported surface. Other `mod.rs` and `handshake_trace.rs` behavior is recorded in the completed applicability audit below.

### Raw handshake trace event schema

The pinned [`HandshakeTraceConfig`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/handshake_trace.rs#L12-L46) copies the complete `HandshakeConfig`: minimum compatibility version, feature bits, player count, input width, FPS, prediction window, desync interval and configuration digest. Every [`HandshakeTraceEvent`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/handshake_trace.rs#L115-L136) stores the action, the post-transition protocol state, the complete local configuration, an optional remote configuration, remaining round trips, outstanding request count, bound remote connection id, the one-shot timeout flag and the sticky incompatibility. The [request and reply recording sites](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2640-L2814) attach `Some(remote configuration)` to every handled request and reply, including answered-only, already-incompatible, not-synchronizing, duplicate, unknown and ambiguous-collision dispositions, while activation, begin, send and timeout events carry `None`.

Pinned request handling reports `Observed`, `Incompatible` when the request introduces the sticky mismatch, `AlreadyIncompatible` when a prior mismatch is terminal, and `AnsweredOnly` outside synchronization, while always answering. The [`HandshakeReplyDisposition`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/handshake_trace.rs#L70-L87) reply classification checks the synchronizing phase, then the sticky failure, then live membership; a non-live id is `AmbiguousRequestIdCollision` when the retained trace recorded a send collision for it, `Duplicate` when the trace recorded an accepted reply for it, and `Unknown` otherwise. Emitted request ids are `Fresh` or `Collision`. An accepted intermediate reply records its `HandleReply` snapshot before the follow-up `SendRequest` snapshot, and every event is a post-transition snapshot.

The GDScript endpoint always records its ten-field diagnostic transition (`action`, `token`, `disposition`, `state`, `remaining`, `outstanding_request_count`, `remote_connection`, `timeout_sent`, `mismatch`, `elapsed_ms`). It deliberately omits complete local and remote configuration snapshots: local configuration is immutable after `configure`, and the remote block survives only as the oriented first mismatch and the bound connection, packet limit and input delay. Its 128-bit caller tokens and exact consumed-token set make duplicate versus unknown exhaustive: a consumed token is a duplicate, every other non-live token was never emitted, and a live collision cannot make an id logically ambiguous, so there is no local `ambiguous_request_id_collision` disposition. The [`trace_schema` case](../../tests/unit/test_handshake.gd) pins the exact field names, value types and domains for every action, every local disposition, the elapsed sentinel and timeout value, the lowercase token and connection representations, the mismatch shape, and exact post-transition snapshots across begin, fresh and colliding sends, every request disposition, every reply disposition and a timeout diagnostic with a same-poll retry followed by a quiet poll.

This is a reviewed schema divergence: pinned events are opt-in snapshots with complete configuration copies, while the GDScript backend keeps an always-on bounded accounting record whose configuration evidence is the immutable local input and the oriented first mismatch. Other `handshake_trace.rs` and `mod.rs` behavior is recorded in the completed applicability audit below.

### Raw handshake wire layout

The pinned [MessageHeader](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/messages.rs#L291-L297) and [SessionConfigBlock, SyncRequest and SyncReply](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/messages.rs#L88-L114) structures use an 8-byte header: the two-byte `0xF5, 0x52` [sentinel](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/lib.rs#L307), a one-byte protocol version (6) from [PROTOCOL_VERSION](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/lib.rs#L527), exact zero flags and a 32-bit connection id. The [v6 fixture](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/wire_golden_v6.rs#L18-L27) then carries a 32-bit body variant, a 32-bit random echo, the one-byte compatibility version, 32-bit features, the 14-byte `SessionConfigBlock` (`num_players:u16`, `input_bytes_per_player:u16`, `fps:u32`, `max_prediction:u16`, `desync_interval:u32`) and a 64-bit digest, for 43 bytes. The native backend uses that pinned codec.

The [GDScript wire layout](../protocol.md#envelope) is intentionally separate. Its 44-byte header is `FRGP`, a 16-bit layout version of 3, a one-byte kind, exact zero flags, 16-byte session, 8-byte sender, 8-byte connection and a 32-bit payload length. A synchronization body carries a 16-byte token, one-byte compatibility version, 32-bit features, the canonical Godot configuration (including delay, formats, queue capacity, neutral bytes and ordered roster), an 8-byte digest and the 32-bit packet-limit extension. The [`wire_layout` case](../../tests/unit/test_handshake.gd) fixes every field offset of a 127-byte two-player request, verifies every decoded field including identity, token, features, configuration and digest, requires a reply to change only the kind byte, and refuses both exact pinned v6 handshake fixtures and the 54-byte pinned v6 Input fixture without changing handshake state, outbox, events or transitions.

This is a reviewed wire-format divergence: the native extension uses the pinned format, while the GDScript backend keeps its own version-gated format and never accepts pinned v6 bytes.

### Raw handshake request-id representation

The pinned [send_sync_request](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2349-L2415) draws a `u32` from the seeded `Pcg32` when `protocol_rng_seed` is configured or from the thread-local [random generator](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/rng.rs#L380-L413). The [live-id bound](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L100-L108) caps the [sync_random_requests BTreeSet<u32>](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L314) at 64 entries; when full, it evicts the lowest numeric id. A collision inserts no second set entry but still sends and counts another request. Replies echo the exact `u32`; removing a missing id is an ignored reply.

The GDScript endpoint has no RNG. Its caller supplies an opaque 16-byte token on `begin`, `poll` and `receive`, and the endpoint keeps exact byte identities in bounded live and consumed sets. All-zero and arbitrary high-byte tokens are valid; a collision retains one live entry and still counts the send, including at the live-token cap; a consumed token is refused with `TOKEN_REUSED` on `poll` and on a reply's follow-up token; live-token capacity pressure returns `BACKPRESSURE` instead of evicting an id, while valid configuration reserves a consumed set at least as large as the roundtrip count. The [`tokens` case](../../tests/unit/test_handshake.gd) checks exact sixteen-byte placement, high-bit and zero-token handling, full-width live and consumed keys, atomic consumed-token reuse refusal, collision acceptance at the live cap with its recorded disposition, callback-token validation on `receive`, queue preservation across refusals, two tokens sharing their low 32 bits remaining distinct live identities, and refusal of malformed token widths without state change. Existing [`echoes` and `backpressure` cases](../../tests/unit/test_handshake.gd) cover collisions and hard bounds.

This is a reviewed token-representation divergence: pinned upstream ids are 32-bit random values with lowest-id pruning, while the GDScript endpoint requires caller-supplied 128-bit opaque tokens with explicit reuse and capacity fences. The [handshake bounds contract](../handshake.md#bounds-and-deliberate-differences) states the public policy.

### Protocol event variants

The pinned [`Event<T>`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/event.rs#L20-L62) is an internal protocol event enum with nine variants: `Synchronizing { total, count, total_requests_sent, elapsed_ms }`, `Synchronized`, `Input { input, player, peer_connect_status }`, `Disconnected`, `Goodbye`, `NetworkInterrupted { disconnect_timeout }`, `NetworkResumed`, `SyncTimeout { elapsed_ms }` and `Incompatible { reason }`. It derives `Debug`, `Clone`, `PartialEq` and `Eq`; the explicit [`Display`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/event.rs#L64-L96) renders progress, input, interruption, timeout and incompatibility text. The inline tests cover construction, clone, equality, debug and display for most variants plus zero and maximum synchronizing values, zero interruption and timeout values and a null input frame. The Kani module [declares `EVENT_VARIANT_COUNT = 7`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/event.rs#L630), a dead constant, and its all-variant proof compares only `Synchronizing` against six other variants, not pairwise distinctness across all nine. Neither stream is whole-enum proof coverage.

The GDScript protocol endpoints publish dictionaries with a lowercase `kind` and owned values. The handshake emits `synchronizing` with the four pinned progress fields, `synchronized`, `sync_timeout { elapsed_ms }` and `incompatible { reason: { field, ours, theirs } }`. The input endpoint adds `network_interrupted { disconnect_timeout_ms }`, `network_resumed`, `disconnected { reason }`, `inputs_received { start_frame, frame_count }`, `input_failed { frame }`, `checksum_received { frame, checksum }`, `drop_barrier` with its complete wire payload and the reserved fatal `event_capacity_exceeded { terminal_cause }`. Pinned `Input` is internal and is not forwarded to users; the local port exposes a user-visible summary of the newly staged contiguous rows, while the accepted rows travel through the retention callback and peer status gossip remains state rather than an event snapshot. A remote `Goodbye` becomes `disconnected` with its integer reason, a timeout becomes `disconnected` with `"timeout"`, and a local close also publishes its own integer reason. The peer session adds `peer` to published endpoint events, consumes `checksum_received` and `drop_barrier` internally, publishes its own pacing and close diagnostics and can append `close_failures` to a retained fatal event.

The [`event_surface` case](../../tests/unit/test_protocol_events.gd) pins every raw endpoint kind in this scope: exact field names, value types and payloads, zero and floored millisecond boundaries, oriented incompatibility values, partial and batched input summaries, duplicate-only silence, the input-failure frame, the fatal capacity event and its terminal cause, the drop-barrier payload, stale-era event suppression, one-shot drains and detached handshake mismatch values. Existing lifecycle, input and peer cases pin event order, consumption and the peer-session projection.

This is a reviewed representation divergence: pinned events are typed enum values with trait formatting, an internal per-player `Input` event and distinct goodbye/disconnect variants, while the GDScript backend publishes named dictionaries with user-visible input summaries, reason fields and additional endpoint diagnostics. The local surface has no `Display`/`Debug` renderer or `Clone` trait; applications read the dictionaries directly. Event queues are bounded: a lifecycle-enabled endpoint publishes the fatal capacity diagnostic and terminates on overflow, while an endpoint without lifecycle options returns `BACKPRESSURE` and preserves the queue for a drain. The peer session terminates the match and publishes the fatal capacity diagnostic only when no other fatal cause is retained.

### Raw link interruption and resume

The pinned [P2P event translation](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L16522-L16531)
adds the remote address to both events and carries the warning margin into
`NetworkInterrupted`. The [public Rust drain](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L12422)
consumes queued events. The GDScript byte peer reports an owned byte ID in
`peer` and the configured margin in `disconnect_timeout_ms`.

The [`interrupted_resume` case](../../tests/unit/test_peer_lifecycle.gd)
lets an established peer go silent past the warning boundary, then
delivers genuine packets from that remote. The two drains each return one
dictionary. The first names the remote and reports a 1,525 ms margin for
the configured 475 ms warning threshold and 2,000 ms expiry threshold.
The second names the same remote and reports resumption. The next drain
is empty. Continued contact and renewed expiry still use the strict
timeout boundary. The [running liveness audit](#scoped-running-liveness-audit)
covers timer and admission rules separately.

### Confirmed frontier after a delay raise

The pinned Rust [delay raise](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L13294-L13332)
adds gap-fill inputs and stamps the local slot before sending them. A
[confirmation read](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L11920)
folds the updated slot. The GDScript peer refreshes its cached confirmation
limit before returning from the raise.

In [`raised_frontier`](../../tests/unit/test_peer_session.gd), two peers
start with delays of two and zero. After actual input arrives from the
delayed peer, the on-time peer advances to simulation frame one and reports
confirmed frame zero. Raising its delay to one moves confirmation to
frame one before another poll or advance. The [original differential](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/373)
observed Rust at frame one and the stale Godot result at frame zero.
The [peer session contract](../peer-session.md) documents the wider fold,
including the separate relay-floor and reactivation obligations.

### Confirmed input lookup

The pinned [Rust lookup](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L12466-L12505)
returns retained actual inputs in player handle order. A frame beyond
confirmation produces a structured error. The sync layer rejects frames
whose inputs are unavailable. The [Rust tests](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L30902-L31084)
cover the frame sentinel and the confirmation boundary. The discard test
allows either outcome if the row still happens to be retained.

The GDScript byte peer returns an owned row with per-slot input statuses.
It returns null for unavailable frames and withholds affected rows until
the application finishes rollback repair. The
[`confirmed_input_lookup` case](../../tests/unit/test_peer_session.gd)
exchanges actual input packets between two peers. It observes confirmation
before repair, recovers without a forward step, and reads original bytes
in slot order. After the queue wraps, both peers still expose the latest
confirmed frame and refuse the evicted frame. Previously returned rows
stay readable and preserve their contents across wrap and caller writes.

The ledger maps the fixed-roster GDScript lookup. Native driver publication,
Rust error representation, and other confirmation consumers retain their
separate gates.

## Scoped running liveness audit

The [peer timing contract](../peer-lifecycle.md#timing-and-interruption) lists
the defaults. The pinned Rust builder sets the warning and timeout to 500 ms
and 2,000 ms. Its `SyncConfig` and `ProtocolConfig` independently set idle
keepalive and quality reports to 200 ms. The port injects integer microseconds
and compares the same running-link thresholds.
[Rust builder defaults](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/builder.rs#L43-L44),
[keepalive default](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/config.rs#L158-L167),
[quality default](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/config.rs#L712-L717).

| Scope | Pinned boundary and Godot witness |
| --- | --- |
| Idle control timers | Quality and idle keepalive are due strictly after their intervals. The quality report runs first and updates the last-send clock. `test_endpoint_lifecycle.gd::strict_timers` also observes a standalone keepalive when quality is not due. [Rust poll and send order](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L1764-L1776). |
| Running silence | Silence at equality leaves the link live. The first poll after the warning threshold emits the configured timeout-minus-notify margin in milliseconds. Expiry has its own strict threshold. `strict_timers` checks both boundaries and the warning payload. [Rust boundary test](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L7420-L7472). |
| Receive refresh and resume | A packet must pass connection and state admission before refreshing the clock. The first admitted packet after a warning emits resume before body dispatch. An admitted ACK can refresh the clock even if its frame is unusable. `test_endpoint_lifecycle.gd::liveness` covers a stale connection, accepted keepalive, repeated contact and future ACK. [Rust receive gate](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2520-L2564). |
| Default player timeout | Rust's default halt policy publishes remote disconnect and latches a confirmed ceiling. The two-peer `test_driver_lifecycle_parity.gd::interrupted_recovery_expiry` witnesses driver and expert expiry after a resumed rollback and checks that neither starts more game work. The [lifecycle comparison](../oracle-p2p.md#lifecycle-observations) retains the Rust post-expiry projection. [Rust halt dispatch](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L14040-L14047). |
| Last spectator host goes silent | Rust expires after equality and drains the buffered prefix. Godot expires at equality and stops playback. The buffered-host witness observes both paths, and the Godot clean-tail case preserves completion after authenticated END. [Buffered host timeout](../spectators.md#buffered-host-timeout). |

These scopes cover ordinary running links and a fixed two-peer halt. Family
decisions for synchronization, retransmission, coordinated drop, redundant
spectator hosts and other behavior beyond these scopes are recorded in the
[completed applicability audit](#completed-source-applicability-audit).

## Scoped local input submission audit

The pinned contract lives in
[`src/sessions/p2p_session.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs)
(SHA-256 `5dce451f2f1ce4e05fe0bcc5c6a8cd7b26fe38febfed26eb448196eb5f92ec4f`).
[`add_local_input`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L6355-L6383)
rejects a non-local handle with `InvalidRequestKind::NotLocalPlayer`, stores
`PlayerInput::new(sync_layer.current_frame(), input)` at the sparse handle slot,
and overwrites an earlier sample for the same player. [`advance_frame`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L6415)
and [`drive_frame`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L6476)
first require `Running`, then every local slot to be `Some` ([6564-6573](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L6564-L6573))
and return `MissingLocalInput` before local registration. Registration
([6690-6714](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L6690-L6714))
stamps each `PlayerInput` with the sync layer's actual frame and updates the
local connection status only when the input was not dropped. The row set reaches
remotes only while no local input carries `Frame::NULL`
([6716-6740](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L6716-L6740)).
A successful advance clears every local slot ([6799](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L6799));
[`recover_confirmed_inputs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L6465)
and the non-advancing drive path leave staged inputs untouched. Pinned tests
cover valid, remote and invalid handles, overwrite and sparse slots ([30245-30323](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L30245-L30323)),
missing input, not-synchronized, clearing after advance and dropped-input send
suppression ([30330-30452](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L30330-L30452)).

The local expert surface is
[`FortressSession`](../../addons/fortress_rollback/core/session.gd).
[`validate_local_input`](../../addons/fortress_rollback/core/session.gd)
(129-141) requires an idle configured session, a local slot, a sample frame equal
to the current frame, the exact input width and no differing retained sample.
[`submit_local_input`](../../addons/fortress_rollback/core/session.gd) (145-162)
makes an identical current sample idempotent with the scheduled receipt frame as
its value, rejects a differing retained sample with
`INPUT_ALREADY_SUBMITTED` and value `-1`, then queues the sample.
[`scheduled_local_input`](../../addons/fortress_rollback/core/session.gd) (234-241)
returns an owned copy with the scheduled frame and `CONFIRMED` status.
[`begin_advance`](../../addons/fortress_rollback/core/session.gd) (511) and
[`_begin_advance`](../../addons/fortress_rollback/core/session.gd) (542-598)
require every local sample before planning, and a successful `ADVANCE` completion
releases every local sample (655-657). [`begin_recovery`](../../addons/fortress_rollback/core/session.gd)
(518) returns `OK` with no plan when recovery is idle and leaves samples
untouched; a pending rollback returns `READY` with the correction batch, which
the caller must process, and also leaves samples untouched.

The driver wrapper ([`step`](../../addons/fortress_rollback/core/driver.gd) 200,
[`_step`](../../addons/fortress_rollback/core/driver.gd) 386-434) collapses
identical duplicate list entries, rejects conflicting duplicates with
`INPUT_ALREADY_SUBMITTED`, rejects null or non-local entries, and counts
expert-staged samples toward a complete frame. The peer facade
([`_samples_code`](../../addons/fortress_rollback/core/peer_session.gd) 916-930)
is stricter: it rejects any duplicate player entry and validates the complete
effective set before submitting anything.

The reviewed differences are below. Pinned overwrites a repeated player sample,
while the local expert session rejects a differing repeat and makes an identical
repeat idempotent; the driver accepts one entry per player by collapsing
identical duplicate list entries and refusing conflicts. Pinned stamps the frame
inside `add_local_input`; the local expert call requires the caller's frame to
equal the current frame, `Driver.step` validates the caller-provided
`LocalInput.sample_frame`, and `Driver.step_local` infers it. Pinned clears staged inputs
when `advance_frame` advances; the local core releases them when the final
`ADVANCE` callback completes, and retains them through validation, stalls,
open-batch refusals, callback failures and recovery. Pinned reports
`MissingLocalInput` during the drive; local `begin_advance` returns
`MISSING_LOCAL_INPUT` before planning, and the driver list reports it before
polling. Pinned dropped-input suppression covers a sync-layer dropped sample; a
local queue add failure returns `INPUT_FAILED` before any send and preserves the
staged prefix for retry. Pinned sparse slots are `Option` gaps in one vector;
local sparse slots are queue indices. Pinned `NotLocalPlayer` carries the handle,
`MissingLocalInput` carries no payload, and the internal `MissingInput` carries
the handle and frame; the local codes carry no payload.

The public driver and expert `begin_advance` evaluate the confirmation fold after
staging ([session.gd:511-512, 579](../../addons/fortress_rollback/core/session.gd)),
while the peer captures the pinned pre-staging fold and passes it to the private
`_begin_advance` ([peer_session.gd:476-478, 381-388](../../addons/fortress_rollback/core/peer_session.gd)).
In the one-frame prediction window with zero delay, the driver can admit one frame
earlier than the peer and pinned; state and input order are unchanged, so this is
a cadence-only divergence on the non-network API. A peer list longer than its
local set returns `MISSING_LOCAL_INPUT` before membership checks; the error shape
is local.

The [`local_input_admission`](../../tests/unit/test_driver.gd) case pins the
validation matrix (negative, remote, out-of-range, wrong frame, short and long
width, valid sparse slot), refusal atomicity, receipt ownership, the
identical/conflicting repeat pair, the scheduled frame and status, recovery,
the complete-set gate on a two-local session, open-batch `BUSY`, sparse packing
order in the `ADVANCE` request, save/advance completion, release after success,
delayed scheduling, metadata-before-missing precedence, stale-frame refusal
and next-frame acceptance. The mapped [`input_validation`](../../tests/unit/test_driver.gd),
[`missing_samples`](../../tests/unit/test_driver.gd),
[`input_exhaustion`](../../tests/unit/test_driver.gd) and
[`stall`](../../tests/unit/test_driver.gd) cases cover the driver list, expert
mixing, terminal limits and the SAVE-to-ADVANCE release boundary;
[`staged_sample`](../../tests/unit/test_driver_recovery.gd) covers
pending-rollback recovery, and [`scheduled_inputs`](../../tests/unit/test_peer_session.gd)
covers the peer facade. On Godot 4.3 and 4.7.2 at seed 1701 the focused case
passed 126 assertions in each of two fresh processes per invocation, and
the full `test_driver.gd` suite passed 13 cases and 735 assertions per fresh
process (1,470 across two).
Ten targeted production mutants fail named assertions
(`TOTAL 10 SURVIVED/0`); no check was weakened.

This scope covers the local input submission and retry surface only. Transport
send, retransmission, queue capacity, input delay raises, rollback repair and
the peer event projection stay with their existing scopes.

## Scoped player registry audit

The pinned source is
[`src/sessions/player_registry.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/player_registry.rs)
(SHA-256 `413f7fff157486ea62bc80356eeb63a51d9c7be95dd4f0497a7e205e322fa3ca`).
[`PlayerRegistry`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/player_registry.rs#L17-L27)
maps `PlayerHandle` to `PlayerType<Address>` in a `BTreeMap` and keeps one protocol
endpoint per distinct remote or spectator address.
[`add_player`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/builder.rs#L319-L363)
rejects a duplicate handle; a player handle outside `0..num_players` is invalid, and
a spectator handle must be above it.
[`start_p2p_session_after_mesh_guard`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/builder.rs#L1586-L1650)
then requires every player handle `0..num_players` to be registered
(`NotEnoughPlayers`), and creates one endpoint per unique remote or spectator
address; handles sharing an address share that endpoint and its input row. A session
with zero local players or with no remote address is accepted at this layer; the
required-handle helpers and the local-only build path stay usable.

The query surface derives ascending handles from the sorted map. Local handles,
remote handles and spectators are filtered by type
([87-101](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/player_registry.rs#L87-L101),
[162-176](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/player_registry.rs#L162-L176),
[236-250](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/player_registry.rs#L236-L250));
[`num_players`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/player_registry.rs#L254-L259)
counts local and remote handles but not spectators.
[`handles_by_address`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/player_registry.rs#L295-L315)
matches remote and spectator addresses, excludes local handles and keeps ascending
order; two handles at one address both return
([test 747-761](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/player_registry.rs#L747-L761)).
[`player_type`, `is_local_player`, `is_remote_player` and `is_spectator_handle`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/player_registry.rs#L339-L421)
answer unknown handles with `None` or `false`. The single-handle convenience helpers
return `NoLocalPlayers`/`MultipleLocalPlayers { count }` and
`NoRemotePlayers`/`MultipleRemotePlayers { count }`
([122-132](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/player_registry.rs#L122-L132),
[196-206](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/player_registry.rs#L196-L206)).
Pinned tests [567-1033](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/player_registry.rs#L567-L1033)
cover the empty/default registry, each role, mixed counts, address lookup, same-address
handles, unknown handles and the required-handle errors.

The port's counterpart is
[`FortressPeerSession._configure`](../../addons/fortress_rollback/core/peer_session.gd)
(104-159). It derives `locals` by matching the local message's `sender_id` against each
roster slot and `remotes` by distinct sender identity, requires the caller's declared
`local_players` (sorted) to equal that derived local set and at least one remote to
exist, and creates one endpoint per sorted sender with the ascending slots that share
it. [`_slots_by_peer`](../../addons/fortress_rollback/core/peer_session.gd) is the
address-to-handles map; [`_accept_remote`](../../addons/fortress_rollback/core/peer_session.gd)
(982-999) unpacks one input width per grouped slot in that order.
[`peer_ids`](../../addons/fortress_rollback/core/peer_session.gd) (708-713) returns
owned remote sender identities after sorting the address keys, and
`network_status().peers` is keyed by the same identity. `Config.validate`
([63-78](../../addons/fortress_rollback/core/config.gd)) rejects empty, duplicate and
out-of-range local slots for a non-spectator session; the input endpoint repeats the
roster role gate as defense in depth
([48-56](../../addons/fortress_rollback/protocol/input_endpoint.gd)).

The reviewed differences are below. Pinned permits a session with no local player and
a session whose handles are all local; the fixed-membership peer requires at least one
local slot (`Config.validate`) and at least one remote address
(`remotes.is_empty()`), because offline play belongs to `FortressSession`/`Driver` and
confirmed-only playback belongs to `FortressSpectatorSession`. Pinned carries
spectator handles inside the same session and builds spectator endpoints; the port's
peer has no spectator handles, and hosted viewers use the SignalFish spectator
host/viewer surfaces. The Rust single-handle helpers, `player_type`,
`all_player_handles` and `Debug` formatting are typed conveniences over the registry;
callers name player slots explicitly, `peer_ids()` lists remote addresses and role
errors use typed result codes, so those helpers have no separate port obligation.
Unknown-handle classification is observed through the public typed calls
(`input_delay` returns -1 for a remote slot, `set_input_delay` and
`scheduled_local_input` reject remote slots) rather than a `player_type` query.

The [`role_registry`](../../tests/unit/test_peer_session.gd) case pins a 13-row
configure matrix (single, two-local, unsorted, missing, remote-declared-local,
duplicate, out-of-range, empty, unknown sender, all-local and middle-slot locals), the
sorted/owned remote identity list, address-to-ascending-slot grouping, rejection
atomicity and a live two-handle remote row unpacked into both slots.
[`multiple_locals`](../../tests/unit/test_peer_session.gd) and
[`mesh`](../../tests/unit/test_peer_session.gd) cover the running grouped-local and
2-8-peer paths. On Godot 4.3 and 4.7.2 at seed 1701 the focused case passed 59
assertions in each of two fresh processes per invocation; the full suite and targeted
mutants are recorded in the session evidence.

This scope covers fixed-roster role derivation and address grouping only. Spectator
membership and failover stay with [spectators](../spectators.md); live transport and
lifecycle qualification stays with #75.

## Scoped caller disconnect request audit

The pinned source is
[`src/sessions/p2p_session.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs)
(SHA-256 `5dce451f2f1ce4e05fe0bcc5c6a8cd7b26fe38febfed26eb448196eb5f92ec4f`).
Pinned `P2PSession` exposes caller-requested per-handle departures.
[`remove_player`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L11426-L11487)
refuses a latched confirmed ceiling with `WrongProtocolState { Halted }`
([11431-11437](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L11431-L11437)),
unknown and spectator handles with `DisconnectInvalidHandle`, local handles with
`DisconnectLocalPlayer` and an already-removed slot with `PlayerAlreadyRemoved`
([11481-11486](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L11481-L11486)),
then hands the rest to `begin_coordinated_drop`.
[`disconnect_player`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L11542-L11599)
refuses unknown and local handles the same way, maps a connected remote to
`disconnect_player_with_policy(handle, None, DisconnectBehavior::Halt,
DisconnectEventPolicy::Suppress, GracefulDropFailurePolicy::DisconnectAndHalt,
RemoteDisconnectNotification::UserRequested)`
([11573-11582](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L11573-L11582)),
repeats `AlreadyDisconnected` otherwise and disconnects a spectator endpoint at
NULL frame. [`disconnect_behavior`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L11204-L11211)
exposes the pinned behavior getter and a per-request policy tuple; the port
instead carries one config-time `disconnect_behavior` (`HALT` or `CONTINUE`,
read by the drop barrier) without the getter or the tuple.

The port's counterpart is
[`FortressPeerSession.close`](../../addons/fortress_rollback/core/peer_session.gd)
(755-784). Fixed membership has no per-handle disconnect or removal API:
`close(now_us, reason)` is the only caller-initiated departure and it queues
the caller reason on every open link. A single-peer caller departure is
expressed by that peer closing its own endpoints; survivors observe the Goodbye
into the coordinated barrier
([`_collect_events`](../../addons/fortress_rollback/core/peer_session.gd)
1056-1061, [`_drop_peer`](../../addons/fortress_rollback/core/peer_session.gd)
1074-1079) and agree the frozen frame before the slot lifts. The halt-ceiling
refusal maps to the `TERMINATED` gate plus the confirmation ceiling
(957-981); `AlreadyDisconnected` and `PlayerAlreadyRemoved` have no
caller-reachable double departure because re-observation is idempotent
([peer_drop_barrier.gd](../../addons/fortress_rollback/core/peer_drop_barrier.gd)
228-230).

The reviewed differences are API shape. The per-handle entry gates, the
`Disconnect*`/`PlayerAlreadyRemoved` error taxonomy and the `DisconnectBehavior`
policy tuple have no port counterpart; the protected obligation — a
caller-side departure joins the same survivor agreement as any other departure,
the departed slots stop moving confirmation, and the match continues when every
peer opts into `CONTINUE` — is mapped instead. The port caller view stays fixed
after a departure: `peer_ids()` never shrinks, and
[`diagnostics()`](../../addons/fortress_rollback/core/peer_session.gd)
(644-654) flags the departed row while live rows carry neither flag: `departed`
until the agreement commits, then `dropped` with `freeze_frame` at the agreed
cut. `_terminate_links`
(1244-1259) reports shutdown goodbyes with reason 255; caller closes keep the
caller reason.

Pinned inline tests directly cover the refusal gates and the request paths:
kick basics with the local, invalid-handle and double-disconnect refusals
([30557-30604](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L30557-L30604)),
the halt-ceiling removal rejection
([23494-23553](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L23494-L23553)),
the reopened-pending close-first taxonomy
([40596-40700](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L40596-L40700)),
the committed-drop retransmission family that builds caller-removed meshes
([50537-50800](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L50537-L50800))
the fleet convergence corpora
([fleet.rs](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/tests/simulation/fleet.rs#L2069-L2140))
and the soak container bounds and ignored 4M-frame suite
([soak.rs](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/tests/network/soak.rs#L65-L126)).
Source-observed only: the `disconnect_behavior()` getter (tests mutate the
field directly), `DisconnectStatusNotFound` as a reachable invariant guard, and
the doc-stated removal during initial synchronization.

The [`caller_departure_requests`](../../tests/unit/test_peer_session.gd) case
pins the close-only method set (with the inherited `Object.disconnect` trap),
a three-peer `CONTINUE` mesh where peer 2 closes with reason 7, equal survivor
cuts with one `peer_dropped` event each, the caller reason on the observed
`disconnected` events, the fixed `peer_ids()`/diagnostics view, stale
departed-packet immunity, and a continuation past the cut whose departed rows
repeat one frozen value with `DISCONNECTED` status. On Godot 4.3 and 4.7.2 at
seed 1701 the focused case passed 474 assertions in each of two fresh processes
per invocation; six targeted production mutants fail named assertions
(`TOTAL 6 KILLED / 0 OTHER`, session evidence).

This scope covers the caller disconnect/removal request paths only. The
coordinated-drop agreement machinery, witness and transfer qualification stays
with #48; wire-level Goodbye, Shutdown and endpoint close behavior stays with
the [disconnect lifecycle audit](#scoped-disconnect-goodbye-and-shutdown-lifecycle-audit).

## Scoped advance and drive step pipeline audit

The pinned source is
[`src/sessions/p2p_session.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs)
(SHA-256 `5dce451f2f1ce4e05fe0bcc5c6a8cd7b26fe38febfed26eb448196eb5f92ec4f`).
[`advance_frame`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L6415-L6419)
and
[`recover_confirmed_inputs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L6465-L6467)
delegate to one shared
[`drive_frame(mode)`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L6476-L6833)
that flips only the local-input proof and send, the frame-0 save, the simulation
advance and the stall accounting. The drive polls remotes first, applies the
state gate, finalizes the previous call's speculative replay checksums, schedules
desync checksum sends before the confirmation fold, folds the confirmed frontier
once per drive, repairs the first incorrect frame through
[`adjust_gamestate`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L14457-L14735)
with the `LoadGameState → (SaveGameState?, AdvanceFrame)` request order, records
the confirmed replay rows, moves the discard frontier, publishes
[`wait advice`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L16303-L16315)
at skew three with a sixty-frame re-arm, and decides the advance by lockstep
equality or `frames_ahead < max_prediction` with a NULL confirmed frontier read
as the current frame. The poll pass alone stages endpoint events and never
discards inputs or publishes advice.

The port counterpart is
[`_prepare_step`/`_prepare_recovery`](../../addons/fortress_rollback/core/peer_session.gd)
(451-506, 424-449) feeding the core plan
([`_begin_advance`](../../addons/fortress_rollback/core/session.gd) 542-598),
whose ordered SAVE/LOAD/ADVANCE requests the driver consumes
([driver.gd](../../addons/fortress_rollback/core/driver.gd) 442-513) before the
step result drains the core events and emits one completion per configured
non-BUSY attempt. The plan order matches the pinned repair order: a boundary `SAVE`
before the correction `LOAD` only at check distance one, interior `SAVE`s
between resimulation `ADVANCE`s, then the boundary `SAVE` and the new `ADVANCE`.

Five differences are reviewed intentional divergences, each with the protected
obligation intact. A paced advance returns an explicit `PREDICTION_STALL` with
no batch where the pinned drive returns `Ok` without an `AdvanceFrame` request
(a save-only request set remains possible); a stalled step can still
complete a correction batch and never advances while the window is full. The
port's stall counter includes lockstep waits that the pinned `record_stall`
excludes by comment; rejected and recovery calls never count. Event-queue
overflow terminates with a retained `event_capacity_exceeded` terminal cause
where the pinned queue evicts the oldest routine event for any incoming event,
rejects an incoming routine event when only durable events are queued and
otherwise replaces the oldest durable event; a
disconnect cause is never silently dropped and drains stay one-shot and owned.
Idle recovery runs zero callbacks where the pinned drive in a save mode still
returns a `SaveGameState`-only batch (lockstep returns no requests; pinned
`replay_recording.rs` 386-393); recovery
never advances, never consumes a staged sample and never counts a stall. A
pending coordinated drop refuses the step with `PREDICTION_STALL` where the
pinned session caps the fold with `held_at` and keeps advancing; no speculative
confirmation or advance passes an uncommitted cut (machinery stays with #48).

Pinned inline tests cover the advance refusals and request sets
([30245-30550](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L30245-L30550)),
the confirmation-fold cache
([27612-27700](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L27612-L27700)),
the fail-closed gate
([34146-34180](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L34146-L34180)),
the `adjust_gamestate` clamps
([17575-17912](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L17575-L17912)),
the wait-advice corpora
([fleet.rs 3295-3364](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/tests/simulation/fleet.rs#L3295-L3364))
and the recovery boundary in
[`replay_recording.rs` 327-580](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/tests/sessions/replay_recording.rs#L327-L580).

The [`step_service_surface`](../../tests/unit/test_peer_session.gd) case pins
the step result surface, attributed one-shot event drains, the peer-tier stall
counter with a conflicting-retry refusal, the exact correction plan order, idle
recovery with zero game callbacks, failed-step event retention, and exactly one
completion per configured attempt. The [`statistics`](../../tests/unit/test_peer_lifecycle.gd)
case additionally pins `skip_frames == frames_ahead` at the exact threshold
advantage. On Godot 4.3 and 4.7.2 at seed 1701 the focused case passed 117
assertions in each of two fresh processes per invocation; nine targeted
production mutants across `session.gd` and `peer_session.gd` fail named
assertions (session evidence).

This scope covers the session-level drive pipeline only. Wire-level input send,
ACK and checksum behavior stays with the protocol scopes; the coordinated-drop
agreement stays with #48; the live transport qualification stays with #75.

## Scoped gossiped disconnect fold audit

The pinned source is
[`src/sessions/p2p_session.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs)
(SHA-256 `5dce451f2f1ce4e05fe0bcc5c6a8cd7b26fe38febfed26eb448196eb5f92ec4f`).
Pinned `P2PSession` folds remote disconnect gossip on every drive.
[`update_player_disconnects`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L15949-L16275)
early-outs on a healthy mesh view
([15956-15997](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L15956-L15997);
`status_table_is_clean` [1544-1546](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L1544-L1546),
`endpoint_requires_disconnect_fold` [1549-1551](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L1549-L1551)),
mines per-slot connectivity and the minimum confirmed frame over running
non-reserved endpoints plus the connected local view
([16121-16169](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L16121-L16169)),
propagates when a slot is disconnected in any view while the local view is
connected or sits higher
([16171-16179](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L16171-L16179)),
keeps a monotone committed-cut fence
([16057-16067](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L16057-L16067)),
groups the teardown per address with one representative and an
`Emit`/`Suppress` event policy
([16200-16246](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L16200-L16246)),
and fail-closes a missing representative on the lazily captured confirmed
ceiling ([16220-16236](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L16220-L16236),
[`enter_fail_closed_disconnect_state_at`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L13921-L13932)).
The fold runs inside every
[`drive_frame`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L6482-L6487)
after the poll and before the state gate. The gossip bit latches monotone per
endpoint era
([`merge_peer_connect_status`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/mod.rs#L2908-L2910)),
and the teardown re-adjusts an already-disconnected slot down to the mesh cut,
re-rolls frozen values and evicts stale checksums
([14141-14382](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L14141-L14382)).
Only `RemoteDisconnectNotification::UserRequested` ever sends a Goodbye
([14004-14011](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L14004-L14011)).

The port has no gossip-driven disconnect fold; that is the reviewed intentional
divergence. The wire cannot carry a disconnect bit:
[`_status_code`](../../addons/fortress_rollback/protocol/input_endpoint.gd)
(406-417) refuses a `disconnected` or nonzero-`epoch` status with
`UNSUPPORTED_KIND` in both directions, and `_merge_statuses` (476-480) merges
only `last_frame` with `maxi`. A drop enters only through the survivor's own
endpoint event (timeout 61-67, goodbye 99-101 in
[`endpoint_lifecycle.gd`](../../addons/fortress_rollback/protocol/endpoint_lifecycle.gd)),
routed by `_collect_events`/`_drop_peer` into the coordinated barrier
([`peer_drop_barrier.gd`](../../addons/fortress_rollback/core/peer_drop_barrier.gd)
`observed` 223-311). Third-party knowledge travels only as roster-bound barrier
messages, and a prepare that arrives before the survivor's own endpoint latched
the death is buffered (549-555) and consumed only inside `observed` (305-310);
the 2,000,000 µs link timeout is the observation backstop. An automatic timeout
departure that leaves more than one survivor additionally requires a
strict-majority quorum and one attested witness (245-264, 479-485); the last
survivor keeps the one-member freeze without a certificate.

The protected obligations survive by different mechanisms. Observed disconnect
knowledge is never silently dropped: every unappliable agreement ends the match
with terminal `PROTOCOL_FAILED` (938-976, 248-264) where the pinned path latches
a `Synchronizing` halt ceiling. Frozen cuts and values are monotone:
below-floor cuts are refused before freezing
([`session.gd`](../../addons/fortress_rollback/core/session.gd) 367-384), a
certified survivor keeps its certified frame and value (575-585), and a late
lower prepare aborts `MISSING_HISTORY`. While a barrier is pending, its proposed
cut caps confirmation (202-209, folded at
[`peer_session.gd`](../../addons/fortress_rollback/core/peer_session.gd) 978) —
the port counterpart of the pinned pending-fold hold. Late packets from a
departed identity are accepted and ignored (846-848).

The [`gossip_disconnect_fold`](../../tests/unit/test_peer_session.gd) case pins
the equal-cut agreement with the caller reason, the fixed post-drop diagnostics
view, the `UNSUPPORTED_KIND` refusal of hostile `disconnected` and `epoch`
gossip on a live attribution, the departed-identity immunity, the absence of any
third-party freeze, and post-hostility stability with byte-identical frozen
values. [`pending_drop_holds_gossip_confirmation`](../../tests/unit/test_peer_drop_history.gd)
pins the pending cut cap. On Godot 4.3 and 4.7.2 at seed 1701 the focused case
passed 245 assertions per fresh shard with 0 failures; seven targeted production
mutants across `peer_session.gd`, `input_endpoint.gd` and the mesh case fail
named assertions (session evidence). The coordinated-drop transaction internals
stay with #48, the wire Goodbye/Shutdown lifecycle stays with the
`disconnect-goodbye-shutdown` scope, and hot-join reactivation machinery is
feature-gated upstream with no fixed-membership counterpart.

## Scoped replay container audit

The pinned source is
[`src/replay.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/replay.rs)
(SHA-256 `6764540cf44693fcb6d8d0f577bc7ea61d495ce11908350aefe50bccf0f73fa7`).
The pinned [`Replay`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/replay.rs#L103-L120)
container carries `num_players`, per-frame input rows, optional per-frame
`u128` state checksums and
[`ReplayMetadata`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/replay.rs#L731-L760)
with a serde-default `skipped_frames`. Encoding is bincode-compatible
([`to_bytes`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/replay.rs#L221-L223)),
and decoding is a hand-rolled bounded reader
([`decode_replay`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/replay.rs#L435-L593)):
the caller byte policy runs first
([`ReplayDecodeConfig`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/replay.rs#L128-L155)
defaults to no caller cap), every byte-carrying reservation is bounded
against the unread bytes
([`reserve_replay_vec`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/replay.rs#L414-L433)
with the minimum-footprint constants 377-391; zero-sized elements are exempt
from that byte bound because they allocate no storage and are bounded instead
by [`MAX_ZERO_SIZED_INPUTS`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/replay.rs#L146),
a separate CPU-work limit whose header-level product check (459-466) rejects
only counts above it), per-frame input widths and the
checksum count must match exactly (479-483, 527-532), checksum option tags are
a closed domain (543-555), metadata reads re-check the u16 player domain
(313-327), `skipped_frames` is optional (562-566), trailing bytes are refused
(574-579), and `validate()` (652-680) re-checks the frame/checksum lengths,
per-frame widths and metadata mirroring by default (587-591).

The port replaces the generic serde container with the fixed bounded FRRP
layout ([`replay.gd`](../../addons/fortress_rollback/core/replay.gd) 374-402);
that is the reviewed intentional divergence, and replay files are deliberately
not interchangeable
([coming from Rust](../integration.md#coming-from-rust)). The retained
obligations survive with port mechanisms: the caller byte policy
(`decode` 141-142) is stricter with a hard `MAX_BYTES` ceiling (31) and an
inclusive equal limit; hostile counts never allocate (133-134, 172-175 inside
the `valid_shape` ceilings 57-64); the width/count equalities and option-tag
domains become the fixed row layout and the flag/status/neutral-row refusals
(156-157, 186-197); the u16 domain becomes the 2-8 player domain with bounded
printable-ASCII text fields and the skipped ceiling plus skipped/flag agreement
(213-214, `is_valid` 69-106) — the port is deliberately stricter because
upstream admits 0-player replays and never ties `skipped_frames` to frame
content; trailing bytes are refused with the caller limit pinned
([malformed-file rows](../../tests/unit/test_replay.gd)); and `validate` folds
into admission, while the port-side per-row 16-byte input digests (108-116,
205) are a strengthening upstream lacks — pinned by
[`protects_input_rows`](../../tests/unit/test_replay.gd),
[`incomplete_prefix_digests`](../../tests/unit/test_replay_prefix.gd) and
[`status_integrity`](../../tests/unit/test_replay.gd). Recorder obligations map
the same way: `record_frame` is `_append` (495-510) with a per-frame digest
commit; upstream
[`set_checksum`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/replay.rs#L794-L803)
replaces any in-range slot, while the port narrows settlement to flag-0 slots
only (`_fill_input_checksum` 473-479, the documented
omit-rather-than-copy behavior after corrections), and
[`record_skipped_frame`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/replay.rs#L805-L825)
maps to the defensive neutral-row branch in the session recorder
([`session.gd`](../../addons/fortress_rollback/core/session.gd) 767-769) with
the skipped bookkeeping pinned on the decode side
([golden](../../tests/unit/test_replay.gd)). The
[`checksum_settlement_and_boundaries`](../../tests/unit/test_replay.gd) case
pins the no-overwrite guard, the free-slot fill and the inclusive caller-limit,
`MAX_FRAMES` and width-65536 boundaries. A probe across eight real-match
configurations (capacity down to 2, prediction down to 0, lag bursts, input
delay, sync-test) never drove the skipped branch (skipped counter 0
everywhere, session 794 receipts): the incremental recorder and the
reclaim-floor protection keep the recording window inside queue retention, so
the branch stays a cited-only defensive path. On Godot 4.3 and 4.7.2 at seed
1701 the case passed 11 assertions per fresh shard with 0 failures, the full
`test_replay.gd` suite passed 11 cases and 1,332 assertions per fresh shard on
both pins, and five targeted production mutants in `replay.gd` fail named
assertions (session evidence). `MAX_ZERO_SIZED_INPUTS` (146), the zero-sized
input family, the `usize`/`u64`/`u16` target mechanics and the `Display` impls
(683-711) are Rust-runtime-specific with no port obligation.

## Scoped replay session audit

The pinned source is
[`src/sessions/replay_session.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/replay_session.rs)
(SHA-256 `da29793a60673ebaa886b1c98fd115b1605493fa0048acfd1940fbbc7b4a6db5`).
The pinned
[`ReplaySession`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/replay_session.rs#L133-L158)
plays a recorded replay frame by frame without network, save/load or local
input. Its [`advance_frame`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/replay_session.rs#L709-L755)
resolves the previous frame's pending checksum first (711-716, comparison
309), refuses a missing row with `ReplayExhausted` (721-730), commits the
frame counter, and returns `SaveGameState` then `AdvanceFrame` in validating
mode (744-751) or only the advance otherwise; a desync is a non-fatal
`ReplayDesync` event in a bounded queue, not a failure. The port maps the
wrapper onto the standalone
[`replay_player.gd`](../../addons/fortress_rollback/core/replay_player.gd)
player: the request vector becomes the ordered
`begin_advance`/`complete_request` batch protocol (163-278) or callback
`step` (127-158), and the event queue becomes latch-and-stop playback with
pull-based failure evidence (303-311, 597-601). Six reviewed divergences are
recorded in the ledger scope `replay-session-playback`, each already pinned
port-side: validation SAVEs only on recorded-checksum or cache-boundary rows
(451-459) instead of every advance; the first comparison failure latches and
stops instead of accumulating; comparisons run synchronously at SAVE
completion instead of one frame later; a wrong-length callback checksum is
`DESYNC` instead of a muted `None` comparison; completion additionally
requires terminal validation instead of a positional check; and the frame
counter counts the next frame from 0 instead of counting the last advanced
frame from `NULL`. The protected obligations survive: construction refuses
structurally invalid recordings, `add_local_input` and
`local_player_handle_required` refusals become expert-mode refusal of the
callback entry points, and exhausted playback stays healthy and usable — the
refused advance never latches (173), so repeated calls keep returning
`FRAME_EXHAUSTED` with `failure_code` OK, `failure_frame` −1 and an empty
comparison, the terminal save gate fires only for v6 terminal evidence
(170-173, 552-559), and validation stays available afterward — after
exhaustion the paused boundary still opens and completes a real validation
batch. The
[`exhaustion_boundaries`](../../tests/unit/test_replay_expert.gd) case pins
that diagnostic cleanliness for the empty validation-budget recording
(upstream 1397-1418) and the played-out recording (upstream 885-902). On Godot
4.3 and 4.7.2 at seed 1701 the case passed 41 assertions per fresh shard with
0 failures, and three targeted production mutants in `replay_player.gd` (a
latched exhaustion, a blind terminal gate and an unconditional validation
save) each fail named assertions (session evidence). The event-queue
mechanics (queue cap, overflow counters, drain re-arm warning 629-654), the
`SessionMetrics` high-water publication (620-627) and the `Debug` impl
(784-802) are Rust-runtime-specific with no port obligation; the port
publishes `checked_checksum_count` (519-522) instead. Port-side
strengthenings with no counterpart in this file are the per-frame input-digest
gate (462-473), the bounded writer/reader views, checkpoint caching, and
navigation (`restore_before` 364-426), which upstream `ReplaySession` lacks
entirely.

## Scoped serialization utilities audit

The pinned sources are
[`src/checksum.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/checksum.rs)
(SHA-256 `1e866ff6f782f136c11811e1551afd5bb0e069bb3d3254705dec2f564c98fd1d`),
[`src/hash.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/hash.rs)
(SHA-256 `bb6ac2bc90b509f74a0727bee94fa76089277cf28b50d8c466bd62eccdc96396`),
[`src/rle.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/rle.rs)
(SHA-256 `70a06589e111e291395d7d54be74d73edaaa4843693b6cadc6a9e7fe7faf4e00`) and
[`src/rle/varint.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/rle/varint.rs)
(SHA-256 `245a66f93b3d44fb415c499fb661d8da582557273b56445dd7804d3f89b29143`).

Pinned
[`DeterministicHasher`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/hash.rs#L100-L203)
is a seeded
[FNV-1a 64](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/hash.rs#L67-L71)
whose
[integer writers](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/hash.rs#L138-L202)
pin fixed-width little-endian bytes, so a `usize` hashes identically on 32-bit
WASM and native targets. The port keeps the obligations on two seams. The
coordinated-drop digests in
[`peer_drop_barrier.gd`](../../addons/fortress_rollback/core/peer_drop_barrier.gd)
[derive](../../addons/fortress_rollback/core/peer_drop_barrier.gd#L1199-L1205)
a fixed-seed FNV-1a variant masked to 62 bits and remap zero to one, because
digest zero marks the final-candidate prepare on the wire. Its basis
`0x14650fb0739d0383` differs from the pinned basis `0xcbf29ce484222325`; the
reviewed divergence is that these digests are consistency checks between port
peers only, because every receiver re-derives the
[operation identity and target set](../../addons/fortress_rollback/core/peer_drop_barrier.gd#L789-L793),
re-derives the
[eras](../../addons/fortress_rollback/core/peer_drop_barrier.gd#L798-L810),
refuses a prepare whose
[roster](../../addons/fortress_rollback/core/peer_drop_barrier.gd#L560-L563)
it cannot reproduce, and gates
[backfill and commit rosters](../../addons/fortress_rollback/core/peer_drop_barrier.gd#L392-L394)
the same way, so the basis carries no compatibility weight while it stays
fixed. The
[`digest_derivation`](../../tests/unit/test_peer_drop_barrier.gd) case pins the
constants, the width bound, the single-byte formula, the byte order and the
roster and target packing with known answers, and asserts the listed vectors'
non-zero in-domain results. The zero-to-one remap has no direct test, because a
known answer that digests to zero has no constructible preimage: the running
state before the last byte would have to equal that byte. Game-side
state checksums keep the pinned semantics exactly: the documented sample hasher
is pinned against Rust known-answer vectors, including little-endian integers
and incremental equality
([test_integer_encoding.gd](../../tests/determinism/test_integer_encoding.gd)),
and the oracle games hash canonical bytes with true FNV-1a 64
([reference_game.gd](../../tests/oracle/reference_game.gd#L92-L97)).

Pinned
[`compute_checksum`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/checksum.rs#L149-L152)
serializes state once and hashes the bytes, with a
[Fletcher-16 alternative](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/checksum.rs#L241-L263)
and
[typed failures](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/checksum.rs#L267-L356).
The port keeps the 16-byte checksum domain but delegates the recipe to the
game, because GDScript has no serde reflection: the addon only transports,
retains and compares opaque blobs. The
[width gate](../../addons/fortress_rollback/core/snapshot_history.gd#L109-L121),
the
[report validation and scheduling](../../addons/fortress_rollback/core/peer_checksums.gd#L29-L75)
and the
[wire gate](../../addons/fortress_rollback/protocol/input_endpoint.gd#L640-L651)
enforce 16 bytes. The determinism obligation lands on the game recipe, and the
repository demonstrates and pins three: the sample hasher vectors, MD5 in the
[integration example](../../examples/integration/game.gd#L57-L65), and four
FNV-1a 32-bit lanes in the
[offline example](../../examples/offline/simulation.gd#L161-L170). Fletcher-16
is not offered in GDScript, and nothing dispatches on the negotiated
`checksum_algorithm` value, so it stays outside the advertised surface.

Pinned
[`rle.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/rle.rs)
with `rle/varint.rs` is the native wire's input compression: the consumer
[XOR-deltas against the reference frame and RLE-encodes](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/compression.rs#L112-L120)
the result, with wire-size guards derived from
[`DEFAULT_MAX_DECODED_LEN`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/rle.rs#L56).
The GDScript fixed-roster wire has no codec by design: batch rows travel as raw
bounded bytes, and the port pins the absence in `input_send_retransmission` — a
zero-run header byte is retained literally, and an RLE-shaped body is refused.
The budget obligations survive as that case's decoded-byte and aggregate-length
checks; wire admission (`bounded-wire-admission`) and replay container bounds
(`replay-container-bounds`) are already scoped, and the Rust round-trip corpus
stays Rust-side per the regression corpus applicability below. On Godot 4.3 and
4.7.2 at seed 1701 the new case passed 29 assertions per fresh shard with 0
failures (session evidence).

## Scoped convergence, JSON and error surface audit

The pinned sources are
[`src/sessions/checksum_basis.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/checksum_basis.rs)
(SHA-256 `106e776e1726d0540abfbe398a3b6259bf8028ad81ed0365f5c9881039e35c98`),
[`src/json.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/json.rs)
(SHA-256 `acaa799f74469cfd795c5839d8c7219b7ec897be34cd47520eb03deca725f877`) and
[`src/error.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/error.rs)
(SHA-256 `48540598db48b712f2d36a3b49083e9213fd47184f3f4ff2bba6f3422f7deb14`).

Pinned
[`checksum_basis.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/checksum_basis.rs#L1-L13)
is the converged checksum-basis tracker: a
[domain-separated term](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/checksum_basis.rs#L39-L48)
per dropped slot, a
[monotone boundary rule](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/checksum_basis.rs#L52-L81)
that only moves down and folds below an adopted fold floor, and an
[order-independent wrapping fold](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/checksum_basis.rs#L88-L102)
whose token is a pure function of the converged per-slot boundaries — the
recorded repair for the upstream #562 false negative. The port carries no
basis-token accumulator anywhere:
[`peer_checksums.gd`](../../addons/fortress_rollback/core/peer_checksums.gd#L11-L46)
stores frame to 16-byte checksums with no parallel token map and
[compares bytes without a token gate](../../addons/fortress_rollback/core/peer_checksums.gd#L105-L141);
the FRGP v3
[`Message`](../../addons/fortress_rollback/protocol/protocol_types.gd#L72-L118)
has no `basis_token` member and
[`send_checksum`](../../addons/fortress_rollback/protocol/input_endpoint.gd#L638-L653)
queues frame plus 16 checksum bytes only. That absence is pinned negatively
([test_input_endpoint.gd](../../tests/unit/test_input_endpoint.gd) refuses
`basis_token` among the message properties and pins the absent retention
status keys and the absent token/send-report methods, with `send_checksum`
pinned present), and the wire-level consequence is already
dispositioned by the `checksum-report-retention-basis` scope, so local
comparability rests on retained scheduled-history equality — the reviewed
intentional divergence recorded as
`converged-checksum-basis-tracker`. The hot-join quartet
(`release`/`is_representable`/`snapshot`/`adopt`) stays excluded with the
documented [hot-join gap](../../docs/supported.md) (issue #50). The pinned term
formula survives here only as the oracle-side
[Python re-derivation](../../scripts/oracle/drop_history_contract.py)
that validates pinned-Rust fixtures, never against the addon.

Pinned
[`json.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/json.rs#L115-L156)
is the feature-gated fallible JSON serializer shared by the telemetry and
metrics exporters: byte-exact compact and pretty output matching `serde_json`
([inline test](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/json.rs#L174-L185)),
a typed three-stage
[`JsonSerializationError`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/json.rs#L18-L69)
whose `source()` preserves the original error, and a
[count-then-exact-reserve](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/json.rs#L77-L113)
two-pass writer whose injected allocation refusal must not masquerade as valid
empty output. The port has no such module: GDScript `JSON.stringify` exposes no
typed serializer, allocation or UTF-8 failure surface over the diagnostic
dictionary domain, and greps for the upstream symbols over `addons/` return
zero matches. The surviving obligations land on
[`FortressDiagnosticTrace.to_json`](../../addons/fortress_rollback/core/diagnostic_trace.gd#L19-L44):
the style split survives as the indent toggle, determinism as fixed insertion
order plus sorted frames, and output validity as
[control-escape canonicalization](../../addons/fortress_rollback/core/diagnostic_trace.gd#L27-L39).
Failure observability moves to process-level gates: the strict 36-export probe
([diagnostic_json.py](../../scripts/reference/diagnostic_json.py)) refuses
engine errors, bans non-JSON constants, requires parsed compact to equal parsed
pretty with verbatim Unicode and control values, and the online replay failure
export becomes
[explicitly empty over its budget](../../examples/online/replay_viewer.gd#L652-L681)
while unit cases pin the declared export bounds and the serialized report's
identity exclusion. The allocation-failure and `InvalidUtf8` stages stay
excluded as engine-internal; byte-level Godot-versus-serde_json parity is
neither claimed nor required, and the telemetry/metrics payload shapes stay
with the still-pending `fortress:src/telemetry.rs` and `fortress:src/metrics.rs`
decisions. Recorded as `diagnostic-json-serialization`.

Pinned
[`error.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/error.rs#L1227-L1380)
defines the library's typed-failure taxonomy: `FortressError` plus seven
kind/reason enums (108 variants across eight enums), each with a lazily
formatted Display, a
[deliberately source-less](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/error.rs#L1509-L1513)
`Error` impl that keeps `Clone`/`PartialEq`, and the
[allocation discipline](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/error.rs#L1528-L1552)
that returns reservation failure instead of aborting; 106 inline tests pin
displays, traits and copy semantics. The port keeps typed failure identity but
changes the carrier: seven numeric `Code` enums in separate numeric spaces —
[session](../../addons/fortress_rollback/core/session_types.gd#L6-L33),
[input endpoint](../../addons/fortress_rollback/protocol/input_endpoint_types.gd#L4-L19),
[codec](../../addons/fortress_rollback/protocol/protocol_types.gd#L25-L35),
[queue](../../addons/fortress_rollback/core/input_queue.gd#L8-L21),
[snapshot](../../addons/fortress_rollback/core/snapshot_status.gd#L4-L17),
[handshake](../../addons/fortress_rollback/protocol/handshake_types.gd#L4-L14)
and
[relay transport](../../addons/fortress_rollback/transport/signalfish_relay_types.gd#L4-L18) —
— with three of the seven spaces (session, input endpoint, relay transport)
providing `reason_text` statics as the Display analog with a documented
unknown-code numeric fallback ([test_session_reason_text.gd](../../tests/unit/test_session_reason_text.gd)
pins the fallback and that every endpoint and transport code renders plain text
through its own enum space), while the codec, queue, snapshot and handshake
enums have no `reason_text` helper. Codes carry no payload and there is no
legacy/structured
duality, both reviewed representation divergences. The behavioral families are
not re-pinned here: their refusals map to the codes already dispositioned by
`local-input-submission`, `caller-disconnect-request-paths`,
`replay-session-playback`, `state-checksum-surface`, `bounded-wire-admission`,
`protocol-construction-preflight`, `sync-check-distance-equality`,
`checksum-history-default-and-upper-bound`, `input-queue-default-and-minimum`,
`empty-and-invalid-history`, `last-host-silence-tail` and
`single-host-startup`. The compression reasons, `SerializationErrorKind`,
`SocketErrorKind`, the frame-arithmetic variants, the allocation helpers and
the hot-join-gated `PlayerCountMismatch` have no local carrier: input bytes
travel uncompressed raw (`input-wire-compression`), serialization is
game-owned, transport reports `SDK_FAILURE`/`PEER_FAILURE`, and 64-bit GDScript
integers need no overflow code because the `FRAME_MAX` fences refuse
`FRAME_RANGE` first. Recorded as `typed-failure-taxonomy`.

This slice is test-and-ledger only: no production file changes, and the pending
`fortress:src/**` decisions without an audit scope drop from 22 to 19.

## Scoped runtime utility surface audit

The pinned sources are
[`src/rng.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/rng.rs)
(SHA-256 `74e5e09fedb78de25987ea53ec37ec7f50abc648c7056048455e196f6cbd3685`),
[`src/network/wire_golden_v6.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/wire_golden_v6.rs)
(SHA-256 `7e1b97f26bfc25cd6293813ccbe936fbd6bad5dcdfdd17d1f667905961e324e9`),
[`src/network/socket_receive.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/socket_receive.rs)
(SHA-256 `7c1325d51c4e0afc1438a802ed4d897aec6b3ccc91d3e51574608abf46164895`),
[`src/network/buffer.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/buffer.rs)
(SHA-256 `55176647c3530c80251532a295b40f29ef769242e43c97e30c6f2b9876787d33`),
[`src/network/protocol/state.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/protocol/state.rs)
(SHA-256 `45b511e30788f2d21642af95eaf1ded724b694fbbe95ea28ebe8641066f2e960`),
[`src/network/compression.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/compression.rs)
(SHA-256 `393e0e763a3173f5c067e204aaf8384364b7050168b76d7ed1c286e9f8f8a45d`),
[`src/sessions/ready_transcripts.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/ready_transcripts.rs)
(SHA-256 `621aad3988619b5f86eac3cf59ad4127b79c362efc9d81e20067594b21c135a7`)
and
[`src/sessions/terminal_epoch.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/terminal_epoch.rs)
(SHA-256 `eb4ccced13218f1a81037ddb33d51351a33449523043d35c4df5445d57d88ef2`).

Pinned `rng.rs` defines the PCG32 XSH-RR generator, the
[`SeedableRng`/`Rng` helpers](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/rng.rs#L101-L292),
`RandomValue` conversions, the thread-local `random()` wrapper and
`timing_entropy_seed`. The addon carries no PCG32 or thread RNG: handshake
tokens are caller-supplied 16-byte values validated and collision-fenced by
[`handshake.gd`](../../addons/fortress_rollback/protocol/handshake.gd#L241-L255),
consumed by the reply path
([`handshake.gd`](../../addons/fortress_rollback/protocol/handshake.gd#L189-L230))
and already dispositioned by `handshake-request-id-representation`; game
simulation owns its PRNG state, and the deterministic sample contract is pinned
by the new [`rng`](../../tests/determinism/test_integer_encoding.gd) case with
known xorshift answers, save/load resume and 53-bit `[0, 1)` floats. The audit
fixed the sample's division by `2^62` (which returned values up to `2.0`) to the
upper-53-bit `2^53` form; thread-local timing entropy has no deterministic
GDScript counterpart. Recorded as `deterministic-rng-surface`.

Pinned `wire_golden_v6.rs` freezes exact bytes for all 23 protocol-v6 variants
and pins exact-byte decoding, including the disabled hot-join branch. The
GDScript codec deliberately uses its own FRGP v3 layout
([`protocol_codec.gd`](../../addons/fortress_rollback/protocol/protocol_codec.gd#L8-L10))
and refuses every pinned v6 packet; the archived
[`pinned_v6.json`](../../tests/fixtures/protocol/pinned_v6.json) carries the
source and content digests checked by
[`test_pinned_v6_fixture.py`](../../scripts/reference/test_pinned_v6_fixture.py#L61-L86)
(2/2 tests passed), and `bounded_wire_admission` plus `wire_layout` pin refusal,
local layout and endpoint atomicity. This complements
`codec.rs::bounded-wire-admission` and `messages.rs::handshake-wire-layout`.
Recorded as `pinned-v6-wire-fixtures`.

Pinned `socket_receive.rs` bounds raw datagram receive attempts at 256
(`src/lib.rs:306`), lazily sizes decoded batches, rejects malformed datagrams
while continuing to drain, and handles `WouldBlock`/`ConnectionReset` and other
socket errors. The port has no raw UDP socket; bounded receive service lives in
[`signalfish_relay.gd`](../../addons/fortress_rollback/transport/signalfish_relay.gd#L252-L306),
[`signalfish_webrtc.gd`](../../addons/fortress_rollback/transport/signalfish_webrtc.gd#L232-L319),
[`signalfish_fallback.gd`](../../addons/fortress_rollback/transport/signalfish_fallback.gd#L205-L355)
and the endpoint codec gate. The reviewed divergence is policy: malformed
inner packets latch `PEER_FAILURE` instead of being dropped and continuing.
Tests pin the bounded receive budget, retained backpressure head, attribution
and malformed-packet refusal. Recorded as `bounded-receive-poll`.

Pinned `socket_receive.rs` also maintains `SocketMetrics` counters and
rate-limits one Warning violation per reject family per poll through a resetting
bitmask and wire-reject classifier. The port has no `SocketMetrics`, violation
observer, raw socket adapter or reject-family classifier; its closest analog is
the integer `status().rejected` counter and specific refusal codes pinned by
`ingress` and `receive`. These Rust diagnostics stay excluded as
`receive-metrics-and-reject-throttling`.

Pinned `buffer.rs` rejects zero-sized socket buffers as `InvalidInput`, reserves
fallibly with `try_reserve_exact` (`OutOfMemory` on failure), zero-fills, and
warns with a fallback allocation when a reused send buffer is too small. The
port has no raw buffer allocator: nonzero bounded options are enforced in the
endpoint, handshake, relay, WebRTC and spectator option validators, and
capacity pressure is reported as `BACKPRESSURE`. The new `buffer_limits` case
pins the Relay and Direct option minima and zero-budget configuration refusal
(28 assertions); `construction_geometry` pins the endpoint option and retained
boundaries. Fallible allocation and warning fallback have no GDScript
counterpart, a reviewed divergence recorded as
`socket-buffer-allocation-invariants`.

Pinned `protocol/state.rs` defines the five-variant `ProtocolState` enum, exact
PascalCase `as_str` and `Display`, exhaustive equality/Debug/Display tests and
Kani variant/index proofs. The port has no enum or Display/index helper; status
travels as lowercase strings (`initializing`, `synchronizing`, `running`,
`terminated`, `unconfigured`), and `Disconnected`/`Shutdown` collapse into
immediate `terminated` as already dispositioned by `disconnect-goodbye-shutdown`.
Tests pin the status strings, timing and immediate terminal behavior. Recorded
as `protocol-state-variant-surface`.

Pinned `compression.rs` composes XOR-delta encoding with RLE, bounds decoded
frames at 4096, carries typed `CompressionError`/reason mapping and fallible
allocation, and pins round-trips, bombs, malformed streams and properties. The
port deliberately has no compression codec:
[`input_endpoint.gd`](../../addons/fortress_rollback/protocol/input_endpoint.gd#L432-L460),
[`protocol_codec.gd`](../../addons/fortress_rollback/protocol/protocol_codec.gd#L292-L319)
and
[`protocol_validation.gd`](../../addons/fortress_rollback/protocol/protocol_validation.gd#L72-L92)
send, frame and validate uncompressed fixed-width rows; `input_send_retransmission`
pins literal raw bytes and `INVALID_PACKET` for RLE-shaped bodies. This is the
same intentional raw-wire divergence recorded by
`rle.rs::input-wire-compression`; compression error variants stay absent with
`error.rs::typed-failure-taxonomy`. Recorded as `xor-delta-rle-compression`.

Pinned `ready_transcripts.rs` keeps Ready reports in `Provisional`/`Locked`
typestates, counts only an authority or matching locked digest, promotes only
matching cut/digest transcripts and proves those rules with Kani. The port
preserves the safety result through its barrier certificate: the proposer locks
a digest from retained frozen bytes and rejects any certificate with a different
cut/digest; a follower validates its own retained bytes before certifying;
READY requires a prior inventory answer, valid receipts/bound/coverage and a
matching witness. It has no provisional queue and fails closed on any
conflicting READY, including non-authority artifacts, whereas the pinned caller
discards non-authority conflicts. That stricter policy is the reviewed
intentional divergence; the listed cases pin digest/cut conflicts, unreported
windows, mismatched attestation and stale messages. Recorded as
`drop-ready-digest-admission`.

Pinned `terminal_epoch.rs` defines monotone terminal-attempt epochs, bounded
fallback adoption, canonical target-set/authority keys and a bounded
two-generation-per-target table that never evicts a live epoch. The port's
Godot-scoped drop wire has no `terminal_epoch` field; it derives the coordinator,
coordinator generation from the connection era, operation as the highest target
era plus one, target-set digest and roster digest locally, and refuses replayed
PREPARE/BACKFILL for closed identities through a bounded closed-operation
journal. The epoch table is absent because fixed membership never retries one
target set or takes over coordination; the divergence must be revisited if
#50/#38/#48 land. The new `operation_sequence_derivation` case pins the era,
coordinator and sequence formula (2,574 assertions); the identity/replay cases
pin foreign-field, future-prepare and closed-operation rejection. Recorded as
`drop-operation-identity-replay`.

This slice is test-and-ledger plus the guidance-sample fix: the new
`test_integer_encoding.gd::rng` and `test_signalfish_relay.gd::buffer_limits`
cases and the new `test_peer_drop_identity.gd::operation_sequence_derivation`
case run with 394, 28 and 2,574 assertions per fresh run at seed 1701 on both
Godot 4.3 and 4.7.2. The pending `fortress:src/**` decisions without an audit
scope drop from 19 to 11.

## Scoped test and runtime infrastructure audit

The remaining non-hot-join runtime and test infrastructure families were
reviewed against the pinned `25e8020d1a5fd40c4f16b37f97b5ec5329a8566d`
source tree. This audit slice changes only the parity ledger and this
inventory; no production behavior changed here (the separate fallback
freshness repair is recorded under #38). The scopes record the supported
behavior that survives in GDScript and the Rust/runtime mechanisms that have
no addon carrier:

- `src/metrics.rs` (1,689 lines) -> `pull-based-metrics-surface`: six-field
  `FortressSessionTypes.Statistics` plus endpoint gauges and diagnostics replace the
  Copy snapshot/JSON metric structs, histogram buckets, per-message-kind,
  socket and event-discard counters and hot-join metrics. Event overflow is a
  terminal `event_capacity_exceeded` cause rather than discard counting.
- `src/telemetry.rs` (4,105 lines) -> `diagnostic-event-and-violation-observer`:
  owned event dictionaries, bounded diagnostics, the fatal event slot and
  `FortressDiagnosticTrace` cover structured observability; tracing,
  violation-observer scopes, census artifacts, runtime invariant macros and
  session telemetry callbacks have no GDScript carrier.
- `src/network/chaos_socket.rs` (2,667 lines) ->
  `seeded-network-chaos-simulator`: deterministic fault injection is provided
  by the bounded fake transports, directed delivery fixtures and browser/SDK
  fault controls, never by a shipped socket wrapper.
- `src/network/udp_socket.rs` (666 lines) -> `std-udp-socket-adapter` and
  `src/network/tokio_socket.rs` (971 lines) ->
  `tokio-async-udp-socket-adapter`: the addon has no raw UDP or Tokio socket;
  WebRTC datachannels and SignalFish WebSockets enforce the corresponding
  nonzero buffer minima, bounded receive/send budgets and pressure outcomes.
- `src/prelude.rs` (110 lines) -> `rust-prelude-reexports` and
  `src/proof_vec.rs` (185 lines) -> `kani-inline-vector-container`: re-export
  assembly and the Kani-only inline vector have no runtime behavior; GDScript
  preloads/global classes and explicit bounded storage tests carry the public
  or proof obligations.
- `src/serialization_golden_bincode_2_0_1.rs` (262 lines) ->
  `bincode-historical-golden-fixtures`: the historical bincode literals stay a
  Rust-format provenance obligation; the port's versioned replay container,
  FRGP v3 wire goldens and deterministic checksum vectors pin its own bytes.
- `src/sessions/session_trait.rs` (146 lines) ->
  `unified-session-trait-defaults`: concrete GDScript driver/peer/spectator/
  replay facades replace the generic Rust trait; unsupported local-player
  operations return explicit `UNSUPPORTED` codes and share the ordered request
  engine.
- `src/sync.rs` (241 lines) -> `loom-and-parking-lot-sync-primitives`: the
  port is single-threaded and has no mutex, Arc, yield or loom scheduler;
  ownership is pinned by the existing state-cell/saved-state scopes and the
  single-owner session tests.

The `fortress:src/sessions/hot_join.rs` family was pending at that slice and is
recorded deferred with
[#50](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/50)
in the completed audit below; no hot-join behavior is claimed. Pending
`fortress:src/**` decisions without an audit scope dropped from 11 to 1 (only
`sessions/hot_join.rs`). Mapped existing
suites cover statistics, event overflow, diagnostic traces, fallback fault
injection, option geometry, bounded receive and replay/expert parity; the
reviewed decisions and source hashes are in
`docs/reference/parity-ledger.json`.

## Scoped verification, simulation and infrastructure audit

The remaining verification, simulation and test-infrastructure families were
reviewed against the pinned `25e8020d1a5fd40c4f16b37f97b5ec5329a8566d`
source tree. This slice records reviewed applicability for 25 families and
adds executable covering evidence for the frozen queue and multi-local delay
boundaries; it does not complete the whole B2 audit.

Formal and simulation assets:

- `tests/verification/determinism.rs`, `invariants.rs`, `metamorphic.rs` and
  `property.rs` (233, 1,389, 1,156 and 2,196 lines) are Rust test-only
  collections, invariant-checker, additive-game metamorphic and proptest
  suites. The local deterministic runner and independent handlers replace
  their harness mechanics; the port's queue, snapshot, rollback, replay and
  integer/checksum cases cover the surviving contracts. Deliberately,
  additive-game input commutativity is not claimed as a general interacting
  game property.
- `tests/simulation/trace_validation.rs` exports real P2PSession handshake
  events for TLC. Local `scripts/oracle/handshake_formal.py` projects actual
  Godot matching, mismatch and timeout transitions into the pinned
  `SyncHandshakeV1Trace`; `scripts/oracle/formal_controls.py` executes the
  four registered upstream controls.
- `tests/simulation/differential.rs`, `fleet.rs`,
  `tests/simulation/partition_sweep.rs`, and
  `tests/simulation/harness/{oracle,shrink}.rs` cover Rust simulation
  schedules, fleet seeds, partition verdicts, global oracle invariants and
  bounded shrinking. Local P2P/queue/rollback/drop-history/replay oracles,
  sustained 2-8-player meshes, partition and drop cases, and bounded
  `p2p_shrink.py`/`p2p_topology.py`/`p2p_artifact.py` launchers carry the
  supported fixed-membership obligations. Above-eight-peer rows, hot join,
  spectator failover and PCT/parity-set simulator schemas stay deferred or
  divergent with #48, #49 and #50.

Session, network, fuzz and benchmark assets:

- `tests/sessions/{input_delay,p2p,synctest,spectator,replay_recording,peer_drop}.rs`
  map to the existing Session/PeerSession/Spectator/Replay/drop unit cases and
  the queue, rollback, P2P, drop-history and replay oracle launchers. The
  slice adds a multi-local peer refusal assertion to
  `test_peer_session.gd::multiple_locals`; Rust generic typing, default
  timeout differences, sparse-save presets, raw UDP and
  explicit-removal/hot-join APIs are documented divergences or deferred with
  #47, #48 and #50.
- `tests/network/{deterministic_ping,in_process_chaos,resilience}.rs` map to
  endpoint quality/RTT cases, sustained meshes, stalled-gossip and driver
  observer controls, and the fixed P2P profile corpus. The raw-UDP
  multi-process, sparse-save and simulator-only chaos axes remain divergent.
- `fuzz/fuzz_targets/{fuzz_input_queue,fuzz_input_queue_direct,fuzz_message_parsing,fuzz_rle}.rs`
  are libFuzzer-only harnesses. Their externally observable obligations map
  to queue unit cases, protocol-codec malformed/truncated/hostile cases and
  local raw-wire/replay refusal cases; RLE and compression have no local
  codec by design.
- `benches/{compression,h16p_mesh}.rs` are Criterion-only cost probes for
  upstream compression and a 16-player mesh. They do not describe a supported
  addon workload; local costs are measured by the checked-in session
  benchmarks and the 2-8-player ownership witnesses.

The same slice extends the nightly `queue_formal.py` projection with a
`frozen-repeat` scenario and `QueueFreezeObservedTrace.tla`; session 803 added
an idempotent refreeze with refreeze-rollback and confirmed-read-value controls.
TLC consumes all eleven observed transitions (twelve distinct states); the
stale-value control is rejected at transition 8 and the refreeze-rollback and
confirmed-read-value controls at transition 7, while the original
`confirmed-overwrite` case still consumes four transitions (five states) and
rejects its control at transition 3. `queue_contract.py` and
`queue_trace.gd` validate per-kind record shapes and accept the bounded
`freeze_at` operation and `disconnected` read status; `docs/input-queue.md`
documents the projection's bounds (missing agreed cuts, production
correction-marker side effects beyond reset and hot-join reactivation stay
outside).

Only the 25 families named in this slice were reviewed in that slice. Session
803 reviews the remaining formal models, verification tooling, simulation
families, five libFuzzer targets and two network harness families below. Other
families in adjacent directories (`tests/sessions`, `tests/common`, remaining
fuzz metadata, benchmarks and browser fixtures) and the unsupported hot-join
family were still pending at that slice; the completed audit below resolves them.

## Scoped formal and simulation infrastructure audit

Session 803 reviewed the remaining 110 source families under `specs/tla`
(66), `scripts/verification` (17), `tests/simulation` (20), five remaining
libFuzzer targets and two `tests/network` harness families against the pinned
`25e8020d1a5fd40c4f16b37f97b5ec5329a8566d` tree. The ledger records a reviewed
applicability decision for every one of those families, including the 37 files
that carry no lexical markers (TLA modules, trace fixtures and JSON corpus
schedules). This clears the whole formal and simulation directory set; pending
unscoped families fall from 275 to 172 and pending decisions from 346 to 236.
No runtime behavior changed, and unsupported advanced features remain deferred
or intentionally divergent rather than claimed as ported.

Formal models and configurations (`specs/tla`):

- **Port-projected or controlled models.** `SyncHandshakeV1` (base safety and
  trace projection in `handshake_formal.py`, including matching, mismatch and
  timeout traces), `InputQueue` and `Rollback` already have bounded local
  projections in `handshake_formal.py`, `queue_formal.py` and
  `rollback_formal.py`; `formal_controls.py` executes the registered
  handler-disabled, basis-blind, immediate-minimum and provisional-count
  controls with positive companions. `SyncHandshakeV1Fair` and
  `SyncHandshakeV1Mismatch` remain deferred as full fair-liveness refinements,
  but their pinned configurations now execute: `SyncHandshakeV1Fair.cfg` is
  the handlers-disabled positive companion and `formal_controls.py` verifies
  `SyncHandshakeV1Mismatch.cfg` against `SyncHandshakeV1.tla` over a non-empty
  complete graph (session 808 below). Session 809 below also verifies the
  pinned `TimeSync.cfg`, `InputQueue.cfg` and `Rollback.cfg` positive models
  directly; those executions do not replace their narrower runtime projections
  or resolve the fair-liveness, signed-truncation or unsupported-command
  limits. The trace-contract README is excluded documentation.
  `SpectatorSession.tla` and `.cfg` run through
  `spectator_model.py`/`spectator_launch.py` with an unsafe advance mutant. The
  session-803 queue projection adds the idempotent refreeze row and
  refreeze-rollback and confirmed-read-value controls described above;
  `frozen-repeat` consumes 11 transitions (12 states) and rejects stale-value,
  refreeze-rollback and confirmed-value reads at transitions 8 and 7 on both
  pins.
- **Intentional divergences with runtime evidence.** `ChecksumBasis` (three
  files; the Godot FRGP v3 report has no basis-token carrier) and
  `ChecksumExchange` map to the bounded eager tracker and terminal
  invalid/future/conflict/capacity cases in `test_peer_lifecycle.gd` and
  `test_input_endpoint.gd`; `formal_controls.py` still runs the pinned
  basis-blind control. `CoordinatedPeerDrop`/`CoordinatedReadyDigest` map to
  the stricter all-survivor certified barrier, conflict refusal and
  receipt-raised cut cases in `test_peer_drop_{barrier,history,survivors,commit,identity}.gd`;
  `CoordinatorSplitView` maps to split/roster refusal cases; `FreezeConvergence`
  maps to pre-freeze certified-cut and `test_input_queue.gd::frozen_delay`/
  `::released_freeze_cut`; `PeerDrop` maps to the Halt/CONTINUE policy cases
  in `test_peer_drop.gd`. `DoubleFailureRelay` (23 files) maps its N>=4 relay
  floor residual to local fixed-membership refusal of floor kinds
  (`test_input_endpoint.gd::floor_round_admission`, `test_protocol_codec.gd`).
- **Deferred or source-only advanced models.** `CoordinatorFailover`/
  `CoordinatorFailoverCompeting` (automatic coordinator takeover is excluded
  by `docs/supported.md` and #48; Godot fails closed on missing quorum),
  `NPeerReactivation`/`NPeerServeFreezeConvergence` (7 files: hot join #50),
  `SpectatorFailover`/`SpectatorReactivationEpoch` (6 files: multi-host
  failover #49) stay `deferred` for a full refinement. The fair handshake
  companion wrapper modules (`SyncHandshakeV1Fair`, `SyncHandshakeV1Mismatch`)
  also stay `deferred` for a full fair-liveness refinement, but their registered
  configurations and bounded runtime witness are recorded in session 808
  below; the remaining obligations are explicit limits rather than passing port
  gates.
  `specs/tla/README.md` and the trace-contract README are documentation-only
  and excluded; per-model decisions remain in the ledger.

Verification tooling (`scripts/verification`):

- `check-kani-coverage.{py,sh}` and `check-kani-violation-cost.sh` are Rust
  proof-maintenance scans with no local proof-tier carrier and are excluded.
  The rejected Lean varint pilot (9 files, outside CI) is likewise not
  applicable because no Lean, Hax/Aeneas or varint runtime ships.
- `verify-tla.sh`, `verify-kani.sh`, `verify-all.sh` and `model-impact.py` are
  recorded as intentional tooling divergences: the port runs its reviewed
  bounded subset through `formal_controls.py`, `handshake_formal.py` and the
  projection launchers, and uses its own inventory/coverage ledger.
  `verify-sync-handshake-traces.py` is executed in its default-manifest mode by
  `handshake_formal.py::run_source_trace_contract` under `handshake_launch.py`:
  it runs the four source fixtures and four ephemeral pinned runtime traces
  through the verified TLC jar, requires the eight exact verdicts and unchanged
  upstream tree, and binds the transcript and fixture digests in the formal
  receipt (session 806 below). The checker remains development-only tooling.

Simulation corpus and infrastructure (`tests/simulation`):

- Six families already carrying reviewed scopes (`differential.rs`, `fleet.rs`,
  `partition_sweep.rs`, `harness/oracle.rs`, `harness/shrink.rs`,
  `trace_validation.rs`) now have finalized parent decisions. Their scopes keep
  the fixed 2-8 roster mappings to `test_peer_sustained_mesh.gd::peers_2..8`,
  the queue/rollback/drop-history oracles and the handshake projections, while
  above-eight fleets, PCT/parity-set schemas, hot join and spectator failover
  remain explicit limits.
- Fourteen newly reviewed families cover the remaining simulator harness,
  failure artifacts, component classifier, schedule schema, premise census,
  cost/pacing sweeps and four checked-in fixtures. The JSON corpora and D14
  known-failure fixture map their supported obligations to local sustained
  mesh, stalled-gossip, drop-history, delay-change, wrap-flood and endpoint
  cases; they are source simulation schedules with their own schema, not
  imported replay files. Concrete uncovered axes recorded at that slice were
  mixed reliable-delay/unreliable-loss link classes in one mesh, repeated
  `PeerStall`/16,384-step endurance, exact D14 five-player replay, same-step
  two-target graceful removal and Rust-only SimNet bandwidth/fragmentation/
  sparse-save models. Bounded local analogues for D14 recording/replay
  (five- and eight-player lossy graceful-drop recording/replay), same-step
  two-target removal, the default 128-entry pending-output boundary, mixed
  reliable/unreliable link classes and a 2048-frame bounded soak were added in
  sessions 804, 806 and 808; the exact Rust D14 fixtures, 16,384-step
  `PeerStall` endurance, SimNet axes and 4,000,000-frame live-heap soak stay
  explicit limits. `sometimes_state.rs` is
  test-artifact-only (not applicable); `baseline_sweep.rs`/`sweep-v3.json`/
  `pacing_cliff.rs` are Rust cost experiments with separate Godot benchmarks,
  not shared thresholds.

Additional test infrastructure reviewed in this slice:

- `fuzz/fuzz_targets/{fuzz_replay_decode,fuzz_protocol_input_packet,fuzz_session_config,fuzz_sync_layer_direct,fuzz_compression}.rs`
  are libFuzzer-only wrappers with no addon carrier; each maps its no-crash,
  bounded-decode, typed-rejection and round-trip obligations to local
  deterministic replay, protocol, configuration, snapshot and raw-wire cases.
- `tests/network/multi_process.rs` is the raw-UDP child-process peer harness;
  supported fixed-roster fault and handshake behavior maps to the deterministic
  P2P oracle profiles and sustained-mesh cases. Session 806 adds the bounded
  `test_peer_session.gd::bounded_soak` analogue (2048 frames, 16 full 128-row
  wraps, periodic silence/fault recovery and high-water checks), but the
  4,000,000-frame/virtual-hour live-heap soak and ignored hot-join target remain
  deferred with #24/#43 and release-tier R3.

The session also corrected `docs/oracle-p2p.md`'s stale statement that Godot
accepted overlapping flights past a missing reference. `input_endpoint.gd`
implements the pinned missing-reference gate and
`test_input_endpoint.gd::reference_skip` pins it (also recorded in
`docs/protocol.md`); the rapid delay-change schedule now explains its ordering
as a schedule choice rather than a behavior exclusion. The seeded replay
mutation assertions added to `test_replay.gd::rejects_malformed_files` (512
deterministic mutations, typed result and canonical round-trip when accepted)
map the upstream `fuzz_replay_decode` no-panic/round-trip obligation.

## Regression corpus applicability

The [saved input gap regressions](../input-exchange.md#saved-input-gap-regressions)
map both post-start protocol seeds to one production case. Together with the
repeat-last seed, these are the archived queue and input-protocol corpora with
port mappings. The Rust codec seed preserves the historical shrinking
diagnostic for a v3 `DropBackfill` body. The current encoded-length property
and its generator use the current wire version. Godot keeps its own packet
encoding and bit-exact fixtures. [Codec seed review](pin-reviews/fortress-v6-evidence.md#decision-123),
[encoded-length property](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/codec.rs#L3388-L3404).

The RLE and RNG files preserve seeds and shrunk inputs. Several current
properties share their input shape. The ledger defers attribution to a
specific property until its history is established. The Rust RLE round-trip,
exact length and bounded expansion obligations stay distinct from Godot's raw
packet and replay bounds. The RNG seed preserves a Rust input whose unsigned
value exceeds the signed 64-bit range. Game RNG state remains owned by the
simulation. [RLE properties](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/rle.rs#L1501-L1610),
[RNG properties](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/rng.rs#L1025-L1254).

## Formal and allocation applicability

The upstream manifest distinguishes Rust code-linked checks, model-only
proofs, reachability witnesses and tautologies. The ledger preserves those
limits. The TLA+ launcher also distinguishes positive model checks, bounded
trace checks and specific expected counterexamples. [Verification manifest](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/docs/specs/verification-manifest.toml),
[TLA+ job registry](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/scripts/verification/verify-tla.sh#L65-L116).

| Assets | Reusable contract and remaining qualification |
| --- | --- |
| `SyncHandshakeV1` configs and traces | The [Godot bounded projection](../oracle-handshake.md#bounded-model-projection) covers matching, sticky mismatch and timeout transitions plus duplicate-reply and event-counter reject controls. The [fair-delivery runtime witness](../oracle-handshake.md#fair-delivery-runtime-witness) pins bounded retry/loss completion and sticky oriented mismatch. `formal_controls.py` executes the handler-disabled, basis-blind, immediate-minimum and provisional-count controls with positive companions and verifies `SyncHandshakeV1Mismatch.cfg` over 4,320 distinct states (8,508 generated, zero queued). A fair-liveness refinement of the Godot implementation, transport fairness and release coverage remain deferred. |
| `InputQueue`, `Rollback` | The [oracle](../oracle.md) projects shipped queue and rollback state into the pinned models, including the bounded retained-cut freeze repeat, idempotent refreeze and stale-value/refreeze/confirmed-value controls (`queue_formal.py`). `formal_controls.py` also runs the pinned `InputQueue.cfg`/`InputQueue.tla` model directly (1,067,942 generated, 56,540 distinct, zero queued) and `Rollback.cfg`/`Rollback.tla` model (29,226,602 generated, 1,796,835 distinct, zero queued), both exit 0 with reviewed digests, own directories/metadirs and fail-closed outcomes (session 809 below). Direct bounded model checks do not add runtime projection coverage: request ownership, freeze cuts missing from the ring, production correction-marker side effects, unsupported commands and other conditions outside those projections still need their own matches. |
| `TimeSync` config and model | The [pacing audit](#scoped-pacing-and-network-statistics-audit) records the pinned TimeSync bounds (`WINDOW_SIZE=2`, `MAX_FRAME=3`, `MAX_ADVANTAGE=1`, two isolated peers) and the signed-truncation divergence. `formal_controls.py` now verifies `TimeSync.cfg` against `TimeSync.tla` directly (7,978,177 generated, 104,976 distinct, zero queued, exit 0) with reviewed digests, its own directory/metadir and fail-closed outcomes (session 809 below). Convergence remains disabled; TLC floors negative division while Rust and Godot truncate toward zero, so the source model is not an exact signed runtime projection and the family stays deferred. |
| `Concurrency` and the Loom crate | Rust `GameStateCell`, `SavedStates` and telemetry run under the Rust lock and thread scheduler. Godot's contract relies on single-owner request processing, coherent saved bytes and metadata, exact frame tags on ring reuse and owned diagnostics across drains. [Session ADR](../contracts.md), [Loom suites](https://github.com/wallstop/fortress-rollback/tree/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/loom-tests/tests). |
| Solver verification and Kani | Solver classifications are part of source provenance. The Z3 runner uses handwritten relations and witnesses with no code-linked entries at this pin. Kani invokes bounded Rust harnesses, including frame arithmetic, index safety, protocol event transitions and decode bounds. Those outcomes require port-specific proofs or executable cases for supported paths. [Z3 classifications](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/docs/specs/verification-manifest.toml#L174-L251), [Kani entry points](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/scripts/verification/verify-kani.sh). |
| Allocator integration contract | The warmed Rust suite checks both allocation operations and bytes with sensitivity controls. It distinguishes 2/4-player inline cases from the 16-player input spill and caps network send/receive and spectator paths independently. Godot must demonstrate its own bounded steady memory and costs in the applicable configurations. [Rust checks](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/tests/allocation_contract.rs#L615-L867), [R3](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/24). |

Four registered TLA+ controls are preserved with their named expected
outcomes. `scripts/oracle/formal_controls.py` executes every row and requires
that exact counterexample, with a positive companion on the same module
proving the state graph is still exhaustible. A control that stops failing is a
gate error, not a pass. The launcher also verifies four registered positive
models: `SyncHandshakeV1Mismatch.cfg` against `SyncHandshakeV1.tla`,
`TimeSync.cfg` against `TimeSync.tla`, `InputQueue.cfg` against
`InputQueue.tla`, and `Rollback.cfg` against `Rollback.tla`. Each positive model
runs with the pinned TLC jar in its own output directory and metadir, binds its
config and module to reviewed digests in `docs/reference/parity-ledger.json`,
and must exit 0 with a clean completion, no column-zero `Error:` line, zero
queued states and a non-empty distinct state count; parse, tool, timeout,
nonzero-exit, violation, unclassified-error and zero-state outcomes fail closed.
Negative controls also reject any column-zero `Error:` line beyond the named
violation and TLC's counterexample banner. The receipt records each model's
`verified` verdict, exit code, distinct state count and config, module and
transcript digests under `positive_models`.
[Controls gate](../oracle.md#registered-upstream-controls).

| Archived configuration | Expected counterexample |
| --- | --- |
| `SyncHandshakeV1_HandlersDisabled.cfg` | `EventuallyBothSynced` fails with fair delivery and disabled handlers. |
| `ChecksumBasis_BasisBlind.cfg` | `NoPermanentFalseNegative` fails when basis-blind folding hides comparable divergent checksums. |
| `CoordinatedPeerDrop_ImmediateMin.cfg` | `ConfirmedHistoryImmutable` fails when a minimum receipt is used as the cut. |
| `CoordinatedReadyDigest_ProvisionalCounts.cfg` | `LockedDigestAuthorized` fails when the first provisional Ready can lock the digest. |

The handshake trace directory carries three valid scenarios and a deliberately
invalid duplicate-reply decrement. The successful scenarios remain scoped
transition evidence. The invalid trace must fail at its duplicate reply.
[Trace manifest](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/specs/tla/traces/sync-handshake-v1/README.md),
[Godot comparison](../oracle-handshake.md#bounded-model-projection).

## Completed source applicability audit

Session 804 reviewed the remaining 172 unscoped families and finalized all 64
pending scoped parents against the pinned
`25e8020d1a5fd40c4f16b37f97b5ec5329a8566d` tree. Every one of the 401 discovered
source families now carries a reviewed applicability decision in
`docs/reference/parity-ledger.json`; no decision remains `pending`. The 236
added or finalized decisions comprise 11 covered/supported families, 110
additional intentional divergences (200 total), 112 additional exclusions
(133 total) and 3 additional deferred families (55 total). The 55 deferred
families name their owning issues (#20, #24, #25, #27, #30, #31, #33, #34, #42,
#48, #49, #50) and still block release coverage certification, so
`semantic_audit_complete` stays false. Session 806 later reclassified the six
handshake trace-contract families as intentional divergences. Session 809
resolved four archived negative-control configurations as intentional
divergences, leaving 45 deferred families.

- Documentation and policy (`docs/`, `wiki/`, `README.md`, `CHANGELOG.md`):
  39 families reviewed. `docs/getting-started.md`, `wiki/Getting-Started.md`,
  `docs/replay.md` and `wiki/Replay.md` map to existing driver/replay cases;
  26 documents record intentional divergences (including telemetry, migration,
  architecture, determinism and threat-model prose); 9 navigation or
  Rust-tooling documents are excluded. Historical pin reviews classify their
  reviewed socket-metrics hunks; the full-file `docs/telemetry.md` and
  `wiki/Telemetry.md` decisions are intentional divergences with local
  diagnostic/statistics carriers.
- Upstream guidance (`.agents/skills`): 54 families reviewed. 50 general
  Rust/workflow guides are excluded against local `.llm` skills; 4 behavioral
  guides (defensive programming, determinism, rollback and zero-copy) are
  intentional divergences mapped to local carriers and test cases.
- Test infrastructure (`tests/common`, `tests/sessions`, `tests/godot-emscripten`,
  `tests/replay-fixture`, `tests/wasm-browser-smoke`, `tests/network-peer`,
  top-level test harnesses, hooks and hook tests): 55 families reviewed.
  23 runtime-harness families map as intentional divergences; 30 Rust-only or
  build-tooling families are excluded; `tests/common/bus_socket.rs` and
  `tests/sessions/hot_join.rs` stay deferred with #50. The emscripten probe's
  Godot 4.7.1/Emscripten 4.0.20 pins are recorded as outside the local
  4.3/4.7.2 pin set; no browser or hot-join claim is added.
- Examples, benchmarks, manifests and metadata (including `docker/README.md`
  and `.devcontainer/README.md`): 24 families reviewed.
  `examples/request_handling.rs` and `examples/sync_test.rs` map to local
  driver, session, snapshot and rollback cases; 9 are intentional divergences
  (including `benches/input_queue.rs`, which benchmarks `Frame`, not
  `InputQueue`, and the 16-player benchmark row outside the supported roster);
  12 are excluded tooling/config files; `src/sessions/hot_join.rs` is deferred
  with #50.
- Scoped parents: 64 previously pending scoped families now carry finalized
  parent decisions consistent with their reviewed scopes (5 covered/supported,
  11 excluded, 48 divergent).

Concrete verification added in this slice:

- `tests/unit/test_input_endpoint.gd::pending_output_boundary` (313 assertions)
  and `tests/unit/test_peer_session.gd::pending_output_boundary` (788
  assertions) pin the exact default 128-entry pending-output boundary: 128
  accepted entries, atomic 129th `BACKPRESSURE`/`NETWORK_BACKPRESSURE`, exact-fill
  `submit_frames`/`can_submit_frames` admission, ACK prefix release and
  same-byte retry, and real withheld-link recovery. A `>=` to `>` single-submit
  mutant failed 15 endpoint and 7 peer-session assertions; a `>` to `>=`
  exact-fill batch mutant fails the added batch assertions.
- `tests/unit/test_peer_drop_simultaneous.gd::same_step_multi_drop_majority`
  (1,138 assertions) exercises four peers with asymmetric blocked links 2->1
  and 3->0, both targets leaving in one service turn, certified cuts/COMMITs
  for both slots, post-drop confirmed frames and independent original-history
  comparison. The production fix in
  `addons/fortress_rollback/core/peer_drop_barrier.gd` rebuilds a same-turn
  barrier roster when a jointly departing target is observed, discards
  pre-digest answers sent under the old roster, and recomputes coordinator,
  generation and role. Without the roster rebuild the new case reproduced 57
  assertion failures and two `participant_lost` terminations; without discarding
  stale answers `same_step_stale_answer_race` failed 21 assertions; without
  coordinator takeover `same_step_lower_targets` failed 14 assertions; a
  pre-digest `REPORT/COMMITTED` surviving the rebuild failed 7 assertions in
  `same_step_pre_digest_commit_ack` because the stale acknowledgement suppressed
  COMMIT retries. All 24 drop suites, all `test_peer*.gd` suites and 105 changed
  unit suites passed on 4.7.2.
- `tests/unit/test_peer_drop_replay.gd::five_player_lossy_graceful_drop`
  (4,321 assertions) adds a bounded five-peer, 20-frame seeded lossy/reordered
  graceful-drop recording/replay case with donor backfill, repeated certified
  cut, byte round-trip, callback and expert playback, and rewrite controls
  (137 failures from a cut-row replay mutant). `docs/oracle-replay.md` records
  the witness and `scripts/reference/ownership_probes.py` includes its case.
- `tests/unit/test_peer_session.gd::max_width_record_replay` (379 assertions)
  runs a real two-peer 65536-byte input session with a 131200-byte packet cap,
  input delay 1, an 8-frame prediction window and bounded 16 MiB queue/storage
  limits. It verifies handshake/config agreement, withheld and reordered actual
  inputs that force a real rollback, every confirmed frame against an
  independent original-input reference, terminal capture, byte-identical v6
  re-encode and callback/expert playback canonical state equality. A
  `MAX_INPUT_WIDTH` 65535 mutant failed config validation/configure assertions;
  a production replay row mutation failed 60 named input-preservation assertions
  per run. This pins the width-65536 P2P recording/replay boundary for #34/#45
  on the deterministic Linux fixture.

Limits: the exact Rust D14 fixture, exact 16,384-step/PeerStall schedule,
SimNet trace-hash parity, automatic coordinator failover, hot join,
browser/mobile packaging and the 4,000,000-frame live-heap soak remain
explicit deferred or divergent limits owned by their issues; no release
coverage certification is claimed. The bounded soak, mixed-transport mesh and
maximum-width cases are local fixtures; browser/native build replay comparison
and 2-8-peer scale/long-run qualification stay open under #34/#45.

## Session 806 verification evidence

Session 806 closes four recorded verification gaps without changing production
runtime behavior:

- **Upstream handshake trace-contract manifest.** `handshake_formal.py::run_source_trace_contract`
  invokes the pinned `scripts/verification/verify-sync-handshake-traces.py` in
  default-manifest mode with the verified TLC jar and pinned Rust producer.
  It first builds the exact locked upstream test target from the pinned
  upstream working directory through `owned_process.run_split` (`cargo test
  --test simulation --features trace-validation --no-run --locked`, output in
  `source-trace-build.log`), then runs the checker from the same directory
  through the same owned runner with the requested offline or online Cargo
  environment after resolving relative upstream and jar paths before the cwd
  change; timeout terminates Cargo/TLC descendants. It requires exit 0, empty stderr, exactly eight bound verdicts
  and unchanged upstream-tree bytes, then records checker, fixture, model,
  checker/build transcript and tree digests under `formal.source_trace_contract`. On both pinned engines the
  source verdicts are `matching` 18, `mismatch` 4, `timeout` 4 and
  `duplicate-reply-decrement` rejected 18 rows; the ephemeral runtime verdicts
  are `runtime-matching` 17, `runtime-mismatch` 7, `runtime-timeout` 6 and
  `runtime-duplicate-reply-decrement` rejected 17 rows.
  `test_handshake_trace_contract.py` pins 10 focused parser/invocation/pre-build/
  tree-mutation test methods. Fair-liveness refinement of the port and
  whole-protocol refinement remain deferred or divergent; session 808 below
  executes the positive mismatch model and bounded runtime witness without
  claiming that refinement.
- **Bounded long-run soak.** `test_peer_session.gd::bounded_soak` runs a real
  two-peer encoded mesh for 2048 fixed-time frames (16 full 128-row queue
  wraps), crosses four 32-tick silence windows with bounded recovery, applies
  deterministic mild loss/duplication/reordering, and checks canonical state
  against independent original-input reference history at every 512-frame
  checkpoint plus a dedicated counter pinning all 24 retained confirmed-row
  rechecks. Pre-drain high-water assertions cover pending output, endpoint
  receive history, local/remote checksum maps (with observed remote reports),
  during-gameplay snapshot slot counts and payload sizes, callback plans,
  event/transition/outbox storage (with a nonzero pre-drain outbox peak) and
  in-flight transport; a bounded pressure phase uses distinguishable entries to
  reach configured outbox, transition and lifecycle-event caps and checks exact
  queued-entry preservation on refusal or fatal overflow behavior. It passes
  525 assertions per repetition on Godot
  4.3 and 4.7.2; targeted checksum-cap, received-cap and confirmed-ring mutants
  fail named assertions. The exact 4,000,000-frame/live-heap and hot-join soak
  remains deferred with #24/#43 and #13.
- **Arbitrary-byte codec corpus.** `test_protocol_codec.gd::arbitrary_bytes`
  uses a fixed seed to generate 400+ arbitrary raw, header-shaped, length-edge
  and INPUT-shaped packets under bounded limits. Every decode returns a typed
  code, accepted messages re-encode byte-identically, rejected packets own no
  payload and change no caller bytes, and real `FortressInputEndpoint` samples
  fail atomically for malformed bytes (including separately selected
  supported-version malformed INPUT envelopes) and codec-valid INPUT envelopes
  with wrong slots, wrong connection, unsupported status or conflicting
  history, without invoking the registered input sink beyond the one admitted
  frame; explicit supported-version/supported-kind/zero-flags envelopes
  exercise every malformed declared-length mode. It passes 3,637 assertions
  per repetition on both pins; a packet-cap `+1` mutant fails the named
  `LIMIT_EXCEEDED` reachability check. The Rust libFuzzer wrapper remains
  tooling-only.
- **Mixed transport mesh.** `test_peer_lifecycle.gd::mixed_transport_mesh`
  runs a four-peer seeded mesh with distinct directed reliable-delay and
  unreliable-loss links, a changing input sampler, Hold/Block/Heal events and
  production retries. It observes real retransmit-delay, loss, duplication,
  reordering, hold and block traffic, records frames withheld on each faulted
  link and requires delivery from that link after release to schedule the
  affected receiver's rollback to a withheld frame, executes real
  rollbacks/resimulations, preserves reliable-link ordering and compares
  checkpoint/final canonical state with an independent
  original-input reference. All remote endpoints are checked for queue/history
  bounds, retained recent frames and old-frame eviction. It passes 13,437
  assertions per repetition on both pins; an endpoint received-history trim
  `+64` mutant fails nine bounds assertions. Exact upstream corpus schedules
  and trace hashes remain unclaimed.

## Session 808 formal evidence

Session 808 adds execution evidence without changing production runtime
behavior:

- **Positive fair-delivery mismatch model.** `scripts/oracle/formal_controls.py`
  now also runs pinned `specs/tla/SyncHandshakeV1Mismatch.cfg` against
  `specs/tla/SyncHandshakeV1.tla` with the verified TLC jar in its own output
  and metadir directory. It completed cleanly with exit 0, 8,508 states
  generated, 4,320 distinct states and zero queued states. The receipt's
  `positive_models` row records the `verified` verdict, exit code, distinct
  state count and config, module and transcript digests. The reviewed parity
  ledger digests cover the new config and module, and mutated, missing,
  parse, tool, timeout, violation and zero-state outcomes fail closed before or
  without a passing result. The four registered negative controls and their
  positive companions keep their behavior.
- **Fair-delivery runtime witness.** `test_peer_session.gd::handshake_fair_delivery`
  drives two real encoded Godot peers with fixed injected time and a bounded
  deterministic transport that drops, duplicates, reorders and retries traffic.
  Matching peers reach `running` within the tick and retry bounds. Mismatched
  fps 60/61 peers never reach `running`; each publishes one oriented
  `incompatible` event, retains sanitized failure diagnostics, and keeps
  refusing late packets and polls after termination. The case passed 216
  assertions per repetition in two runs on Godot 4.3 and 4.7.2 at seed 1701.
  `scripts/reference/ownership_probes.py` includes the case in suite inventory.

Remaining limits: `SyncHandshakeV1Fair` and `SyncHandshakeV1Mismatch` stay
`deferred` for a fair-liveness refinement of the Godot implementation; the
runtime witness covers one bounded deterministic schedule and does not claim
arbitrary transport fairness, whole-protocol safety or release coverage.
Issue #20 and #13 remain open and no coverage receipt is claimed here.

## Session 808 verification evidence

Session 808 closes three recorded local test-evidence gaps without production
code changes or a production defect: the local checksum-disabled receive
counterpart, the local deterministic quality poll cadence, and the direct
interval-zero tracker API. Both pinned editors pass the focused suites at seed
1701 (two fresh processes per invocation, two repetitions each). This
checksum/quality slice is test-only plus ownership case declarations; it changes
no deferred decision, applicability status, ledger port-test mapping or release
coverage claim (#13, #34 and #48 stay open for the recorded limits).

- **Checksum-disabled receive stays inert.**
  `test_peer_checksum_repair.gd::disabled_tracker_is_inert` passes 13
  assertions per repeat: interval-0 `configure` yields empty bounded status
  maps, `receive` returns `OK` without storage for valid, conflicting,
  frame-zero, wrong-width and far-future reports, `scheduled` returns `{}`
  without failure and `compare` returns `OK`.
  `test_peer_lifecycle.gd::disabled_checksums` passes 636 assertions per repeat
  across real encoded 2-peer `checksums_enabled = false` and 3-peer
  `desync_interval = 0` meshes: after warmup gameplay, a valid authenticated
  `CHECKSUM_REPORT` constructed through the sender endpoint and delivered to a
  running target leaves lifecycle, reason, current/confirmed/pending/failure
  fields, tracker status, canonical game bytes and callback-request counts
  unchanged, publishes no event or transition, emits no `CHECKSUM_REPORT`
  during warmup/poll/step, detects no desync and does not regress confirmation.
  The pinned `DesyncDetection::Off` warning branch at `mod.rs:3423-3427`
  remains source-observed upstream.
- **Quality poll cadence.** `test_endpoint_lifecycle.gd::quality_cadence`
  passes 124 assertions per repeat: three steady-state intervals with strict
  equality silence and +1 us sends, send-refreshed quality/send timers moving
  the next due edge, floored millisecond tokens with zero high half, upper and
  lower advantage clamps with raw status retained, independent keepalive
  equality/+1 us cadence, due-quality suppression of an overdue keepalive and
  later keepalive resumption, rejection of quality intervals 0/-1/999 and
  acceptance of 1000, and no lifecycle controls from disabled or synchronizing
  endpoints. The pinned `send_quality_report` poll cadence remains
  source-observed upstream.
- **Mutation evidence and verification.** Four targeted production mutants
  failed named assertions before restore: `endpoint_lifecycle.gd` strict `>`
  to `>=` (18 failures), quality-timer refresh removal (15),
  `peer_checksums.gd` disabled receive returning `PROTOCOL_FAILED` (5 direct +
  37 mesh), and removing the scheduled interval-0 guard (2 direct). Files were
  restored clean and the focused suites rerun green on both pins.

```sh
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.3/Godot_v4.3-stable_linux.arm64 \
  --suite res://tests/unit/test_peer_lifecycle.gd --suite res://tests/unit/test_endpoint_lifecycle.gd \
  --suite res://tests/unit/test_peer_checksum_repair.gd --seed 1701 --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.7.2/Godot_v4.7.2-stable_linux.arm64 \
  --suite res://tests/unit/test_peer_lifecycle.gd --suite res://tests/unit/test_endpoint_lifecycle.gd \
  --suite res://tests/unit/test_peer_checksum_repair.gd --seed 1701 --jobs 1
```

## Session 808 snapshot and replay evidence

Session 808 adds deterministic local evidence for snapshot metadata queries and
an eight-player drop recording/replay analogue without changing production
behavior:

- `tests/unit/test_snapshot_history.gd::metadata_queries` (181 assertions per
  repetition) pins `has_snapshot`, `inspect`, `generation_for` and
  `retained_checksums` across unconfigured, empty, out-of-range, unwritten,
  overwritten, active-view, checksum-disabled and reconfigured states. It
  verifies frame-sorted checksum metadata after ring wrap, owned 16-byte copy
  isolation, monotonic generations and caller-mutation non-aliasing. A
  production mutant removing the `checksum.size() == 16` filter in
  `snapshot_history.gd::retained_checksums` failed the named assertion
  `checksum-free history omits disabled checksum entries` in all four runs on
  Godot 4.7.2; restore was clean.
- `tests/unit/test_peer_drop_replay.gd::eight_player_lossy_graceful_drop`
  (23,915 assertions per repetition) extends the five-player lossy
  graceful-drop fixture to the maximum supported eight-player roster: seed
  91008008, 16 frames, 516-byte inputs, 7% loss and 19% reordering. Target peer
  seven departs gracefully after frame nine; the initiator misses its final
  input and receives donor backfill while all seven survivors certify cut nine,
  repeat the frozen cut input through frame fifteen, capture boundary sixteen
  without new local input, round-trip decoded v6 recordings byte-identically
  and match independent canonical state and statuses in callback and expert
  playback. Pre-cut byte and disconnected-status rewrite controls fail at
  boundaries nine and eleven. The shared parameterization keeps the
  five-player case at 4,321 assertions and its original 20-frame canonical
  state. A deliberate test-control mutation (expecting seven recorded player
  slots instead of eight) failed the named assertion
  `the recording keeps every roster player slot` in every run; restore was
  clean. Both new cases are registered in
  `scripts/reference/ownership_probes.py` and pass in the focused two-suite
  command on Godot 4.3 and 4.7.2.

Limits: the exact Rust D14 fixture and frame-327 trace, exact
16,384-step/PeerStall schedule, 4,000,000-frame/live-heap soak, SimNet
trace-hash parity, automatic coordinator failover, hot join, browser/mobile
packaging, native/browser replay comparison and release coverage certification
remain explicit deferred or divergent limits owned by their issues
(#13/#24/#27/#34/#45); `semantic_audit_complete` stays false.

## Session 809 formal evidence

Session 809 extends executed pinned TLA+ positive-model evidence without
changing production runtime behavior:

- **Four direct positive model checks.** `scripts/oracle/formal_controls.py`
  keeps the four registered negative controls unchanged and keeps
  `SyncHandshakeV1Mismatch.cfg` registered. It adds direct positive models for
  `TimeSync.cfg`/`TimeSync.tla`, `InputQueue.cfg`/`InputQueue.tla` and
  `Rollback.cfg`/`Rollback.tla`. Every positive model runs with the verified TLC
  jar in its own output directory and metadir, binds reviewed config and module
  digests from `docs/reference/parity-ledger.json`, and requires exit 0, clean
  completion, no violations, zero queued states and a non-empty distinct state
  count. Missing or mutated config or module inputs refuse before TLC starts;
  parse, tool, timeout, nonzero-exit, violation and zero-state outcomes fail
  closed for every model. The offline gate exited 0 with 4 registered
  counterexamples reproduced and 4 positive models verified.

| Positive model | Bounds and checks | TLC result |
| --- | --- | --- |
| `SyncHandshakeV1Mismatch.cfg` (`SyncHandshakeV1.tla`) | Fair delivery, two peers, mismatching config, max network 2. | Exit 0; 8,508 generated, 4,320 distinct, zero queued. |
| `TimeSync.cfg` (`TimeSync.tla`) | Two isolated peer windows, window 2, max frame 3, advantage -1 to 1; convergence property disabled. | Exit 0; 7,978,177 generated, 104,976 distinct, zero queued. |
| `InputQueue.cfg` (`InputQueue.tla`) | Queue length 3, max frame 4; `SafetyInvariant`. | Exit 0; 1,067,942 generated, 56,540 distinct, zero queued. |
| `Rollback.cfg` (`Rollback.tla`) | Max prediction 1, max frame 3, two players; `SafetyInvariant`; liveness disabled. | Exit 0; 29,226,602 generated, 1,796,835 distinct, zero queued. |

- **Four archived negative-control decisions resolved.** The previously
  deferred ledger configurations `SyncHandshakeV1_HandlersDisabled.cfg`,
  `ChecksumBasis_BasisBlind.cfg`, `CoordinatedPeerDrop_ImmediateMin.cfg` and
  `CoordinatedReadyDigest_ProvisionalCounts.cfg` now record
  `intentional-divergence` status with `divergent` applicability. Each
  rationale cites the pinned `formal_controls.py` execution against its module,
  its named counterexample and positive companion, and the corresponding Godot
  divergence or stronger behavior. Each maps existing Godot handshake, checksum,
  survivor, history, barrier or commit cases plus
  `scripts/oracle/test_formal_controls.py` unittest identities. Deferred
  families fall from 49 to 45; `semantic_audit_complete` remains false.
- **Unchanged controls and limits.** The four negative controls still
  reproduced their named counterexamples with exit codes 13/12/12/12; their
  early-stop generated/distinct counts vary with TLC worker order and are not
  fixed expectations. Their positive companions exhausted
  129,028/46,224, 689,917/57,493, 4,848/1,896 and 890,032/120,516
  generated/distinct states with zero queued. The direct
  `TimeSync`, `InputQueue` and `Rollback` model runs do not claim signed
  projection equivalence, runtime-projection completeness, fair-liveness
  refinement, coverage receipts or release coverage. Those families and
  related decisions remain deferred for their recorded limits (#13, #20, #48).

## Session 809 multi-cut drop replay evidence

`tests/unit/test_replay_drop.gd::two_cut_drops` (258 assertions per repeat)
records a real three-player session whose remote slots 1 and 2 freeze at
certified cuts 2 and 4 with distinct retained and certified values. Repair
through the earliest cut publishes both disconnected tails without overwriting
slot 1's earlier frozen tail; terminal capture after the last freeze
round-trips byte-identically as version 6. Callback and expert playback match
independent canonical state at every boundary and count all eight pre-input
checksums plus the captured terminal checksum; slot-one and slot-two tail
input/status rewrites stop at boundaries 3/4 and 5/6 with
`input_digest`/`state_checksum`. The case is registered in
`scripts/reference/ownership_probes.py` and mapped by the parity ledger's
dropped replay/status `port_test_ids`; native/browser parity remains unclaimed.

## Session 809 certified freeze evidence

Session 809 adds direct deterministic coverage for the certified frozen-input
contract without production changes or new coverage receipts:

- `tests/unit/test_input_queue.gd::certified_freeze` passes 301 assertions per
  repeat on both pinned editors at seed 1701. It covers every refusal
  (`NOT_CONFIGURED`, invalid frames, wrong widths and an unreceived cut)
  preserving the correction marker and retained interval; accepted certified
  cuts after discard and ring wrap where `freeze_at` refuses; caller byte
  ownership; disconnected `input`, `simulated_input` and
  `retained_simulated_input` past the cut with retained actual semantics and
  the raw/retained confirmed distinction through the cut; idempotent second
  freeze; frozen add/backfill behavior; and correction-marker preservation and
  minimization. Four `input_queue.gd` mutants failed named assertions
  (`empty width refusal code`, `unreceived cut refusal code`,
  `later raw row simulated_input disconnected status`,
  `last added past the cut sets the correction marker`); files were restored
  clean.
- `tests/unit/test_peer_drop_history.gd::freeze_validation_edges` passes 180
  assertions per repeat on both pinned editors at seed 1701. It covers
  `INVALID_PLAYER` for local and out-of-range players, `INPUT_WIDTH` for empty,
  short and long packed inputs, `HISTORY_UNAVAILABLE` for an
  unreceived cut, `INVALID_FRAME` below `confirmed_freeze_floor` and for
  invalid frames, refusal atomicity for `frozen_frame`, pending rollback and
  retained inputs, `BUSY` during an active recovery batch, idempotent second
  certified freeze preserving the first cut/value, and replay-tail recovery
  with confirmed rows through the cut and disconnected rows after it. Three
  `session.gd` mutants failed named assertions
  (`width 0 certified freeze refusal code`,
  `idempotent certified freeze accepts another frame and value`,
  `future unreceived cut certified freeze refusal code`); files were restored
  clean.
- The focused two-suite run reports `passed: true` on Godot 4.3 and 4.7.2 at
  seed 1701 with `--verify-inventory` and `--jobs 1`: 24 cases and 19,671
  assertions per repeat in each of two fresh processes per invocation
  (`test_input_queue.gd`: 13 cases, 2,117 assertions; `test_peer_drop_history.gd`:
  11 cases, 17,554 assertions). Both cases are declared in
  `scripts/reference/ownership_probes.py`. This certified-freeze slice adds
  ledger test-id mappings for `certified_freeze` in
  `FreezeConvergence.cfg`/`FreezeConvergence.tla` and for
  `freeze_validation_edges` in `FreezeConvergence.tla`,
  `replay-recording-recovery` and `graceful-drop-continue-fail-closed`; it
  changes no decision status itself. The formal slice above separately resolves
  four archived negative-control configs, and `semantic_audit_complete` stays
  false.

```sh
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.3/Godot_v4.3-stable_linux.arm64 \
  --verify-inventory --suite res://tests/unit/test_input_queue.gd \
  --suite res://tests/unit/test_peer_drop_history.gd --seed 1701 --jobs 1
python3 scripts/run_godot_tests.py --godot .cache/reference/editors/4.7.2/Godot_v4.7.2-stable_linux.arm64 \
  --verify-inventory --suite res://tests/unit/test_input_queue.gd \
  --suite res://tests/unit/test_peer_drop_history.gd --seed 1701 --jobs 1
```

## Remaining B2 requirements

Issue 13 stays open for executed coverage and the explicit deferred gaps. The
applicability decisions are complete; no family remains `pending`. Remaining:

- Bind supported scopes to executed coverage receipts with
  `coverage.py --release` on both pinned editors.
- Resolve or formally classify the 45 `deferred` families owned by the linked
  issues (#20, #24, #25, #27, #30, #31, #33, #34, #42, #48, #49, #50).
- Keep `semantic_audit_complete` false until deferred families and executed
  coverage receipts satisfy the release contract.

Source families route to their existing milestone tasks; deferred decisions and
executed coverage remain owned by their linked issues. This snapshot cannot
close B2 or its parent epic.
