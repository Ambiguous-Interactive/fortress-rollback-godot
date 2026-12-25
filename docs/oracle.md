# Upstream and production session oracle

The development oracle executes the pinned Fortress public sync-test API.
It emits actual ordered save/load/advance requests and API errors. Rust remains
development-only. Godot independently executes the same scenario operations
through its shipped session engine, then compares complete generated requests.
The [P2P oracle](oracle-p2p.md) compares actual gameplay using an injected
protocol clock and scheduled deliveries. The [handshake oracle](oracle-handshake.md)
compares observed synchronization transitions, token relationships and events.
Together these executables supply the runtime evidence for
[V2](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/17)
and [V3](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/18).

## Reproduce

```sh
make test-oracle
python3 scripts/oracle/launch.py --godot godot
```

`--godot` takes a name on `PATH` or a path to the engine. A name that `PATH`
does not hold is resolved as a path, so `--godot /absolute/path/to/godot`
works too. The launcher resolves the engine before it installs the Rust
toolchain and builds the oracle, and the receipt names the executable that ran.

Use `--offline` after the pinned references, Rust toolchain and crates are cached.
The launcher validates source archive integrity and every extracted file before reuse.
Cargo uses the [committed toolchain pin](reference/pins.json) and lockfile.
The build disables upstream default and optional features. The upstream default
prediction window is eight frames.
Run separately with Godot 4.3 and current pinned 4.7.2. CI runs both.

The result directory contains exact scenarios, traces, process logs, mutants
and `receipt.json`. A failed attempt removes the previous success receipt first.
The development receipt records source, manifest, Cargo, Rust compiler and
engine identity, commit, dirty-worktree state and scenario and trace hashes.
The launcher records the Godot and Rust executable hashes and file identities
before their first call and checks them again before publishing success.
Each result parser rejects
duplicate JSON object fields before checking the record inventory.

## Scenario versions 1 and 2

All fields are required; unknown fields fail. `format` is integer 1 or 2 and
`upstream_revision` is the exact [Fortress pin](reference/pins.json).
`players` is 2–8; `input_width` is four bytes; `check_distance` and
`input_delay` are 0–7. `operations` contains 1–10000 ordered operations:

| Kind | Fields and behavior |
| --- | --- |
| `input` | `player` integer 0–255 and `bytes` eight lowercase hex digits; call `add_local_input` |
| `advance` | No other fields; call `advance_frame` and fulfill actual requests in return order |
| `events` | No other fields; drain the public event API |

Out-of-roster bounded handles are intentional negative inputs to the real API.
Missing local samples produce actual upstream errors. Unknown versions, empty
operations, empty/wrong-width bytes and stale revisions fail before execution.
JSON integers in this bounded schema are exact. Wide checksums use hex strings.

## Trace versions 1 and 2

The trace format equals the scenario format. The trace contains `format`, `upstream_revision`, the exact `scenario`, one
`operations` record per submitted operation, and `final_state`.
Operation records contain `index`, `kind`, `result` (`ok`/`error`), `error`
(null or the upstream Debug diagnostic), `frame_before`, `frame_after`,
`confirmed_frame`, `requests` and `events`.

`confirmed_frame` is null: public sync-test exposes no confirmed-frame getter.
The pinned sync-test event drain is empty. These are explicit observation gaps,
not inferred confirmation or fabricated protocol transitions. Error diagnostics
are pinned-source strings; a revision change requires a reviewed schema/fixture
decision before comparisons use them.

Each request contains `kind`, `frame`, `state_bytes`, `checksum` and `inputs`.
Save/load frame names `S(frame)`. Advance frame names the input frame and its
bytes/checksum describe `S(frame+1)` after simulation. Snapshot requests have
empty inputs. Advance inputs use ascending player slots with four-byte hex and
the actual `confirmed`, `predicted` or `disconnected` status.

`final_state` contains `frame`, `bytes` and `checksum`. Validators reject
missing/extra operations, wrong identities, impossible frame chains, loads
without saved bytes, wrong slot ordering, and mismatched canonical state.

## Independent game and controls

Version 1 canonical state is a little-endian signed32 frame followed by one unsigned32
accumulator per player. Each advance adds that player's little-endian unsigned32
input modulo 2^32. State includes every value influencing continuation.
Version 2 appends unsigned32 PRNG and pending-event state, seeded to 8173 and
zero. Each tick first updates the PRNG with `(rng * 1664525 + 1013904223) mod 2^32`.
Each accumulator adds its input, the previous pending event, and
`(rng & 255) * (player + 1)`, modulo 2^32. The next pending event is the weighted
sum of current inputs, `sum((player + 1) * input[player]) mod 2^32`.
All fields are restored; both extra fields influence subsequent gameplay.
Both formats run the same 28 roster, distance and delay scenarios. A neutral first tick
with two players encodes `0100000068000000d000000068004e6700000000`.

The diagnostic unsigned128 checksum has FNV-1a-64 in its low limb and the
bitwise complement in its high limb, encoded as 32 lowercase numeric hex digits.
This exercises unsigned values beyond signed64 without JSON number conversion.
It is a reference-game checksum, not a promised production checksum algorithm.

Rust saves owned game clones into upstream cells. GDScript starts independently
at `S(0)`, saves owned canonical bytes, restores only its own saved snapshots,
and simulates supplied request inputs. It never restores the oracle's claimed
state bytes. Every callback checks complete state bytes and checksum.
Python separately derives every frame's input and canonical state prefix from
submitted histories for the fixed corpus, accounting for initial neutral delayed
frames. A persisted temporal-permutation mutant retains the final sum but fails
the independent prefix check. Request agreement alone cannot establish correctness.

The corpus covers every player count 2–8, distance/delay pairs 0/0, 1/1, 2/2 and 7/7,
twenty successful frames, wraparound sums, distinct histories, missing-input
errors before and during rollback, recovery retries and invalid handles.
Each Rust trace, Godot game replay and production Godot session runs twice in
fresh processes. Four independent scenarios run concurrently by default;
`--jobs 1` selects serial diagnosis, with accepted bounds 1–8. Setup/build and
negative controls stay serial. Each scenario owns its logs and fixtures; final
receipts retain corpus order. Failed scenarios prevent successful receipt publication.
Production-session comparison validates its trace independently,
then compares every ordered request, input status, callback state and frame.
At distance one, Godot adds a SAVE before the rewind. The comparator requires
that SAVE to match the canonical boundary saved after resimulation in Rust.
The remaining requests must match in order. A control that removes the extra
SAVE fails at the first rewind. Other projections cover structured errors and
unavailable Rust confirmation. Error projection accepts only the pinned full
`InvalidRequestStructured { kind: MissingLocalInput }` diagnostic or
`InvalidRequestStructured { kind: InvalidLocalPlayerHandle { handle: PlayerHandle(H), num_players: N } }`.
`H` must match the submitted player in `N..255`, and `N` must match the configured
roster in `2..8`; unrelated messages containing variant names are rejected.
Six per-case mutants reject missing completion, operations or requests, changed
input status, unknown errors and changed final checksum. Separate game controls
reject request reversal and altered load bytes. Persistent mutants attack version/revision, empty operations/bytes,
unknown fields, handle bounds, altered state/checksum, load-state injection,
request reversal and missing operations. Process tests reject nonzero exits
with plausible output, timeouts, partial completion and stale success receipts.
The shared stateful game also runs through the public driver with deliberate
PRNG and pending-event restore omissions. Constant checksum collisions still
produce `DESYNC` at the first differing saved frame. An uninterrupted run checks
canonical bytes after every successful healthy step. Restore rejection is atomic.
Persistent process-mutation controls run separately for both format versions.
State/checksum controls must consume every request before their final comparison
fails; empty-work controls must fail scenario validation with zero requests.
The load mutant selects by kind, preserves frame/checksum consistency, and must
fail at that exact load's canonical state comparison.

## Bounded rollback model projection

The Rollback model check withholds one player's inputs for four frames, then
releases the original rows. The shipped external-input session must load
frame zero, resimulate all four corrected rows, advance frame four and
confirm through frame four. A second schedule starts from a confirmed
frame zero and withholds two different remote suffixes in sequence.
It must load frame one to repair one frame, then load frame three to
repair three frames and confirm through frame six.

```sh
python3 scripts/oracle/rollback_formal.py --offline --godot "$editor"
```

The checker uses the pinned `Rollback.tla` actions for accepted input, save,
load, advance, resimulation and confirmation. The upstream model has no
transition for recording a prediction. The wrapper records the predicted
byte from each speculative callback and leaves its confirmed flag clear.
The LOAD request selects both the observed start target and the load action.
The model has no save action during rollback. Historical SAVE callbacks
must refer to an existing modeled frame and leave the model unchanged.
Python checks the complete observed request and status sequences, including
canonical bytes and checksums, against the independent prediction and game
model. Two fresh Godot processes must pass for each schedule. Confirmed
callback bytes must also agree with uninterrupted original inputs.

The adapter records the cursor before LOAD and permits resimulation only
below that cursor. Exact-window recovery completes inside `ResimulateFrame`.
Shallower recovery invokes `CompleteRollback` at the recorded cursor before
the next fresh callback.

| Schedule | Accepted transitions / distinct states | Rejected transitions |
| --- | --- | --- |
| Exact window | 43 / 44 | Wrong LOAD target at 33 |
| Confirmed prefix | 58 / 59 | Wrong start target at 17, early completion at 19 |

The projection uses three players, binary input values, a four-frame prediction
window and cursor bounds of five and seven. TLC checks the upstream safety
invariant on both traces. The state counts come from those traces. Each trace
uses a terminal stuttering step and assumes no fairness. The TLA+ state omits
transport, input delay, capacity pressure, sparse saving and game snapshot
bytes. Nightly runs the same checks on both engine pins. The format 3 receipt
records these two cases, the delay-two case below and their control logs.

### Delay-two scheduling and ring reuse

[`DelayScheduling.tla`](../scripts/oracle/tla/DelayScheduling.tla) models one
local slot and two remote slots. Submitting at cursor N stages one sample
for frame N+2. Retrying that sample while N remains current returns the same
scheduled stamp. A different sample is refused and leaves the stage intact.
Remote receipts arrive in stamped order and can lead the cursor by two frames.
The first sample in each slot fills frames zero and one with neutral bytes.
The model predicts from each slot's latest actual, caps forward execution
using the minimum receipt frontier, and repairs from the earliest mismatched
applied frame. Repair alone preserves the local stage.

TLC explores all permitted operation interleavings with cursor 0 through 7,
receipt stamps 2 through 9, prediction window four, and one alternating byte
(1 or 2) per slot and stamp. Neutral padding uses 0. The free transition
relation also admits identical and conflicting retries. The check generates
8,809 states and exhausts 2,572 distinct states. The invariant checks the
submitted-to-scheduled mapping, startup padding, receipt lead, prediction
limit, rollback target bounds and the local bytes in every applied row.

The same launcher checks a longer observed path on Godot 4.3 and 4.7.2.
It receives remote frame two while the cursor is zero, repairs frame three,
then stalls at cursor sixteen with confirmation through twelve. Both the
accepted retry and the refused substitution are observed. The left slot's
late rows require a LOAD at thirteen while the right slot still blocks forward
execution. Matching receipts from the right slot release the stall. The last
advance moves the cursor to nineteen and confirms through frame eighteen.

| Delay-two check | Observation |
| --- | --- |
| Exact scheduling trace | 76 transitions, 77 distinct states |
| Changed scheduled stamp | Rejected transition 1 |
| Substituted accepted retry | Rejected transition 57 |
| Pinned rollback projection | 136 transitions, 137 distinct states |

The pinned model only accepts local rows at its cursor and remote rows at or
behind it. The projection holds scheduled values and future receipts until
those actions permit the stamp, including the final local row at cursor
nineteen. The receipt records one deferred input, the local sample stamped
for frame twenty, beyond the final cursor. The projection installs neutral
padding by the same rule, projects retries as stutters and compares the
confirmed prefix installed so far. The pinned actions check SAVE, LOAD, fresh advance, resimulation and
completion. The adapter retains an already recorded prediction during this
witness's resimulation. TLC checks the pin's type and safety invariants.

The runtime trace checks the capacity-nine input ring's replaced tags and
canonical bytes. Frames three and thirteen address the same slot in the
five-slot snapshot ring. Python independently checks each observed input
byte, status, snapshot byte and checksum against the deterministic game and
its uninterrupted confirmed history. Each engine runs twice in fresh
processes. The `delay-two/godot-trace.json` files can also be compared with
`cmp` across engine outputs. TLC tracks abstract histories up to its frame
bound. The runtime witness checks physical ring reuse, serialization and
checksums. The bounds cover fixed delay, sequential receipts
and no capacity pressure. Transport, delay changes, sparse saving, other
retry policies and fairness are outside the model.

## Bounded runtime prediction exploration

```sh
python3 scripts/oracle/prediction_exhaustive.py --godot "$editor" --output "$out"
```

In 400 schedules, both remote slots begin with no received input and release
independently on turns zero through four. Each slot releases its withheld rows
in frame order, then delivers one actual row per turn. The first two rows cover
every binary prefix per slot. Later rows are zero. A slot that waits until turn
four forces a stall before that turn's remote rows arrive.

In 100 more schedules, both remote slots confirm a distinct nonzero input at
frame zero. Each withholds its suffix until turns one through five, then either
repeats its frame-zero value or changes to zero. A turn-five release arrives
after the first attempt to advance frame four. If one slot releases changed
input during that attempt and the other still withholds its rows, the session
repairs the old frames and reports `PREDICTION_STALL` at batch completion.
The retry uses the same staged local sample. Each schedule completes five
frames while the local slot alternates between one and two.

The witness checks advance admission, batch completion, receipt frontier, earliest
rollback target, ordered SAVE/LOAD/ADVANCE callbacks and canonical game bytes.
An independent uninterrupted history supplies the confirmed prefixes. The
bounded state count projects each advance attempt onto the received and applied
input histories. It reaches 146 distinct states across 2,680 attempts, with
176 stalls without callbacks, four stalled attempts that repair history, and
485 LOADs. The callbacks include 284 advances with nonzero predicted input.
A matching late release advances without LOAD in 220 single-slot cases and 11
two-slot cases. Seven controls cover the stall code, confirmation frontier,
LOAD target, callback inventory, cold and warm prediction bytes, and a false
advance claim after repair. Each fails on its changed operation.

A separate 100-schedule profile repairs frame one, completes a confirmed prefix
through frame ten, then exhausts another remote cut. Immediately after frame nine,
tagged reads for all players require frame zero to be absent and frame nine to carry
its own original byte. The two tags address the same capacity-nine slot. The cut
starts at frame eleven. Each remote slot releases independently before advancing
frames eleven through fourteen, or after the initial frame-fourteen attempt stalls.
Each slot independently repeats its last actual byte or supplies a different byte.
Both slots resume on-time delivery after release. The run completes seventeen frames,
including two clean advances after recovery.
After the later release, reads also require the refilled slot to carry frame
fourteen and reject the evicted frame five for each player.

| Wrapped profile observation | Count |
| --- | ---: |
| Advance attempts | 1,736 |
| Distinct projected input-history states | 55 |
| Stalls without callbacks / stalls that repair history | 32 / 4 |
| LOAD callbacks (before / after ring reuse) | 100 / 76 |
| Advances with nonzero predicted input | 384 |
| Matching single-slot / two-slot releases | 60 / 4 |

The controls reintroduce the overwritten frame-zero tag and the evicted
frame-five tag, and substitute the full frame-one snapshot and its valid checksum
for the frame-eleven LOAD. The snapshots address the same index in the five-slot
history. All three faults fail on the changed operation. All 100 schedules verify the original
canonical prefix before reuse and the corrected continuation after the later cut.

A third profile runs the same 100 wrapped schedules with input delay two.
Local samples submitted for frame N are scheduled at frame N+2. The
first stamped receipt at frame two fills each remote queue's preceding
rows with neutral input. The early repair loads frame three. Later
corrections load frame thirteen in the same five-slot snapshot history.
The witness reads each neutral row after prefill and both old tags before
overwrite. It checks the replacements after ring reuse and compares every
canonical request byte and input status. The profile observes 1,936 advance
attempts, 57 projected states, 36 stalls and 176 LOADs. Six controls check the
scheduled frame, local and remote prefill, stale snapshot and both evicted tags.

Nightly runs each profile twice in fresh processes on each Godot pin and
compares every observation with the independent expected trace. The output
contains the schedule bundles, full observed traces, engine identity and a
format 2 receipt. Use `cmp` on the two pins' `godot-traces.json`,
`wrapped-godot-traces.json` and `delayed-godot-traces.json` files for direct
comparisons. The external-input session uses a four-frame window and capacity nine. Recovery
assumes the scripted release and one actual row per slot per turn after release.
Network transport, indefinite loss and delay changes are outside this bound.
The pinned TLC trace checks above retain their own configuration.

## Bounded pacing and aggregation models

[`pacing_formal.py`](../scripts/oracle/pacing_formal.py) checks actual Godot
pacing observations against the pinned `TimeSync.tla` and
`FrameAdvantageAggregation.tla` models and executes the pinned aggregation
configuration directly.

```sh
python3 scripts/oracle/pacing_formal.py --offline --godot "$editor" --output "$out"
```

The unmodified `FrameAdvantageAggregation.tla`/`.cfg` pair completes with
900,877 states generated, 26,244 distinct states, zero queued and exit 0. A
controlled fold mutant that removes the `handleConnected` guard so disconnected
endpoints contribute is rejected with exit 12 and exactly
`Error: Invariant FoldMatchesMaxSemantic is violated.` (471 generated, 230
distinct, 215 queued), with no parse or tool error. The receipt records the
module, config, mutant and log digests. Python tests in
[`scripts/oracle/test_pacing_formal.py`](../scripts/oracle/test_pacing_formal.py)
cover the strict outcome parser, mutant anchor and mocked run sequence.

The observed runtime check projects one five-player, two-remote schedule
(handles [2,3] and [4]; estimates -16..16, window 2) through
`PacingObservedTrace.tla`, which instances the pinned fold and checks
`FoldMatchesMaxSemantic`. TLC consumes 69 transitions (70 distinct states,
zero queued); the floor-negative, include-retired and early-recommendation
controls reject at transitions 1, 68 and 65. The adapter's `NULL_REC=0` and
held `lastRecommendation=0` are outside the configured 3..16 emittable
recommendation range; the adapter checks the advice threshold and cooldown.
Bounds: the model abstracts windows to averages, allows per-handle partial
disconnection not exercised by Godot's whole-endpoint retirement, and the
runtime trace does not replay the model's own `SetAverage`, `SetConnectedCount`
or `RecommendWait` transitions. Nightly runs the check on Godot 4.3 and 4.7.2.

## Registered upstream controls

`docs/reference/INVENTORY.md#formal-and-allocation-applicability` registers four
pinned expected-failure configurations. `formal_controls.py` runs each against
its own module with the reviewed TLC jar and requires the named counterexample:

```sh
python3 scripts/oracle/formal_controls.py --offline
```

| Configuration | Required counterexample |
| --- | --- |
| `SyncHandshakeV1_HandlersDisabled.cfg` | `Temporal property EventuallyBothSynced was violated.` |
| `ChecksumBasis_BasisBlind.cfg` | `Invariant NoPermanentFalseNegative is violated.` |
| `CoordinatedPeerDrop_ImmediateMin.cfg` | `Invariant ConfirmedHistoryImmutable is violated.` |
| `CoordinatedReadyDigest_ProvisionalCounts.cfg` | `Invariant LockedDigestAuthorized is violated.` |

Each row also runs a passing companion configuration on the same module, because
a violation legitimately stops the breadth-first search early: only the
companion proves the jar reached a complete state graph instead of dying during
analysis. A companion that reaches no states at all (an unsatisfiable `Init`
prints a normal clean completion over zero states) is rejected as vacuous rather
than counted as exhausted. The launcher requires the registered property to be
the run's only column-zero violation, with its own TLC exit code (12 for an
invariant, 13 for a temporal property), and no parse, analysis,
clean-completion, tool-failure or timeout line. Any other column-zero `Error:`
line fails closed except TLC's counterexample banner. A requirement that merely
has to appear somewhere would let
a second, unrelated failure — or the expected text quoted inside another
case's counterexample dump — satisfy it. Every registered module,
configuration and positive model must also match the reviewed digest in
`docs/reference/parity-ledger.json#inventory.files`; a neutralized `FIX_MODE`
that still fails its property would otherwise pass. That binding catches an
accidental or lone edit, not a change that rewrites the ledger in the same
commit: the ledger is a reviewed, tracked file like any other, so co-editing it
is a diff a reviewer sees, not a gate. A control that stops failing fails the
gate rather than passing silently. The
pinned `specs/tla` tree is copied to scratch first, so TLC's `_TTrace_`
exploration artefacts never touch the verified upstream sources.

The launcher also verifies four registered positive models, each against its
own pinned module in its own output directory and metadir:

| Positive model | Module | Bounds and checks | Verified TLC result |
| --- | --- | --- | --- |
| `SyncHandshakeV1Mismatch.cfg` | `SyncHandshakeV1.tla` | Fair delivery, two peers, mismatching config, max network 2. | Exit 0; 8,508 generated, 4,320 distinct, zero queued. |
| `TimeSync.cfg` | `TimeSync.tla` | Two isolated peer windows, window 2, max frame 3, advantage -1 to 1; convergence property disabled. | Exit 0; 7,978,177 generated, 104,976 distinct, zero queued. |
| `InputQueue.cfg` | `InputQueue.tla` | Queue length 3, max frame 4; `SafetyInvariant`. | Exit 0; 1,067,942 generated, 56,540 distinct, zero queued. |
| `Rollback.cfg` | `Rollback.tla` | Max prediction 1, max frame 3, two players; `SafetyInvariant`; liveness disabled. | Exit 0; 29,226,602 generated, 1,796,835 distinct, zero queued. |

Every positive model must exit 0 with a clean completion, no column-zero
`Error:` line, zero queued states and a non-empty distinct state graph; parse,
tool, timeout, violation, unclassified error, nonzero-exit and zero-state
outcomes fail closed. Early-stop negative-control state counts vary with TLC
worker order and are not fixed expectations. Each model binds
its reviewed config and module digests from
`docs/reference/parity-ledger.json#inventory.files` and follows the same
metadir and fail-closed outcome rules as the controls and their companions. The
receipt records each model's `verified`
verdict, exit code, distinct state count and config, module and transcript
digests under `positive_models`. Deterministic tests in
`scripts/oracle/test_formal_controls.py` pin the registration, reviewed digest
binding, unique output directories and metadirs, missing or mutated input
refusal before TLC starts for every model, and the fail-closed outcomes without
invoking Java.

The check runs in the Nightly model job on both pins, like the other pinned
model checks. It is not part of `make test-oracle`: that tier is the fast,
tool-free negative-control run and must not need Java or the verified upstream
tree. `make formal-controls` runs it on demand, and
`test_model_executables_stay_out_of_the_fast_tier` pins the split.

## Remaining requirements

This launcher compares the two actual sync-test implementations. The separate
[P2P oracle](oracle-p2p.md) exercises explicit time and packet delivery,
compares protocol observations, and shrinks the first divergence.
[Follow-up #59](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/59)
records completed P2P timing and delivery evidence for V2 and V3.
Browser and advanced-feature qualification have separate gates.

The corpus observes missing-input errors and recovery retries through the real
API, including after rollback begins. Other error/recovery classes need their own
upstream witnesses. The adapter rejects violated save/load boundaries; it does
not normalize away missing requests or substitute game state.
