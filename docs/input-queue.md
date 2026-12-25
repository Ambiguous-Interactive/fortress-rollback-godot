# Input queue and prediction contract

This historical source audit scopes [C1](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/25)
and [C2](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/26)
against Fortress `d124c89080004d96971a629bb0427056ee1805e3`.
It contributes to [B2](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/13);
it does not complete that inventory or certify source-family coverage.
The [session ADR](contracts.md) remains authoritative for the Godot API boundary.

## Source anchors

These links bind the audit to `d124c890`.
Method names are the stable anchors; line numbers help locate this revision.

| Source | Audited anchors |
| --- | --- |
| [Queue](https://github.com/wallstop/fortress-rollback/blob/d124c89080004d96971a629bb0427056ee1805e3/src/input_queue/mod.rs) | `try_with_queue_length` (275), `set_frame_delay_with_reclaim_floor` (388), `reset_prediction` (539), `confirmed_input` (547), `discard_confirmed_frames` (828), `input` (937), `add_input_with_reclaim_floor` (1504), `add_input_by_frame` (1541), `advance_queue_head` (1794) |
| [Strategies](https://github.com/wallstop/fortress-rollback/blob/d124c89080004d96971a629bb0427056ee1805e3/src/input_queue/prediction.rs) | `PredictionStrategy`, `RepeatLastConfirmed::predict`, `BlankPrediction::predict` |
| [Sync layer](https://github.com/wallstop/fortress-rollback/blob/d124c89080004d96971a629bb0427056ee1805e3/src/sync_layer/mod.rs) | `rollback_window_floor`, `add_local_input`, `add_remote_input`, `reset_prediction`, `set_last_confirmed_frame` |
| [P2P session](https://github.com/wallstop/fortress-rollback/blob/d124c89080004d96971a629bb0427056ee1805e3/src/sessions/p2p_session.rs) | `advance_frame` prediction and lockstep gates, around lines 3194–3207 |

## Retained actual inputs and delay

Each queue belongs to one player. Its retained ring has exact frame tags and a
bounded contiguous interval; a modulo index alone does not prove ownership.
Rust's default capacity is 128. Construction rejects capacity below two and
allocation failure. The maximum delay is capacity minus one.

Ordinary submissions schedule sample frame `f` at `f + delay`. After the first
accepted submission, that scheduled frame must equal the last accepted frame
plus one. Duplicate, old and skipped submissions return `Frame::NULL`.
A first Rust submission above frame zero fills the prefix from zero with default
input. If that prefix exceeds capacity, `add_input` returns `Frame::NULL` after
retaining the successfully inserted prefix. It does not restore the whole add.
The Godot queue rejects such insertion atomically; this is an intentional
divergence. Godot session submission additionally requires the current sample frame.
With ordinary frame-zero startup, delay `D` creates neutral inputs at `0..D-1`
and stores the first actual sample at `D`.

Setting the same delay changes nothing. Before accepting inputs, delay can
increase or decrease. After accepting inputs, decreasing it returns
`InputDelayDecreaseUnsupported`. Increasing it inserts copies of the latest
input into the newly created gap, then changes the delay. Failed gap insertion
restores queue state, including prediction fields and delay. A configured neutral
Godot payload replaces Rust's generic `Input::default()`; neutral need not be zero.

After a freeze, both delay setters keep the live delay, retained actual rows,
and frozen value. The pinned Rust setter checks the frozen state before
validating the requested delay.

The ordinary Rust `add_input` path refuses insertion into a full ring rather
than overwriting retained history. The session's reclaiming path may evict only
frames at or below a supplied global rollback floor. It preserves the floor
itself in one bounded side slot. This protects cross-player rollback history;
a player's local arrival progress cannot authorize another player's eviction.
The sync layer computes the floor as `max(0, current_frame - prediction_limit)`.

`discard_confirmed_frames(f)` removes frames strictly before `f`, retaining `f`
when present. It clamps `f` to the last requested frame when that marker exists.
It keeps the newest actual input even for a target beyond the newest frame.
An empty queue stays empty. Resetting prediction clears the last-request marker,
so it also removes that discard clamp. This is retention behavior, not permission
to mutate already accepted actual bytes.

`confirmed_input(f)` checks an exact frame tag and never creates a prediction.
Both low-level implementations may still find a tagged ring slot outside the
logical retained interval before reuse. Session callers must validate retained
history before using this result for recovery. Tests must distinguish physical
stale bytes from recoverable history; `input` enforces the retained lower bound.

A local freeze requires an exact retained cut row. A certified cut can use an
externally agreed byte value for a released row after receiving through the cut.
Both session freeze methods require the first affected frame after the cut to
fall within the rollback window.

## Prediction episodes

The queue directly calls `RepeatLastConfirmed`. Its base is the latest accepted
actual input for this player, including delayed gap fillers. It is independent
of the session-wide confirmed frame. Before any accepted actual input, it uses
default input. Godot uses the configured neutral payload at this boundary.
The strategy types' descriptive phrase “last confirmed” means this per-player
queue value; it does not mean the last frame confirmed for every player.

Without an active episode, retained actual reads return `Confirmed`. A missing
read starts an episode, freezing the current per-player value. Bookkeeping starts
at the first missing frame (`last_added_frame + 1`, or zero for a virgin queue),
even if the requested frame is later. Repeated reads return the frozen value with
`Predicted` status. While the episode remains active, the Rust `input` path also
returns that prediction for otherwise retained frames; `confirmed_input` is the
separate exact-actual lookup. Session callers normally request increasing frames.

Every sequential accepted arrival updates the actual-input base and compares
its bytes against the frozen value. The first differing arrival records the
first incorrect frame. Later mismatches do not replace it. Matching arrivals
through the last requested frame end the episode if no mismatch occurred.
After a mismatch, every `input` read is refused, including an actual frame,
until rollback calls `reset_prediction`. Reset clears the episode, incorrect
frame and last-request marker; it preserves actual inputs and their latest base.
A later missing read freezes that latest base into a new episode.

Required asymmetric witness: A has actual inputs through 6, B through 4 with
value 7, and C through 1. Global confirmation remains 1. B reads at 5 and 6
predict 7. B's arriving frame 5 value 9 updates its actual base but marks mismatch
5 against frozen 7. Reads fail until reset. After reset, frame 5 is actual 9 and
missing frame 6 predicts 9. A test must observe statuses, mismatch, refusal and
post-reset value separately. Equal arrival prefixes cannot exercise this case.

## Prediction window and Godot boundary

The queue has no session prediction-window gate. P2P owns that gate.
For a positive limit `P`, advancement requires `ahead < P`. When confirmation
is `-1`, `ahead = current_frame`; otherwise it is `current_frame - confirmed_frame`.
With `P=8`, no confirmation permits input frames 0–7 and stalls at 8.
Confirmation of input frame 0 still stalls at current frame 8. Both witnesses
must survive differential normalization. Zero prediction uses lockstep and
requires actual input from every player for the current frame.

| Boundary | Required Godot behavior |
| --- | --- |
| Frames | Reject negative frames and arithmetic past `2147483647`; `-1` is metadata only |
| Ownership | Copy fixed-width submitted and returned bytes; callers cannot modify retained actual input |
| Local retry | Identical repeated current sample is idempotent during stalls; changed bytes return `INPUT_ALREADY_SUBMITTED` |
| Queue failures | Typed invalid-frame, nonsequential, capacity and retained-history failures; failed insertion preserves state |
| Capacity | Validate before allocation; account for any retained-floor side slot in total storage bounds |
| Fatal recovery | Missing required history terminates explicitly before game load; queue success alone cannot prove recoverability |

Rust's internal `Frame::NULL`, `Option` and telemetry violations are oracle
observations, not the Godot public result vocabulary. Invalid low-level frame
handling and atomic rejection of an over-capacity startup prefix are intentional
stricter Godot boundaries. Exact tagged-slot lookup remains raw queue parity.
The ADR's idempotent submission wrapper is also distinct from Rust queue-level
duplicate rejection. Compare supported legal queue traces directly; test the
additional Godot validation and ownership contracts independently.

## Pinned ordinary queue applicability

The [source ledger](reference/INVENTORY.md#scoped-queue-source-audit) binds these
ordinary behaviors to `src/input_queue/mod.rs` at
`25e8020d1a5fd40c4f16b37f97b5ec5329a8566d`. The file SHA-256 is
`05313bcbd67562815f36b8d96bdd283b1ad609289320c88fb78f747094417287`.
The mapped cases run the production queue through the
[Godot unit suite](../tests/unit/test_input_queue.gd).

| Scope | Pinned source | Godot cases and observations |
| --- | --- | --- |
| Delay prefill | [`advance_queue_head`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L1830) | `delay` checks a configured nonzero neutral prefix and the first actual bytes at the scheduled frame. The pinned Rust queue uses its default input for the prefix. |
| Delay changes | [`set_frame_delay_with_reclaim_floor`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L388) | `delay` checks pre-input changes, an unchanged delay, gap replication after a raise, refusal to decrease after input, and the next scheduled sample. `validation` checks an out-of-capacity raise preserves the previous delay and leaves no partial gap fill. |
| Identical insertion | [`add_input_with_reclaim_floor`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L1540), [`test_add_input_twice`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L2491) | `insertion` checks raw rejection of an identical resend, preservation of the originally accepted bytes, and successful append of the next sample. Session retry semantics are defined separately by the [session ADR](contracts.md). |
| Conflicting insertion | [`add_input_with_reclaim_floor`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L1540) | `insertion` checks the same guarantees with different bytes at the already accepted frame. The pinned sequential-frame guard rejects both resends before the write. |
| Lookup | [`confirmed_input`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L550), [`input`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L973) | `ownership` checks exact actual bytes, `prediction` checks the confirmed result and bypass of a pending mismatch, and `ring` checks rejection of a normal read below the retained bound. |
| Retained slot reuse | [`discard_confirmed_frames`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L864), [`add_input_by_frame`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L1577) | `ring` checks a full ring refusal, the last-request discard clamp, the old physical tag before reuse, and exact new bytes and old-tag rejection after wrap at capacity three. |

The ordinary differential corpus provides independent pinned Rust observations
in `delay-0` through `delay-3`, `initial-skipped`, `capacity-setter-atomic`,
and `wrap-width-1`, `wrap-width-4`, `wrap-width-8` and `wrap-width-32`.
Coverage certification uses the exact Godot cases in the table. Freeze, membership
recovery, the rest of the prediction lifecycle, and formal obligations remain
under the parent applicability audit.

## Pinned prediction reentry applicability

The [pinned regression](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L3827)
covers a rollback that resets one queue before its first missing input arrives.
The `prediction_reentry` case reads frame six after reset while frames three
through six are missing. Frame four arrives with byte 42, different from the
frozen byte 10. The final arrival at frame six matches the frozen byte, but
the queue still reports frame four as the first mismatch and blocks ordinary
reads. Exact confirmed lookup exposes byte 42 while repair is pending, and
ordinary reads expose it after reset. The `prediction-reentry-interior-mismatch`
differential schedule compares these operations with the pinned Rust queue.

## Pinned repeat-last regression

[Issue #610](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/610)
maps the minimized pair `count = 1, last_value = 1` from the
[archived regression seed at line 7](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/proptest-regressions/input_queue.txt#L7)
to
[`prop_prediction_uses_last_confirmed_input` at line 4846](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L4846).
Both come from Fortress `25e8020d1a5fd40c4f16b37f97b5ec5329a8566d`.
The archive SHA-256 is `ae67b3b5be6f9061e53356cf1c1402c4d2c30991e0bd2aafd66c7d986df32856`.
The regression file SHA-256 is `806a07cff0dbab91b82fd3dd07d063cedad797cee75780c07acc83f9bbe6dd85`.

The `repeat-last-archived` differential case submits byte `01` at frame 0 and
requests frame 6. Rust and Godot must return `predicted` and byte `01`.
The 40 `repeat-last-pruned-*` cases cover retained counts 1, 2, 7 and 20,
last bytes 0, 1, 127, 128 and 255, and rings before and after two complete wraps.
Each schedule prunes an older row whose byte differs from the latest actual.
It checks that the pruned row is unavailable through retained lookup and the
latest actual byte remains available. A distant read must predict that byte.

Both Godot editor coverage bundles bind
`res://tests/unit/test_input_queue.gd::repeat_last_after_prune` to the archived
regression and its queue source scope. The case also checks exact retained
interval endpoints. Replacing the production prediction base with neutral
bytes makes the differential comparator report `repeat-last-archived: operation 1`
at frame 6. It reports Rust byte `01` and Godot byte `00`, both `predicted`.

## Pinned rollback-floor applicability

The same pinned queue family has three source scopes for reclaiming a full ring.
The source takes a floor supplied by the sync layer. A queue's own last received
frame and first prediction error cannot authorize reclaiming a later frame.

| Scope | Pinned source | Godot cases and observations |
| --- | --- | --- |
| Reclaim at the supplied floor | [`add_input_reclaiming_before`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L1532), [`add_input_by_frame`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L1577) | `reclaim` checks lookup immediately after an eviction below the floor, preserves the exact floor when overwritten, and refuses to evict a newer row. The session's `global_floor` case checks corrected callbacks from fast and lagging remote queues against original input history. |
| Atomic delay reclaim | [`set_frame_delay_reclaiming_before`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L380), [`set_frame_delay_with_reclaim_floor`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L388) | `reclaim_delay` refuses a two-row gap when only one row fits under the floor and preserves the prior delay, retained input and prediction. When both rows fit, each gets the latest accepted bytes and the next sample uses the raised delay. |
| Retained lookup | [`confirmed_input`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L550), [`retained_input_range`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L600), [`retained_confirmed_input`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L626) | `reclaim` checks both retained interval endpoints with a contiguous side slot and reads the floor bytes during prediction. `reclaim_delay` checks both endpoints with a noncontiguous side slot and verifies its older tag remains readable only through raw lookup. |

The pinned differential corpus exercises the same operations in the
`reclaim-asymmetric-wrap-*` and `reclaim-delay-atomic-*` cases. The
[session-engine differential](#session-engine-global-floor-differential)
checks floor selection and actual recovery separately. The source scopes cover
these operations without a freeze or a coordinated backfill.

## Pinned frozen-queue applicability

The source ledger binds both cases to Fortress
`25e8020d1a5fd40c4f16b37f97b5ec5329a8566d`. The
[frozen delay check](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L388)
runs before delay validation. The `frozen_delay` Godot case calls both setters
with an increase, a decrease, and an oversized delay. It checks the original
retained range, live delay, exact original receipts, and disconnected value.

The pinned [transactional freeze](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L817)
uses `retained_confirmed_input`. The `released_freeze_cut` Godot case still sees
the released row through raw lookup and verifies that it cannot authorize a
freeze. A following retained cut produces the expected disconnected bytes.
The `released_cut_refused` expert session case separately checks both
freeze APIs when the first affected frame precedes the rollback floor. It
also verifies that a certified cut at the last simulated frame can continue
after the ring releases its cut row.

The `certified_freeze` case pins the certified frozen-input contract directly.
It checks every `freeze_with_value` refusal (`NOT_CONFIGURED`, `FRAME_RANGE`,
`INPUT_WIDTH` and `NO_CONFIRMED_INPUT`) preserves the correction marker and
retained interval. It accepts a certified cut whose row was discarded or
overwritten by ring wrap, where `freeze_at` refuses, and verifies caller byte
ownership. After freezing, `input`, `simulated_input` and
`retained_simulated_input` report `DISCONNECTED` with the certified value past
the cut, while `confirmed_input` and `retained_confirmed_input` keep raw and
retained actual lookup distinct. The case also pins the idempotent second
freeze, frozen add/backfill behavior and correction-marker preservation or
minimization. On Godot 4.3 and 4.7.2 at seed 1701 it passes 301 assertions per
repeat in two fresh processes per invocation. Four targeted production mutants
(removed width check, removed cut check, skipped disconnected status in
`simulated_input`, skipped correction marker) each failed a named assertion.

## Prediction strategy applicability

The [pinned strategy module](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/prediction.rs#L67)
defines repeat-last, blank and custom strategies. The
[pinned queue](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L1052)
uses repeat-last at the start of a prediction episode. The GDScript queue
predicts its configured neutral bytes before the first actual sample. It
uses the latest actual bytes for a new episode and keeps those bytes stable
through that episode. The `prediction` and `ownership` cases in
[the queue suite](../tests/unit/test_input_queue.gd) cover that behavior,
including a nonzero neutral sample and caller mutation.

Blank prediction and custom strategies are standalone Rust APIs outside
the current GDScript surface. The pinned queue offers no strategy selector.
Rust trait diagnostics, copying zero-sized strategy values and the trait's
thread-safety bounds are specific to that interface. The GDScript tests check
deterministic selection and owned input bytes. The
[semantic ledger scopes](reference/INVENTORY.md#scoped-queue-source-audit)
record the decisions under the prediction task.

## Deferred modes and acceptance evidence

Other frozen-queue behavior, thaw/reset-to-frame, coordinated-drop
backfill, retained-floor recovery and hot-join lifecycle require separate semantic
entries and session evidence. The ordinary queue corpus below does not establish
those modes. Bounded donor installation is covered by `test_history_backfill.gd`
and the [coordinated-drop byte-session tests](peer-lifecycle.md#the-coordinated-drop).
A standalone queue reclaim operation is not evidence that coordinated drop or
hot join is implemented. Rust-specific Kani/ProofVec and allocator mechanisms
need applicability decisions while preserving bounded storage obligations.

C1/C2 acceptance needs current-head native minimum/current Godot tests and an
independent pinned Rust differential runner. Compare operation results, bytes,
input statuses, first mismatch, delay and retained-history failures. Exercise
wraparound, non-power-of-two capacity, full-ring refusal, reclaim-floor boundaries,
discard clamps, neutral startup, delay changes and failed-change preservation.
Record the Rust partial-prefix startup failure beside Godot atomic rejection;
this witness must assert retained bytes after failure, not only the error code.
Prediction traces need matching completion, frozen-value mismatch, skipped read
entry, virgin entry, earliest mismatch across players and reset after correction.
Add width/frame/capacity rejection and alias-mutation checks at the Godot boundary.

A real game/session test must also prove prediction stalls and corrected
resimulation equal an uninterrupted actual-input run. Queue fixtures alone do
not close C3 rollback/history, C4 sync-test, event parity, or session lifecycle.
Upstream unit tests, property tests, fuzz regressions, allocation checks and
formal models remain source obligations until mapped to executable evidence.
The [ledger](reference/parity-ledger.json) records scoped coverage.
The completed source audit records whole-family applicability; release certification remains pending.

## Reproduce the current implementation

The runtime component is `addons/fortress_rollback/core/input_queue.gd`.
Construct `FortressInputQueue`, then call `configure(capacity, neutral_bytes)`.
Its typed `Code`, `Status` and owned `Result` fields report queue operations.
Configuration caps capacity and input width at 65536 and ring payload at 16 MiB;
frame tags, object metadata and temporary owned copies add bounded overhead.
The addon has no Rust, SignalFish or SceneTree dependency.

```sh
make test-godot GODOT=/path/to/godot
make test-oracle
make queue-probes GODOT=/path/to/godot
```

The queue runner verifies the archive selected by the manifest and the Rust toolchain and lockfile
before building a development-only `__internal::InputQueue` adapter. It executes
753 cases and 9,632 operations in each fresh process, twice per implementation.
Its exhaustive component covers every depth-three operation sequence from a
seven-operation alphabet after valid frame-zero insertion, for capacities two
and three. This is a finite scoped exploration, not an exhaustive queue proof.
Other cases cover player indices 0–7, widths 1/4/8/32, ring wrap, duplicate/old
rejection, delay changes, matching and differing prediction episodes and reset.
The independent Godot unit suite verifies custom neutral bytes, invalid bounds,
owned input/read copies and atomic failures.

`receipt.json` records engines, source/binary/lock/scenario/trace hashes,
completion counts, run-twice equality and limits. Missing/extra records and the
first exact normalized difference fail comparison. The six malformed artifact
controls include the other registered source revision. A separate witness records the reviewed
startup partial-prefix divergence and checks retained bytes after rejection.
Raw traces and logs remain under `.cache/reference/results/queue/` by default.
CI runs the queue corpus on the minimum and pinned current native engines.
Exported-browser queue coverage remains a separate gate.

## Global rollback-floor runtime path

`add_input_with_reclaim_floor` and `set_frame_delay_with_reclaim_floor` may
reclaim only at or below an explicitly supplied global floor. A tagged side slot
retains the floor input after ring eviction; configured payload bounds include it.
`retained_confirmed_input` checks recoverable contiguous history, while raw
`confirmed_input` keeps physical tagged-slot observations. The shared session
validates its floor from `current_frame - max_prediction_frames`; local arrival
progress cannot authorize reclamation. Raw callers must supply a trustworthy floor.

The session uses this path and tests asymmetric corrected resimulation against
uninterrupted canonical history. The [#61 closure evidence](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/61)
includes actual P2P recovery after repeated partitions.

### Independent upstream floor observations

The queue differential includes six reclaim cases. Both engines run in fresh
processes twice on Godot 4.3 and pinned current 4.7.2. The reclaim traces
compare actual upstream floor preservation, asymmetric local mismatch versus a
global floor, non-power-of-two wraps, failed delay atomicity, active prediction,
reset/discard clamps and physical stale input versus recoverable history.
The malformed bundle controls also include a boolean floor.
The startup partial-prefix divergence remains separately checked.

The pinned reclaim entry points are crate-private and retained lookup is private.
`scripts/oracle/queue_launch.py` therefore copies the verified upstream archive
into a disposable observation tree and appends three public delegation wrappers
calling the unchanged methods. It changes no existing Rust function or queue
algorithm. The runtime session oracle builds the untouched dependency separately.
Each queue receipt records the immutable archive pin, original queue hash, exact
wrapper text and hash, and observed source hash. A control overwrites the cached
wrapper and verifies regeneration from original bytes, leaving the pinned tree
unchanged. This development hook is absent from the shipped Godot addon.

The original queue SHA-256 at `d124c890` is
`537ae9aab97af4cdfb7b0d84b738f56879ee387136c073b40eba1ff476f4a776`;
the wrapper SHA-256 is
`7336f7bc2d46909f805354c47273eda5665d482f02820f69dbdd702789e87673`.
Reproduce with `make queue-probes GODOT=/path/to/godot`. The
[global-floor issue](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/61)
records the queue, session and P2P recovery evidence for its closure.

### Session-engine global-floor differential

The session engine runs the same schedule as `tests/unit/test_rollback.gd::global_floor`
through both engines in fresh processes, twice per pin: three players, prediction window
four, capacity nine, a fast queue receiving ahead of the session, a three-frame lagger and
a delay raise during active prediction. The differential covers every ordered save, load
and advance request with canonical state bytes and checksums, every recorded acceptance or
refusal — the above-floor add against the fast queue's pinned ring, retained floor repeats
before the advance, and the stale floor after it — the receipt-minimum confirmed frame of
every advance, and per-queue observations of the floor itself, the retained contiguous
range including the side slot, the confirmed read at the floor and the recoverable floor
row. The final resimulation of every confirmed frame must equal an independent
original-input history computed from the true delayed rows alone.

`scripts/oracle/sync_floor_launch.py` compiles the pinned crate from a verified isolated
copy carrying access-only wrappers: delegation over the crate-private input paths and the
floor observation, one read-only queue wrapper for the private recoverable-history lookup,
and a confirmed-frame bookkeeping wrapper that reproduces the pinned setter's clamps —
each clamp anchored against the pinned source — without the facade's pre-advance discard
pass. The pinned `rollback_window_floor` body is unchanged. The harness mirrors the pinned
P2P facade's EveryFrame advance sequence minus protocol polling, collapses the two
identical upstream frame-0 saves to one same-frame save, mirrors the Session's documented
receive boundary (sequential adds plus retained-repeat dedup), and trims every queue to
the committed floor when the batch completes, exactly like the Session's completion pass.
Receipts record the original, hook and observed source hashes for both hooked files, the
clamp anchors, and that the pinned sources and the clean oracle binary stayed unchanged.

Five malformed-artifact controls run per implementation, and a mutant build replaces the
global floor with the fast player's local high-water — the exact reclamation defect the
acceptance names. The mutant must accept the above-floor add the clean floor refuses at
the frame-twelve boundary, which is the comparison's first divergence. Reproduce with
`make sync-floor-probes GODOT=/path/to/godot`. This delivers the session-level floor,
occupancy and tag observations for #61. The [P2P oracle](oracle-p2p.md) compares
production byte-session recovery against pinned upstream packet delivery.
[#59](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/59)
owns the broader differential envelope.

## Confirmed input overwrite model check

The queue must reject a conflicting sample for an already confirmed frame and
retain both original tagged values. The bounded scenario uses capacity three,
one-byte values from zero through three, frames zero through two, and no frame
delay. Every add is followed by exact confirmed reads of all three frame tags.
The final legal add must succeed after the conflicting resend.

The checker projects those production observations onto the pinned
`InputQueue.tla` add transition. An accepted add must take the model action.
A refused add may leave the model unchanged only when that action is disabled.
TLC must consume the complete observed trace. A control changes the refused
add to an accepted overwrite and changes its observed confirmed value. TLC
must reject that step after consuming the valid prefix.

```sh
python3 scripts/oracle/queue_formal.py --godot "$editor" --offline
```

Nightly runs this check on both pinned Godot versions. The receipt binds the
source model, Java and TLC versions, observer, generated configurations,
scenario and trace. Two fresh Godot processes must agree across 16 queue
operations before projection. TLC walks four transitions and reaches five
distinct states. The overwrite control stops at the third transition with
three distinct states. The generated trace has one successor per step and
uses deadlock checking with a terminal stuttering step. It assumes no fairness.

This checks the tagged bytes read after each add and the accept or reject
outcome. Hidden queue fields, unfrozen delay changes, wraparound, prediction,
reclamation and rollback stay outside the confirmed-overwrite projection. The
upstream `Rollback.tla` receive action does not itself guard already confirmed
rows. The control uses the sequential-add guard in `InputQueue.tla`.

## Frozen queue repeat model check

The same launcher also projects a retained-agreed-frame freeze onto
`InputQueue.tla` through the separate `QueueFreezeObservedTrace.tla` adapter.
The scenario adds frames zero through two (`01`, `02`, `03`), freezes at the
earlier frame one, clears the production correction marker with `reset`,
issues an idempotent refreeze at frame zero, reads frame one and the first
disconnected frame after the cut (frame two), applies a delay change while
frozen, and reads earlier retained frame zero and later tail frame four.
Freezing before the latest added frame makes the frozen repeat distinguish the
agreed frame's `02` from the latest added `03`; production sets a tail
correction marker on this path, so the reset precedes the reads. The adapter
maps add, initial freeze and delay to `AddInput`, `FreezeAt` and
`SetFrameDelay`'s frozen branch, maps an accepted freeze while already frozen
to no state change, and maps `reset` to `ResetPrediction` when the model has
a pending mismatch and to no state change otherwise. Read checks compare every
byte and status against `lastConfirmedInput`, `ConfirmedInputAt` and the frozen
frame. A control changes the first disconnected-tail read to the latest added
value `03`; another treats the refreeze as re-seeding the value at frame zero;
a value-only control keeps the confirmed read status and substitutes the
earlier frame's sample. TLC must reject each at its exact transition.

The generated trace has eleven operations. TLC consumes all eleven observed
transitions (twelve distinct states), rejects the stale-value control at
transition eight, and rejects the refreeze-rollback and confirmed-read-value
controls at transition seven. Missing agreed cuts, production correction-marker
side effects beyond reset and hot-join reactivation remain outside this bounded
projection. The unit cases `test_input_queue.gd::frozen_delay` and
`::released_freeze_cut` additionally pin local earlier-cut, refreeze and
released-cut behavior.

```sh
python3 scripts/oracle/queue_formal.py --godot "$editor" --offline
```
