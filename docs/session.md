# Local sessions and rollback core

The shipped addon implements `FortressConfig`, `FortressSession`, bounded
snapshot reader/writer views and `FortressDriver`. All extend `RefCounted` and
run without SignalFish, Rust, nodes or engine physics.

Local sync-test is supported for 2–8 players. Setting `sync_test=false` exposes
an external-input core for deterministic delivery experiments. It provides
prediction and correction, without a transport, handshake or network lifecycle.
Networked P2P and browser release gates remain in the [plan](../PLAN.md).

## Setup and callbacks

Preload `addons/fortress_rollback/core/config.gd`, `session.gd`, `driver.gd` and `session_types.gd`.
Configure input width and same-width neutral bytes, ascending dense player slots,
local slot membership, delay and prediction limits. Every sync-test slot is local.
Supply `max_snapshot_bytes` and `storage_budget_bytes` explicitly. `validate()`
rejects incompatible capacities before allocation; `configure()` owns a copy.
Mutation of the original configuration cannot change the session.

`required_storage_bytes()` includes queue payload/tag storage, the retained-floor
side slot, snapshot payloads, staging/views and first-save comparison history.
Godot object/array metadata adds bounded overhead; this is a payload reservation,
not a measured whole-heap limit or a zero-allocation guarantee. [Session
measurements](experiments/session-hot-path-performance.md#allocation-separation-and-long-run-memory-control)
publish the measured storage, callback allocation split and long-run memory
controls for 2–8 players. Prediction and
check distance are capped at 128, with at least `max(window,distance)+1` snapshots.

A game supplies these synchronous methods:

| Callback | Result and contract |
| --- | --- |
| `save_state(frame, writer)` | `Driver.SaveResult(ok, checksum)`; write full canonical `S(frame)` through `write_bytes` |
| `load_state(frame, reader)` | `bool`; consume the complete published snapshot through `read_bytes` |
| `simulate_frame(frame, inputs)` | `bool`; read each ascending slot through `inputs.read(player)` and advance exactly once |

`Driver.configure` rejects missing callbacks or methods that cannot accept two arguments
with `INVALID_CONFIGURATION`. Additional optional arguments are supported.
It also rejects reflected parameter types incompatible with each supplied view,
including a snapshot reader declared where a writer is supplied. Godot may erase
script annotations to `RefCounted`; these erased types cannot be checked before dispatch.
Use the actual reader, writer and frame-input types, or compatible `RefCounted`,
`Object` or untyped parameters. Replay and diagnostic setup use the same checks.
A rejected configuration leaves the previous session and game installed.

A driver can attach before its session is configured. Until configuration,
the confirmed frame is `-1`, work and request acknowledgements return
`NOT_CONFIGURED`, and no completion signal is emitted. Stopping either
the driver or the session before configuration has no effect.

`Driver.LocalInput(player, sample_frame, bytes)` copies one local sample.
Construct `Driver.new(session, game)` and call `step(now_us, samples)` per tick.
For byte-only clients, `step_local(now_us, rows)` infers the current sample frame
and reuses bounded input wrappers. `local_players()` returns owned ascending slots
in exactly the order expected by those rows, even when configuration membership
was supplied in another order. Query it again after replacing the driver's session.
`neutral_input()` returns owned neutral bytes at the configured input width. Use
that row as the starting buffer for application input encoding without keeping
the configuration object. Editing it cannot change future samples or input-delay
padding. The read is safe during callbacks and after termination; it returns an
empty array before the attached session is configured. `Session.neutral_input()`
provides the same read to expert clients.
Supply one row per local slot. Each nonempty row must match the configured input
width; an empty row reuses that slot's retained sample after a prediction stall.
An empty row without a retained sample returns `MISSING_LOCAL_INPUT`.
Rejected row counts, widths or conflicts preserve the last accepted poll time.

```gdscript
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")

var rows: Array[PackedByteArray] = []
for player: int in driver.local_players():
	var retained: RefCounted = driver.scheduled_local_input(player)
	rows.append(PackedByteArray() if retained.code == Types.Code.OK else sample_buttons(player))
var result: RefCounted = driver.step_local(now_us, rows)
```

Here `sample_buttons(player)` is the application's fixed-width input sampler.
The driver copies accepted bytes; callers may reuse their buffers after the call.
`StepResult` reports code, before/after frame, drained events, the session's terminal
`reason`, `failure_frame` and `failure_kind`. If a required rollback snapshot is
unavailable, the failure identifies its `LOAD` boundary before any callback runs.
The driver consumes the expert engine's requests in order.
`driver.status()` and `driver.statistics()` expose the session state and counters.
Peer results carry the same terminal cause from the shared core session.

The native driver/expert comparison includes actual encoded P2P sessions with
2 and 8 endpoints, plus 6 player slots shared across 3 endpoints. The eight-peer
case runs 24 frames through the minimum accepted 10-row queues; the other cases
run 40 frames through 16-row queues. Each crosses two complete input-ring wraps.
Both consumers
run the same production protocol and game callbacks. The test compares every
published packet, ordered request, snapshot, event and canonical game boundary
through changing inputs, packet loss, delayed/reordered/duplicate delivery,
prediction stalls, input delay, queue wrap and final recovery. Corrected confirmed
callback prefixes and the final state match an independent simulation of the
original inputs. A committed negative control permutes the same rows in both
meshes: their final states still match, but intermediate canonical prefixes fail.
The expert side configures the public peer request API without a game callback consumer.
Both paths share peer preparation, input publication and completion controls.
This native comparison does not establish browser/release support.
See [manual peer requests](peer-expert.md) for setup, acknowledgements and cancellation.

The coordinated-departure comparison uses three encoded peers and two survivors.
It covers departure after a finalized prefix and after three predicted frames.
Callback and manual clients agree on barrier traffic, the certified cut, ordered
repair, lifecycle events, completion notifications and portable recordings.
Each survivor retains the same committed operation, cut at frame 5 and original
frozen sample. The comparison checks remote participant membership, the
coordinator's survivor certificate and the follower's certification record in
both APIs. Withholding actual READY packets prevents either survivor from
freezing; releasing those bytes commits the agreement. Removing retained
certification evidence also fails the corresponding assertion.
Survivors continue beyond two prediction windows. Every corrected state prefix
matches an independent frozen-input history; recorded statuses distinguish original
inputs from disconnected slots. Omitting the manual LOAD fails at its actual
acknowledgement. This compares the two Godot APIs; it does not establish pinned
upstream drop parity or physical browser departure acceptance.

`driver.scheduled_local_input(player)` returns an owned sample retained by a stalled step.
The driver also exposes local `input_delay` and `set_input_delay` for standalone sessions;
networked callers use the peer session's setter to publish added inputs.
Connect `driver.step_completed(code, frame_before, frame_after)` to update
presentation after an outer step finishes. The signal runs synchronously after
all game callbacks and event collection, including repair-only stalls and
explicit callback failures. Request views have expired. `BUSY` and unconfigured
calls emit no completion signal; they did not own a step. Recursive `step` and
`configure` and `set_input_delay` calls on this driver return `BUSY` until all signal handlers return.
Use the scalar notification for presentation and the returned `StepResult` for
the owned event list. Peer callers use `peer.step_completed` or reconcile after
`peer.step` returns; both observe finished peer control processing. Peer signals
report every configured attempt, including not-ready/error outcomes. Unconfigured
and BUSY attempts emit nothing. The shared engine guard also protects handlers from other
facades. Mutating peer calls remain BUSY inside handlers, and publication drains return empty
until the outer call returns.

A failed callback terminates the session with `CALLBACK_FAILED`. A null or wrong-typed
`save_state` result, or a non-boolean load/simulate result, follows the same path.
The failing request kind and frame remain available in `status()`. Callback guards
and views expire before the completion signal. Explicit callback termination keeps
its original reason and the active request kind and frame. GDScript runtime
errors inside callbacks remain application programming errors. Return explicit
failure for runtime conditions.

The game owns snapshot format/version, stable checksums, PRNG state and pending
simulation events. Enabled checksums are exactly 16 bytes in little-endian
unsigned128 order. Readers reject underflow or trailing bytes; writers reject
overflow with sticky errors. Views expire on completion or termination.
Returned bytes are copies. Snapshot slots validate frame and generation.
`confirmed_checksums(include_boundary = false)` returns owned saved-frame,
generation and checksum metadata. Active requests and callback reentry return
an empty inventory. Pending correction excludes affected snapshot boundaries.
External cores can enable `capture_confirmed_snapshots` to save advancing
lockstep boundaries; the default is false. Peer checksum exchange enables it.
Call `reader.is_complete()` after reading a fixed-size snapshot and before
applying restored fields. It returns false for unread trailing bytes, errors
or expired views; request completion still belongs to the driver or expert API.

## Expert request consumption

Submit every local sample using `submit_local_input(player, current_frame, bytes)`.
Identical retries during a stall are idempotent; a conflicting retry returns
`INPUT_ALREADY_SUBMITTED`. Successful submissions and identical retries return
the actual delayed scheduled frame in `Result.value`. Before successful advance,
`scheduled_local_input(player)` returns an owned `InputResult` with that frame,
bytes and confirmed status; absent samples return `MISSING_LOCAL_INPUT`.
`set_input_delay(player, delay)` raises a local delay by appending copies of the
latest actual input. Raised during a stall, the retained sample's retries and
`scheduled_local_input` then report the last appended frame, which holds the same bytes.

In external mode, `receive_input(player, scheduled_frame, bytes)` accepts already
scheduled remote inputs. The first record may start at zero or at the negotiated
`input_delay`; the latter uses the queue's bounded atomic startup insertion of
neutral frames. Subsequent records are strictly sequential and immutable.
Explicit neutral prefixes remain supported. A rejected gap preserves history.
`received_frames()` returns an owned per-slot actual scheduled receipt vector.

`validate_missing_backfill(player, start, inputs)` checks an actual remote-input
range without mutation. `install_missing_backfill` applies that same range
atomically: retained overlaps must match exactly, and only a sequential missing
suffix is appended. Both calls require frames at or above `rollback_floor()` and
at most `queue_capacity` fixed-width rows. Refusal preserves receipts, history
and prediction bookkeeping. They observe batch/callback guards and reject local,
frozen or spectator slots. These expert APIs do not authenticate a donor; the
coordinated peer-drop barrier supplies that identity and its certificate gate.

A fixed-membership transport can enable `set_confirmation_limit(-1)` before
actual receipts expose a higher confirmation and before simulation, then publish
its monotonically increasing mesh confirmation fold. Initial activation must
preserve the already published confirmation even when the simulation frame is
still zero. An equal initial bound is valid; a lower bound is rejected.
Each bound must remain in `[-1, FRAME_MAX]` and no greater than the local receipt
minimum. This mutation observes the same batch and callback guards as input.
Sync-test rejects it; standalone external sessions retain receipt-only behavior.
The transport folds each remote slot's local receipt with every running
endpoint's gossiped receipt, while local slots contribute their own receipt.
The pinned source witness is `P2PSession::remote_slot_confirmed_bound` and
`confirmed_frame` at commit `f13cd5c0f2815926785a395947e18da0dbea0dd8`.
Disconnect membership changes require a separate protocol; this bound cannot
lower confirmation or implement disconnect convergence.

`begin_advance()` returns a typed result. `READY` includes a batch whose
`next_request()` returns the next `SAVE`, `LOAD` or `ADVANCE`. Complete it through
`complete_request(batch_id, request_id, callback_ok, checksum)` before requesting
the next. No completion may be duplicated, skipped, reordered or borrowed from
another batch. Poll, submit, configure and advance return `BUSY` during a batch.
Read-only status remains available. An abandoned batch stays busy until termination.
`status().pending_rollback_frame` reports the first frame requiring repair,
or `-1` when no repair is pending. The boundary stays visible until the repair
batch completes successfully. If repair fails or is cancelled, finalized input
and replay exports still withhold the affected tail.
Driver callbacks keep an independent mutation guard through their return, even
when a callback explicitly terminates the session; reconfiguration is available
only after the callback ends.

`current_frame` is the next input frame. `SAVE(f)` and `LOAD(f)` refer to `S(f)`;
`ADVANCE(f)` produces `S(f+1)`. The exposed frame changes only after all callbacks
succeed. Recovery loads its earliest mismatched frame, advances that frame, then
saves before each subsequent resimulated advance. Missing recovery history is
fatal before a load callback. Presentation reads only the final corrected state.

For positive prediction limit `P`, advancement requires `ahead < P`. Before
confirmation, `ahead=current_frame`; otherwise it is `current_frame-confirmed`.
Zero prediction waits for actual current inputs from every slot. Global
confirmation is the minimum actual scheduled input frame across all players,
capped by the explicit mesh limit when enabled;
it can include the current unsimulated frame. Speculative agreement never confirms.
A stalled advance can still correct earlier frames before returning `PREDICTION_STALL`.
It preserves the current sample and leaves the exposed frame unchanged.

For remote-input sessions, `driver.recover(now_us)` applies pending corrections without
requiring a new local sample or advancing another frame. The expert equivalent is
`session.begin_recovery()`, whose READY batch uses the ordinary ordered request API.
An idle call returns OK without callbacks and finalizes matching late replay inputs.
Recovery preserves staged samples, callback guards and terminal limits. It emits
`step_completed` after callbacks; successful recovery does not count as a prediction stall. Corrected recovery also saves
the current boundary, replacing any checksum retained from a previous mesh stall.
Sync-test and spectator sessions return UNSUPPORTED. This explicit recovery operation
is a Godot extension, separate from pinned upstream advance-frame observations.

## Sync-test behavior and verification

Sync-test distance `D>0` loads `current-D` only when `current>D`. Distances two
and higher compare resimulated snapshots on the next advance. Distance one saves
the current boundary before rewinding and compares it after replay, before
applying any new forward input. On mismatch, the expert status and driver
result identify the compared frame and `SAVE` request. Both checks compare the
first saved canonical bytes and, when enabled, checksums. Byte comparison catches
checksum collisions.
Distance zero emits only advances, matching pinned upstream behavior; it performs
no save/load nondeterminism detection. Sync-test and the driver share the same
snapshot and request engine as external-input correction.

Run `make test-godot` and `make oracle-probes GODOT=/absolute/path/to/godot`.
[Oracle documentation](oracle.md) specifies exact Rust/Godot trace comparisons.
Unit experiments also cover 2–8 players, tiny rings, 40-frame repeated recovery,
integer PRNG and pending-event state, deliberate omissions, constant checksum
collisions, asymmetric delayed input, lockstep, callbacks, reentry and stale views.
Opt-in [canonical diagnostics](peer-lifecycle.md#opt-in-canonical-divergence-evidence)
include the first failed comparison, both snapshots and the retained input history.

The current sync-test event drain is empty, matching upstream. External-input
mode has no network events. Status reports terminal reason plus failure frame
and request kind where applicable. `FortressSessionTypes.reason_text()` renders
any reason code as short plain text for user-facing labels, keeping unknown
reasons numeric. The protocol endpoint enum renders through
`FortressInputEndpointTypes.reason_text()`, and the relay/fallback transport
enum through `FortressSignalFishRelayTypes.reason_text()`; both keep unknown
codes numeric. The [ADR](contracts.md) remains the target
contract for future transport/events and release interfaces. This implementation
uses `complete_request(..., callback_ok, checksum)` and driver-local callback
records as the current typed completion boundary.

## Completed work statistics

`session.statistics()` returns a new `FortressSessionTypes.Statistics` value.
The peer facade exposes the same counters with `peer.statistics()`. Both the
manual request API and `FortressDriver` update this single engine inventory:

| Field | Meaning |
| --- | --- |
| `rollback_count` | Successfully completed LOAD callbacks, including sync-test rewinds. |
| `resimulated_frames` | Successfully completed ADVANCE callbacks below the current frontier. |
| `advanced_frames` | Successfully completed ADVANCE callbacks at the current frontier. |
| `prediction_stalls` | Advances that finish with PREDICTION_STALL, including stalled correction. Explicit recovery does not count. |
| `last_rollback_depth` | Frontier minus restored frame for the last successful LOAD. |
| `max_rollback_depth` | Largest successful LOAD depth in this configured session. |

Rejected calls and failed callbacks do not count as successful work. A successful
restore followed by a later callback failure still counts that completed restore.
Repeated reads do not drain or reset counters. Returned values cannot change the
session. A successful fresh `configure` resets every counter; rejected configuration
does not. Counts saturate at signed 64-bit maximum and stay outside game snapshots.
