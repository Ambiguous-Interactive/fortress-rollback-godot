# Replay session applicability

Run `make replay-probes GODOT=/path/to/pinned/godot` to compare the actual pinned
Rust `ReplaySession` and both shipped `FortressReplayPlayer` interfaces.
CI runs both engine pins. The receipt and raw logs go to `.cache/reference/results/replay/`.

The probe invokes public APIs from the Fortress source selected in
`docs/reference/pins.json`. The current reviewed revision is
`25e8020d1a5fd40c4f16b37f97b5ec5329a8566d`. Historical version-2 recordings retain
their `d124c890` source identity. The receipt identifies the source used for
each run. The current source implementations are in
[`src/sessions/replay_session.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/replay_session.rs)
and [`src/replay.rs`](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/replay.rs).
This is gameplay replay applicability, separate from network fault-trace replay.

## Observed contract

| Boundary | Pinned Rust | Godot |
| --- | --- | --- |
| Initial frame | Last advanced frame, initially -1 | Next frame to simulate, initially 0 |
| Input playback in this corpus | Recorded order, all statuses `Confirmed` | Same order, all statuses `CONFIRMED` |
| Unvalidated playback | One advance request per frame | One simulation callback per frame |
| Validated playback | Save request before every advance, even without a recorded checksum | Save callback only when a recorded checksum exists |
| Checksum domain | `u128` | 16 owned bytes; probe maps Rust `u128` to little-endian bytes |
| Mismatch | `ReplayDesync` event; continues advancing | `DESYNC`; stops before the mismatching advance |
| Last pre-input mismatch | Event drain after completion resolves pending validation | Checked before the final advance |
| Post-input terminal state | No recorded checksum for boundary N | Optional v6 checksum requires a final SAVE at N, without another ADVANCE |
| Completion | True after the final advance; another advance errors | v4/v5 complete after the last ADVANCE; validated v6 completes after its terminal SAVE |
| Empty replay | Complete immediately; advance errors | v4/v5 complete immediately; validated v6 checks initial boundary 0 first |

Godot callback playback dispatches the same ordered requests exposed by
`FortressReplayPlayer.configure_expert`, `begin_advance` and `complete_request`.
The probe dispatches the expert requests separately from callback playback.
Both paths must match independently computed ordered requests and state bytes.
The expert interface uses the live session
[batch and request types](session.md); validation keeps the Godot policy above.
These differences are explicit expectations; the comparator excludes no
requests, events or frame observations.

## Evidence boundaries

The 63 scenarios retain the two/eight-player zero, one and seven-frame controls,
then exercise every supported count from two through eight players for 64 frames.
Each full-roster workload runs unvalidated playback, sparse checksums and an
interior mismatch at frame 32 after a checksum-free frame. Rust must report that
exact event and continue; Godot must stop before simulating input 32. The
receipt requires all 21 long workloads independently of corpus generation;
missing workloads, missing players or shortened playback cannot qualify.
This gate checks the observed request frames independently of generated expectations.
Sparse Rust playback must save all frames from 0 through 63.
Sparse Godot callback and expert playback must save exactly the even input frames.
Version 6 also saves terminal boundary 64 before reporting completion.
The interior Godot mismatch must save frame 32 after advancing unchecked frame 31,
then stop without advancing frame 32. Every request must appear in frame order.
Disabled validation, fully populated checksums and a checked predecessor cannot qualify
as these sparse workloads.
Seed `4294967295` exercises unsigned input/state boundaries. Ordered integer
updates include a PRNG state and pending value in canonical 16-byte snapshots.

Eight additional 64-frame workloads use `ReplaySession<u8>` and `ReplaySession<u16>` from the selected source,
with two/eight players and sparse checksums or a frame-32 mismatch. Values exercise each width's full range.
All three Godot file versions and both playback interfaces must report the decoded width and original canonical history.
An actual high-byte edit in a 16-bit sample must stop every Godot path at frame 32 with `input_digest`.
The source controls reject unsupported widths and values outside the selected input type.
The receipt binds these workloads separately from the original 32-bit acceptance inventory.

Python generates original inputs and independently computes every canonical
state boundary. Rust consumes the original rows; Godot decodes independently
packed version-4, version-5 and version-6 FRRP files. The observed decoded version must
match each workload; substituting current files cannot qualify legacy playback.
Actual save/advance callbacks, player statuses,
events, completion and failure frames must match their full expected traces.
Comparisons validate exact fields and numeric types before comparing values.
Both engines run in two fresh processes with identical results. Every scenario
runs through callback playback and separately through `configure_expert`,
`begin_advance`, batch consumption and `complete_request`: 378 Godot observations
against 63 pinned Rust scenarios. The corpus uses confirmed player statuses;
Godot's finalized disconnected-status playback has separate deterministic
coverage in `tests/unit/test_replay_drop.gd`. This comparison does not establish
upstream status-sensitive recording parity. The upstream `Replay<I>` stores
input vectors, and `ReplaySession::advance_frame` assigns `InputStatus::Confirmed`
to every recorded input. Disconnected-status preservation is a Godot format
extension.

Every frame of the version-5 or version-6 file carries the digest of its input bytes and
player statuses. Version 4 retains its byte-only digest and defaults every
player status to `CONFIRMED`. Those digests are a Godot-side integrity extension. The selected upstream session owns the
input history and stores no such digest, so the corpus compares only the
upstream-owned behaviour and never claims parity for the digests.

Twelve paired terminal workloads cover zero, one and seven inputs with two and eight players.
Matching v6 terminal checksums require one final SAVE. A mismatch confined to the terminal checksum
must fail at boundary N after every input has run, while historical versions truthfully complete
without that evidence. The Rust adapter remains unchanged and has no post-input terminal checksum;
this is a Godot recording extension, independently calculated from the original input rows.
The separate terminal acceptance gate rejects omitted/reordered final saves, wrong final boundaries,
false completion, missing workloads and duplicate observations, even when generated expectations agree.

Negative controls mutate intermediate state while preserving the final result,
input status, frame convention, numeric type, missing/invented events and a
checksum-absent upstream save, suppressed interior mismatch and omitted middle player. Each
must fail at its independently named boundary. Six expert-only controls remove
saves, duplicate advances, alter request frames, change intermediate state or
player statuses, and advance after a failed save. Callback observations stay
unchanged in the expert-only controls. Separate controls also move the callback
or expert interior failure frame from 32 to 33. The mismatch scenarios corrupt
actual encoded checksum bytes and require Godot to stop before simulation.
Separate process controls reject oversized Rust/Godot bundle files and empty
or excessive Rust case inventories. Legacy controls substitute each interface's
decoded format, change a callback input status and omit an expert save request.
A real process control replaces the v4 bytes with valid v5 bytes and
requires rejection at the format identity boundary.

Receipts bind authored sources, verified engine archive bytes, oracle binary,
scenario files and the pinned source/lockfile identities. The launcher captures
both executable fingerprints before observation, including file identity and
SHA-256, and checks them again before publishing. It records the Cargo and
Rust compiler versions and the selected adapter feature. Both runtime and
control result decoders reject duplicate fields before comparison. A failed
attempt removes its prior success receipt and retains raw logs.

This playback corpus does not establish recording parity; the separate
[recording comparison](#actual-recording-applicability) qualifies all-local exports.
Neither comparison establishes file interchangeability, snapshot seek acceleration or network-fault replay.
Native/browser gameplay replay evidence remains in the
[ownership experiment](experiments/buffer-ownership.md) and
[online example](online-example.md#record-and-download-a-replay).

## Dropped-player recordings on native and Web

The ownership witness also runs `test_replay_drop.gd` on both pinned native
engines and their exported Chromium builds. It records changing inputs, freezes
a departed slot below a receipt-staged tail, repairs predicted or actual rows,
then serializes and decodes the finalized version-5 or captured version-6
recording. Callback and expert playback must match every original
status-sensitive canonical boundary; the complete native and browser records
must be identical. A failed repair must keep its uncorrected tail private.

`two_cut_drops` (258 assertions per repeat) records a three-player session:
local slot 0 stays confirmed while remote slots 1 and 2 freeze at certified
cuts 2 and 4 with distinct retained and certified values. Repair through the
earliest cut must publish both disconnected tails without overwriting slot 1's
earlier frozen tail. Terminal capture after the last freeze must round-trip
byte-identically as version 6, and callback plus expert playback must match
independent canonical state at every boundary while validating every pre-input
and terminal checksum. Tail input rewrites without a rebuilt digest must stop
with `input_digest` at boundaries 3 and 5; status rewrites with rebuilt digests
must stop with `state_checksum` at boundaries 4 and 6. Slot 1's corruption must
fail before slot 2's tail begins.

These cases qualify Godot playback of finalized disconnected statuses. They do
not establish upstream status-sensitive recording parity. The ownership runner
also supports the same complete replay inventory under pinned Firefox through
`--web --browser firefox`, with exact native/browser record comparison and
both control rounds for each engine pin. Firefox CI declares each partition's
inventory and identifies the browser from the executed test.

The WebKit replay command exercises the same production replay suites and
download checks on both pinned Godot exports. Run it after installing the
[pinned headed WebKit bundle](signalfish-webrtc.md).

```sh
xvfb-run -a python3 scripts/reference/ownership_probes.py --web --browser webkit --suite-part replay
```

The nightly job runs both phases per pin. The receipt binds the WebKitGTK
executable and runtime digest and compares the full selected native and Web
results. It includes corrupted-input and checksum controls plus the viewer's
download and re-import checks. Physical Safari and other cross-platform release
gates remain in #45.


## Encoded donor-recovery recording witness

`test_peer_drop_replay.gd` extends the real encoded three-peer donor fixture.
One case requires the coordinator to recover a missing original target row from
the other survivor. A second case uses six player slots, loses one history chunk,
and delivers its retry after its successor. Both survivors certify cut eight,
continue through input eleven, and finalize/capture boundary twelve without a
new local sample. The game makes disconnected status affect canonical state.

A third case runs five distinct peer endpoints under a fixed seed, 20-frame
lossy/reordered schedule. The target peer leaves gracefully after frame eleven;
the initiator misses the target's final input and receives donor backfill while
all four survivors certify cut eleven, repeat the frozen cut input afterward,
continue through frame nineteen, and finalize/capture boundary twenty without a
new local sample. Every survivor's actual serialized recording passes the
production decoder and byte round-trip; callback and expert playback compare
every boundary with an independently summed original-input/status history,
including the disconnected suffix. Pre-cut byte and disconnected-status rewrite
controls on a decoded survivor recording must fail at their owning boundary.

A fourth case runs all eight supported peer endpoints under a fixed seed,
16-frame lossy/reordered schedule with 516-byte inputs. The target peer leaves
gracefully after frame nine; the initiator misses the target's final input and
receives donor backfill while all seven survivors certify cut nine, repeat the
frozen cut input afterward, continue through frame fifteen, and finalize and
capture boundary sixteen without a new local sample. Every survivor's actual
serialized recording passes the production decoder and byte-identical version-6
round trip; callback and expert playback compare all 17 boundaries with an
independently summed original-input/status history, including the disconnected
suffix. Pre-cut byte and disconnected-status rewrite controls on a decoded
survivor recording fail at boundaries nine and eleven respectively.

Each survivor's actual serialized recording passes the production decoder.
Callback and expert playback compare every boundary with an independently
summed original-input/status history, including the captured final state.
Controls corrupt the last input, change a disconnected status while rebuilding
its input digest, and corrupt the terminal checksum. They must stop at boundaries
eleven, ten and twelve respectively, with the exact input/state comparison.
The native runner and ownership inventory include all four cases.

Run `make test-focus SUITE=res://tests/unit/test_peer_drop_replay.gd` with either
pinned engine. These cases establish scoped Godot recording/playback acceptance
through the production drop barrier and donor packets. They do not compare the
pinned upstream recorder, qualify physical network departure, exercise queue
wrap, or close the broader #45 recording and platform release gates.

## Final-boundary captures on native and Web

The ownership witness runs `test_replay_terminal.gd` and `test_replay_terminal_recovery.gd`
on both native pins and exported Chromium. Explicit capture uses a real bounded SAVE of the finalized
live prefix. Coverage includes empty/one-frame/capped recordings, staged samples, matching and
mismatching late input, corrected drop bytes/statuses, callback failure, overflow, cancellation and reentry.
Paired games diverge only on the last simulated input: historical files lack final evidence;
v6 fails at boundary N with expected/actual checksums. Checkpoint navigation and paused/expert
validation recheck the boundary without advancing input or duplicating checksum counts.
Capture at the recording cap preserves that original prefix; a later live state cannot replace it.
The API deliberately refuses capture until the entire simulated prefix is finalized, and does not
capture stopped peers or invent missing state. See the [capture contract](integration.md#capture-the-final-replay-state).

## Actual recording applicability

The same `make replay-probes` gate now calls the unchanged pinned
`SessionBuilder::with_recording(true)` and `P2PSession::into_replay()` APIs.
An all-local roster removes transport timing from this recording comparison.
Every supported roster from two through eight players runs zero, one, seven and
64 advances, with input delays zero and two and prediction windows zero and two: 112 cases.
The original 56 prediction-window-two workloads remain unchanged. Two explicit
56-case process partitions preserve the standalone executables' 64-case limit.
The same original samples drive a production Godot `Session` through its driver.
Both implementations serialize and decode their own resulting recordings, then
play those decoded histories through the actual replay sessions. Files remain
format-specific; the test does not convert Rust files into FRRP.

Python independently computes all original delayed rows, every canonical state,
the complete ordered original SAVE/ADVANCE request stream, exported metadata counts and checksum availability.
Original records retain every applied input value and status, every saved canonical state and
every post-advance state. Separate save and advance summaries cannot replace this ordered evidence.
It compares exact observations without excluding the source/product differences:

| Recording boundary | Pinned Rust | Godot |
| --- | --- | --- |
| Prediction two, before two advances | Empty recording | All completed, finalized inputs |
| Prediction two, after N advances, delay zero | N−1 recorded inputs | N recorded inputs |
| Prediction two, N≥2 advances, delay two | N+1 recorded inputs, including future input | N simulated, finalized inputs |
| Prediction two, delay-zero state checksums | Every exported pre-input boundary | Every exported pre-input boundary |
| Prediction two, delay-two state checksums | Initial boundary only in this workload | Every exported pre-input boundary |
| Prediction two, first save request | Two saves of boundary zero | One save of boundary zero |
| Lockstep, saves and recording checksums | No original SAVE; no recorded checksums | Same |
| Lockstep, N advances, delay zero | N recorded inputs | N recorded inputs |
| Lockstep, N≥1 advances, delay two | max(3,N+1) recorded inputs | N simulated, finalized inputs |

The source records confirmation before adding the current local samples and
before application save requests execute (`p2p_session.rs`, lines 3089–3134
and 3151–3175). Its receipt frontier can include delayed inputs beyond the
simulated state. Newly recorded future rows consequently have no saved checksum;
recording does not retroactively fill it. Godot exports only finalized simulated
history and captures completed-save checksums. Neither implementation's missing
checksum is treated as evidence of validation. The complete decoded recording is
replayed, including the source's future rows, against independently computed
states; every callback, event, completion and failure observation is compared.

Lockstep exercises a separate source scheduling boundary: confirmation is read
before local input insertion. With delay zero, each source frame requires one empty
attempt followed by its ADVANCE. With delay two, only the first attempt is empty.
Godot advances each all-local frame immediately. The adapter retains each frame's
original sample across empty source attempts, limits attempts to twice the target
advance count, and fails unless the target state is reached. Every attempt records
the actual before/after frame and ordered request kinds; empty batches cannot be
discarded or mistaken for completed gameplay. Both original gameplay histories and
their decoded replay histories match independent delayed-input states. Lockstep's
checksum-free recordings make no state-verification claim.

The receipt retains these recording observations, the 112-workload inventory and
40 paired controls. The controls remove a player, reorder inputs, change checksum
availability, shorten history and corrupt intermediate original/playback state. Additional original-request
controls change an applied input or status, corrupt saved canonical bytes, reorder SAVE/ADVANCE
and omit a SAVE while leaving exported playback untouched. Unexpected LOAD callbacks
remain in the observed request stream, including a restore that preserves canonical state.
Lockstep controls separately omit a service attempt, invent a recorded checksum,
alter an original input and claim a premature final service boundary, on both
runtimes with each delay. An independently required workload inventory rejects
removing the entire lockstep partition even if generated expectations agree.
Standalone Rust and Godot processes reject an oversized recording workload and decimal, exponent
and boolean tokens in every integer field, beside valid integer-token recording controls.
They also reject duplicate literal and escaped spellings of every recording field. Valid escaped
keys, spacing and punctuation inside string values remain accepted. The standalone inventory
contains 108 rejection controls across Rust and Godot. Number controls also reject leading zeros,
positive signs, negative values and negative zero in unsigned fields, plus malformed integer/decimal/exponent
spellings. Ordinary zero and bounded integer controls remain accepted. This validates key identity and
number spelling at the observer boundary; it does not claim a separate strict JSON parser.
Both runtime observations run twice in fresh processes under the existing
source/tool identity and minimum/current engine gates.

This qualifies all-local recording and sequential playback at prediction windows
zero and two. Broader remote confirmation, rollback/drop recording, recording
browser source comparison and the
remaining cross-platform release gates retain separate acceptance. It does not
claim complete upstream recording parity or file interchangeability.


## Extract a recording while gameplay continues

The same source-bound gate also invokes `P2PSession::take_replay()` midway through
56 all-local workloads. Every roster from two through eight players runs seven
and 64 advances, input delays zero and two, and prediction windows zero and two.
Extraction occurs after three or 32 completed advances. Gameplay then continues
to the original target with every original callback and canonical state compared
against independently calculated delayed inputs. The observer retains empty
lockstep service attempts too; a reported final frame alone cannot qualify.

Both source revisions disable recording after `take_replay()`. A second extraction must return the structured
`NotSupported` error. Godot's `Session.replay()` deliberately returns an owned
snapshot without disabling recording. A later Godot export must contain the
complete finalized simulated history, serialize/decode successfully, and replay
through the actual callback player against every independently computed state.
The initial export retains each runtime's recording-frontier and checksum rules
from the table above; their different extraction policies are not projected away.

Both observers decode the early recording immediately, retain both the original
export and that decoded object while gameplay continues, and compare their bytes
again afterward. Playback uses that retained decoded recording. The gate checks
every input, checksum presence, save/advance record and state boundary, not just
a successful extraction or final checksum. Both engine pins run twice in fresh
processes. Twelve paired negative controls alter continuation, retained-byte
stability, second-extraction behavior, early input, later original save state,
later Godot input and later Godot playback. Missing workloads and malformed
result versions fail separate acceptance tests.

This qualifies continuing all-local extraction and its explicit source/product
difference. Broader remote confirmation, correction/drop recording, browser source
comparison and the remaining release matrix remain open in #45.

## Remote confirmation and corrected recordings

The source-bound `replay-probes` gate also runs two actual pinned P2P sessions
through owned in-memory protocol-message sockets. Both players submit changing unsigned
32-bit inputs, advance nine frames, and deliver accumulated traffic after
rounds 1, 3, 5 and 7. Each endpoint must execute LOAD at boundaries 0, 2, 4 and
6, replay both corrected inputs, and continue with its next original sample.
The Godot observer uses the production raw `Session.receive_input` boundary;
it does not claim a second wire-protocol comparison. It injects the same
original remote rows at the same declared rounds.

Independent Python expectations calculate every original SAVE/LOAD/ADVANCE,
applied value/status, canonical snapshot and post-advance boundary. Both
runtimes export eight finalized rows, serialize and decode their own formats,
and play the decoded object through the real replay API. The ninth speculative
input stays outside the recording. Both engine pins run each workload twice in
fresh processes. A paired neutral-input workload keeps the same delivery
schedule but causes no misprediction: it must have no LOAD and no source replay
events. Withholding all receipts must fail at the prediction bound rather than
publish a success receipt. Twelve additional controls reject omitted correction,
altered original input/state, altered recorded rows/checksums and corrupt playback.
A duplicate-receipt control preserves all neutral gameplay evidence while requiring
the measured delivery count to reject the extra successful calls.

The historical `d124c89080004d96971a629bb0427056ee1805e3` recording retained
the first speculative checksum at odd boundaries 1, 3, 5 and 7. The actual
source playback emitted `ReplayDesync` at each of those boundaries because
the recording already contained corrected original inputs. Historical validation
requires those events and their checksum pairs. The reviewed source `25e8020d`
refreshes checksums from corrected saved-state cells
after executing the correction requests. Each decoded checksum in this workload
then matches the independent original history and every playback event list is
empty. The neutral workload continues to require zero corrections and zero
playback events. See the historical
[checksum discrepancy](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/253)
and the [upstream checksum repair](https://github.com/wallstop/fortress-rollback/pull/381).

The same gate retains those nine-frame cases and adds paired 257-frame changing-input
and neutral-input runs. Each endpoint advances beyond two default 128-row queue capacities,
executes every declared service turn, and exports exactly 256 finalized rows. The final speculative
row remains private. Changing inputs require all 128 corrections at even boundaries 0 through 254;
the neutral control requires no correction. Both decoded exports then run through actual replay.
Every original request, input/status, saved byte and resulting state remains independently compared,
including the history on both sides of queue reuse. Ten additional controls remove the correction
at boundary 128 or change the original input, exported input, playback state or delivered count after reuse.
Each must fail at its named observation; the short corpus cannot satisfy the long-run acceptance gate.
The source's default 60-frame checksum schedule contributes two additional reports at delivery
rounds 63, 123, 183 and 243. Exact delivery counts retain that traffic; it is not disabled or ignored.
Both pins run every mode twice in fresh processes. This extends the existing two-peer delivery cadence;
it does not qualify coordinated-drop recording or browser source comparison.

### Asymmetric delivery and final recovery

The gate also runs changing and neutral 257-turn histories with different remote
prefixes: endpoint zero receives every two turns, while endpoint one receives every
three. This requires 128 versus 85 forward-step corrections. The independent history
checks every original callback, applied status, saved byte and exported row across two
default queue capacities. Socket delivery counts include actual INPUT, ACK and periodic
checksum traffic; checksum reports reach both endpoints at turns 65, 125, 185 and 245.

After turn 256, the fixture delivers the final missing originals without submitting
another local sample. Godot's actual `Driver.recover()` repairs one versus two pending
frames, stays at boundary 257, and exports all 257 canonical rows. Each decoded export
then validates through production playback. The neutral control has no correction.

The reviewed source calls `P2PSession::recover_confirmed_inputs()` with no new
local sample. Endpoint zero loads boundary 256 and endpoint one loads boundary
255. Each replays through boundary 257 using the original confirmed inputs. Both
endpoints report receipt and confirmation through frame 256, retain the original
final input row, and export all 257 rows. Their decoded histories match every
original state and checksum, with zero `ReplayDesync` events. The neutral control
returns no LOAD. A repeat at the same boundary issues only the current-state SAVE.
Withholding the final asymmetric delivery fails the final-input read for both
changing and neutral workloads. Before returning that error, the source observer
serializes, decodes and plays each incomplete export. Each export must stop at
its independently computed received prefix of 256 versus 255 rows. Neither
recording contains frame 256.

With historical revision `d124c890`, the final poll receives the
original inputs, then `advance_frame()` returns `MissingLocalInput` without new
callbacks. Actual `into_replay()` exports 256 versus 255 rows with 128 versus
170 playback mismatch events. The historical launcher still requires these
counts and exact transcripts when built against that archive.

Ten mutations reject a symmetric history relabeled as asymmetric, omitted corrections,
missing final delivery, altered post-wrap exports and corrupted decoded playback at
specific diagnostics. An actual withheld-receipt control lets endpoint zero advance to
frame five while endpoint one stalls at its four-frame prediction bound. Both engines
run each changing/neutral workload twice with source/tool fingerprints and bounded
processes. The source recovery witness uses in-memory sockets and fixed membership.
Coordinated drop, browser transport and the remaining #45 release checks have
separate witnesses.

The asymmetric gate also copies the actual Godot observer three times and changes one
serialized byte at frame 129 before production decoding. An altered input keeps its
original digest and stops playback before that frame's SAVE or ADVANCE. Changing one
finalized status from confirmed to disconnected also retains the original digest;
the complete decoded status matrix must show exactly that change, and playback stops
before SAVE or ADVANCE. An altered recorded checksum reaches SAVE and then stops before ADVANCE. All three report DESYNC
at boundary 129, retaining the exact original canonical state. The validator checks
the complete original file, including configuration, neutral input, every metadata field,
rows, statuses, checksums and input digests. Engine metadata comes from an independent
query of the verified executable. It then checks the single-byte
encoded difference, all decoded rows, and the complete truncated playback transcript.
This exercises real decoding and playback; the earlier JSON mutation controls remain.
An unchanged asymmetric recording supplies the green control. Forged byte evidence,
extra mutations and playback that continues cannot qualify these controls.

### Final evidence after asymmetric recovery

Separate changing and neutral asymmetric workloads call the production final-boundary
capture after recovery, without submitting a new local sample or advancing input.
Each endpoint exports all 257 original rows as version 6. The independent original
history requires one final SAVE at boundary 257, the exact terminal checksum, and
successful decoded playback through that final SAVE. Godot 4.3 and 4.7.2 each repeat
both terminal workloads with complete callback and delivery inventories.

A copied observer changes exactly one byte in the final serialized checksum for endpoint
one. The control independently reconstructs the complete original file and requires all
257 inputs to play before DESYNC at boundary 257; no further ADVANCE is allowed.
The endpoint zero control remains healthy. Godot terminal capture validates
boundary 257 separately from the upstream recording, which stores checksums on
its input rows through frame 256.

### Repeated prediction stalls and resumed recording

The remote gate also repeats changing and neutral 257-frame histories while endpoint
zero receives every two service turns and endpoint one receives every five. Both
endpoints reach their four-frame prediction bound repeatedly: 285 versus 286 service
attempts include exactly 28 versus 29 stalls and 257 actual forward advances each.
Samples follow the simulation frame, so retrying a stalled frame preserves its original
input instead of substituting the later service turn's input.

The independent model retains every empty/stalled attempt, ordered callback, applied
input/status, original canonical boundary, receipt and exported row through more than
two default queue capacities. Rust sends a newly queued local input even on its first
stalled call; the Godot injected-input fixture delivers completed original rows.
The model preserves these different receipt policies and Rust's extra stalled SAVE
requests. It derives actual source INPUT/ACK/checksum traffic from the serviced frames
and prior confirmation; it does not repeat the earlier fixed-cadence message totals.

Changing histories require corrections at both endpoints after queue reuse. Godot
and the reviewed source `25e8020d` recover at boundary 257 and validate all
257 decoded rows. The source already received input 256 before the final
drain. Its changing workload still needs a LOAD at boundary 255 on endpoint zero.
Endpoint one and both neutral endpoints need only the boundary SAVE. The historical
revision `d124c890` exports 255 versus 256 rows with 113 versus 144 playback
mismatch events.

Eight mutations reject omitted stalled attempts, resampled originals, changed post-wrap
exports and delivery counts at their declared diagnostics. Actual withheld-delivery
processes stop endpoint one at frame four while endpoint zero reaches five. A separate
copied Godot observer deliberately resamples by service turn and must refuse the changed
retry; the unchanged frame-based workload is its green control. Each workload runs twice
on both engine pins. This source comparison covers stalled service and recovery
in memory. Transport send refusal, coordinated drop and browser acceptance use
separate coverage.

The pressure gate now repeats both histories with actual final-boundary capture after
recovery. Each endpoint retains its 257 original rows, adds exactly one SAVE at
boundary 257, and decodes its version-6 recording through final checksum validation.
The full 285/286 service-attempt and 28/29 stall inventories remain required. Separate
copied observers omit each endpoint's capture, or corrupt exactly one serialized
terminal-checksum byte; all three controls reject the claimed terminal evidence.
This combines Godot resumed recording with final-state verification on both
engine pins. Upstream recording continues to store checksums on input rows.

### Manual and callback recording equivalence

The asymmetric and pressure gates also execute the Godot session through its manual
request API. Each changing/neutral history runs with and without final-boundary
capture, twice in fresh processes on each engine pin. The manual consumer calls
`poll`, `submit_local_input`, `begin_advance`, `begin_recovery` and
`begin_capture_replay_boundary`, then acknowledges each actual SAVE, LOAD and ADVANCE.
It does not delegate request execution to `FortressDriver`.

The independent original-history models require the same complete callback records,
applied input/status values, service attempts, final state, exported rows/checksums
and decoded playback as the driver. A separate manual-call inventory checks every
advance result, prediction stall, recovery and capture. Recovery must keep boundary
257 without submitting another local sample. Mutations reject missing calls,
changed result codes, an extra recovery advance and altered post-wrap exports.
This comparison covers external-input core sessions; it does not add network-event
or outer peer-facade equivalence claims.

### Relay recording under sustained send refusal

`tests/unit/test_relay_recording.gd` runs three production byte sessions and relay
adapters through the SDK's public binary-send boundary. Injected SDK clients refuse
sends until every fourth, fifth or sixth service turn, respectively. Changing and
neutral histories each advance 257 original frames, through two default input-ring
capacities. Each endpoint must stall; only changing input may require rollback.

The test requires every refused FIFO head to retry with identical envelope bytes.
Each refusal must preserve queued packet/byte counts and accept no outgoing head.
It compares corrected confirmed snapshots while pressure is active, then releases
pressure and services final receipts through recovery only. Each endpoint must
export all 257 original finalized rows, with no skipped history. Every recorded
checksum and every decoded playback boundary must match the independently computed
original state. Final checksum capture and validation must leave gameplay at 257.

Run this gate with the native unit runner on either pinned engine:

```sh
python3 scripts/run_godot_tests.py --godot godot \
  --suite res://tests/unit/test_relay_recording.gd
```

The schedule has a 1,000-turn gameplay bound and 256 final recovery turns; each turn
advances injected time by one millisecond. Final service includes the endpoint's
200 ms retry interval. The unit test injects refusal at the native SDK boundary.
SignalFish server sockets and browser transport are separate [#256](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/256) gates.

## Exported mixed-path recordings

The real exported WebRTC witness additionally validates each 2/4/8-player
endpoint's own recording in its mixed-path rooms. It covers injected direct-channel
pressure and physical unreliable-channel loss with real SignalFish relay delivery.
The fixed 40-frame match ends through recovery-only receipt service and final
boundary capture. Each export is decoded and replayed against independently
calculated original inputs, finalized statuses and all 41 state boundaries.

Run the `mixed`, `mixed-default` and `mixed-close` labels using the
[fallback witness instructions](signalfish-fallback.md). The receipt includes
bounded serialized recordings, final recovery/capture frames, decoded playback
results and checksum counts. Independent mutation controls reject changed rows,
statuses, digests, checksums, metadata, terminal evidence and incomplete results.

The `recording-pressure` label adds a two-player, 257-frame match across two default
input-ring capacities. Both independent browser contexts repeatedly refuse direct
sends and report a full relay socket buffer on asymmetric bounded service turns.
Accepted bytes still traverse the pinned SDK, real WebSockets and SignalFish server.
The witness checks retained relay heads before retry and compares original
canonical prefixes while pressure remains active. In each direction it follows
two distinct post-wrap original-input envelopes from a refused socket-buffer read
to the sender's first successful send on its sole WebSocket and the receiving SDK's binary signal.
The receipt records each refusal and retry turn. Validation checks the expected
five- or six-turn release schedule, the envelope's frozen sender and recipient,
and the original input bytes. A browser controller waits for both endpoints to
receive input 255, then lets them simulate input 256 with prediction. Both reach
boundary 257 before transport service can send the final original. The first
physical WebSocket send containing that input must match the other endpoint's
addressed SDK receipt. Each endpoint corrects the final frame with one LOAD
while staying at boundary 257. Both decoded recordings contain every finalized
input/status row and all 258 original checksum boundaries.

These witnesses exercise Godot's browser runtime with injected buffer pressure.
The in-memory [source recovery witness](#asymmetric-delivery-and-final-recovery)
covers the upstream API separately.

The `recording-asymmetric` label extends this workload with
changing-input, neutral-input and withheld-delivery rooms. Each starts with
normal mixed-path service. After the input ring has wrapped, a bounded proxy
pauses a real server-to-browser WebSocket stream on the first original INPUT
carrier after boundary 144. Peer zero receives through input 143, advances
seven predicted frames and cannot advance past boundary 151. Peer one receives
through input 150 and executes those frames using actual inputs. At boundary
192 the proxy holds the reverse stream for three frames. Recovery replays the
corrected inputs at the same boundary. The first stalled step stages local
input 151. Recovery can receive its acknowledgement while remote receipt and
confirmation remain at input 150. The neutral game exercises the same
delivery and prediction stall without any LOAD. The withheld control closes
the blocked stream at teardown and never advances or exports past the stall.

The receipt binds the pending TCP completion bytes to the exact server carrier.
It matches that carrier's delivery stamp to the browser WebSocket message
and orders SDK callbacks against the socket's received messages. It compares the ordered
SAVE/LOAD/ADVANCE requests and original input/status rows at both holds,
all 257 canonical boundaries, each endpoint's decoded recording, and final
recovery without a new sample. The proxy stresses a real relay stream with a
bounded write hold. The browser still injects buffer refusal for the
repeatable send-pressure schedule. Receipt mutations reject lost or changed
evidence at their specific diagnostics.

Run both labels on both pinned Godot engines with the
[fallback witness launcher](signalfish-fallback.md) using
`--label recording-pressure --label recording-asymmetric`.
To run the asymmetric workload with Firefox, start the launcher under Xvfb
with `--browser-pair firefox --label recording-asymmetric`. Use
`--browser-pair chromium-firefox` for the mixed pair and install Coturn for
its local STUN listener. Both Firefox-containing pairs run this label in the
nightly mixed transport jobs. The receipt verifies the selected browser
process versions, room placement and the browser assigned to each endpoint.

For Linux WebKit, use `--browser-pair webkit --label recording-asymmetric`
with the [headed WebKit setup](signalfish-webrtc.md). The same three rooms,
hold boundaries and receipt controls apply. The receipt also captures the
installed Playwright wrapper and GTK browser file hashes.

### Physical relay socket pressure

Run the exported Chromium witness on both pinned editors with
`--label relay-physical --label relay-physical-healthy`. Use the pinned
server build and SDK from the [fallback launcher](signalfish-fallback.md).
Each label runs a two-seat relay room and four- and eight-seat mixed rooms.
Mixed rooms close the unreliable channel on one pair and keep the other
direct links alive. Add `--physical-relay-only` to both labels to request and
verify server-selected relay plans at all three room sizes. Those rooms create
no WebRTC resources. An unaffected pair in the four- and eight-seat rooms
delivers original inputs in both directions over relay before release.

The fixture pauses its recipient's TCP stream after the game actually predicts
an original remote input. It joins the held WebSocket carrier to the frozen
sender and recipient, records kernel queue bytes and adapter ownership, and
requires the recovered prefix to confirm the held original input. A reciprocal direct pair
continues carrying original inputs during the mixed-room hold. The healthy
control sends over the same routes without a socket hold.

The two-seat sender trial separately pauses its own socket reader and queues
bounded Ping traffic to fill Chromium's real send buffer. The sender submits
three original inputs with a two-packet relay queue. The socket holds the
relay head and fills the relay queue, so the caller retains its refused batch.
The caller offers at most two packets per service turn and keeps the rest of
the peer outbox drain. After release, the witness joins the exact refused
caller bytes to the same ordered socket sends and recipient deliveries.
The stock Godot WebSocket limit applies before an engine send can terminate
the SDK. The launcher requires both labels. Its controls reject absent or
wrong-seat throttles, erased queue ownership, confirmation that stops before
the held input, and altered retry bytes or wire framing.
The validator follows the refused head on each service turn and verifies its
socket send and addressed receive in order. On failure, the browser harness
preserves observed socket samples and the exported probe records the phase,
cause, confirmed frontier and retained relay bytes before teardown.

The relay-only eight-seat hold can release more data than Godot's stock WebSocket
receive buffer can store. On both pins the old socket dropped data before the SDK
could consume it, even though protocol retries let the game finish. The production
[socket factory](signalfish-relay.md#configure-the-sdk-and-relay) reserves a bounded
1 MiB receive buffer. The witness uses the same factory and fails on engine
payload drops. The shipped-example export also verifies its actual socket
reservation at connect time. The separate [reconnect witness](signalfish-relay.md#browser-reconnect-qualification)
cuts a live socket and checks the old and fresh match lifetimes.
