# Oracle and Mutation Evidence

Use for differential traces, schemas, projections and negative controls.
Validate the instrument with a single-variable green control before trusting its red;
see the [regression triple proof](../SKILL.md#regression-triple-proof).

Validate embedded scenarios/results independently before comparing their identity
to submitted artifacts. Python equality treats booleans, integral floats and
integers as equal; it is not schema validation. Standalone executables also need
their own complete schema and nonempty-work boundary.
A filtered Cargo command can exit successfully with zero tests. Use the exact
test name and require one completed case for a single-case evidence claim.
Preserve decoded wire fields instead of substituting scenario expectations.
Preserve request and export statuses separately; unknown or predicted status must not normalize to confirmed.
Fault observers must check read success before interpreting returned bytes or default status fields.
If stronger validation rejects an injected fault earlier, require that exact typed rejection rather than a derivative status mismatch.
Keep that structural rejection separate; rebuild semantic mutants with valid structure so they still reach the invariant they claim to test.
Mutate actual encoded bytes before observation to test the observer itself.
Bind the complete original artifact, including header and metadata, to an independent
baseline before validating its exact changed byte. Two mutually consistent forged files are not original evidence.
Validate nullable fields before normalization; false and empty strings cannot
silently become the same observation. Test omitted and explicit-null optional
objects separately through every standalone executable. Require field presence
when explicit null is part of the observed contract; parser defaults can alias
them before shared validation runs. Constrain omitted setup records to their
exact allowed position. Formal projection must account for the observed initial
state and every supported post-state, including actual backlog and pacing advice.
Drain inputs that the final cursor makes eligible. Assert the exact remaining
stamped inputs and bytes so the receipt accounts for values the pin cannot consume.
Do not substitute a model's sentinel rules for runtime policy observations.
Select the pinned action that enforces the observed guard. Run a mutation that
would change state, and match its exact blocked transition after the valid
prefix. Require both the successful trace's distinct-state count and the
control's consumed index.
Test each prediction boundary before confirmation and after confirmed frame
zero. The two conditions can use different frame-distance calculations.
When a step exposes the same confirmation on both runtimes but advances only
one, observe the frontier at admission before comparing post-step status.
Bind a blocked step, intervening receipt, and later advance to the same
frame. An intervening advance ends that recovery witness.
For a long prediction-window witness, drain outbound acknowledgements while
remote samples are withheld. Size each drain interval for the row count and
the compressed byte limit at the chosen width. Keep the leading peer still
while the late peer catches up so one ordered repair can cover the accumulated
arrivals. Capture pacing events that the longer profile brings into scope.
Label synthetic bootstrap separately, retain startup counterexamples, and require
transition-control rejection inside the actual observed suffix, not only its setup.
When a detailed observation stream accompanies a smaller comparison projection, validate its complete
delivery and microstep inventory too. Repeating valid startup records must not replace exercised history.
Record admission, batch completion and cursor movement separately. A ready batch
can complete rollback repair and still stall before a forward frame. Count
completed ADVANCE requests and retain bounded empty attempts with their original samples.
Record unexpected callback kinds too; a redundant LOAD can preserve canonical state while violating request order.

Compare intermediate canonical prefixes against original submitted histories.
A final checksum or accumulator sum can match after reordered inputs; replaying
an oracle's own requests can preserve the same mistake. Keep a temporal mutation
that retains the final state while violating an intermediate frame.
Use a confirmed replay for byte mutators. Report the first changed byte with
either a stale or a valid recomputed checksum. Keep the diagnostic class stable
during reduction and compare the complete detail on repeated execution.
After changing a comparator diagnostic, run an ordinary case and a lifecycle
case through their standalone launcher controls. Their mutation tables assert
different error prefixes.
When a gameplay fault changes the outgoing packet sequence, use the original
schedule through the first failing operation. A full suffix can fail on an
unobserved packet before the observer publishes any trace. Recheck the passing
prefix in the same disposable project, require identical earlier rows and
packets, and bind the failing operation to the triggering flight. An expected
validator error still needs the specific callback, confirmation or event
evidence that identifies its cause.
Check a reported confirmation at delivery as well as after callbacks. Track
the contiguous original inputs at each receiving endpoint independently and
inject a false frontier while a row is still withheld.
For delayed endpoints, account for agreed startup padding when the first
stamped sample arrives. Require the current stamped row on healthy routes
during every cut round. A stale resend can leave the route's frontier frozen.
Derive the recovery target from the affected senders' delays. Reconcile
unaffected flights, reject emissions outside the schedule and bind the lost
original row to both the dropped
flight and its exact release. After that release, require a LOAD matching the
saved boundary followed by an ADVANCE that replays the corrected frame and
matches independent canonical bytes. Corrupt the retained SAVE and its LOAD
together to test the independent boundary comparison. Move the LOAD after that
ADVANCE in a control to test request order even when the final state matches.
Compare every SAVE's written bytes against uninterrupted state. Corrupt the
final SAVE to exercise a snapshot the engine may never restore.
In shared-slot layouts, join lifecycle events and metrics by endpoint.
Read handle-based source statistics through one registered remote slot per
endpoint. Record the input receipt frontier and canonical applied frontier
separately when delivery advances input confirmation before rollback replays
the affected game rows.
Diagnostic windows may include predicted inputs beyond received originals. Check
their confirmed prefix against originals, then reproduce captured applied inputs
for speculative playback; retain both confirmed-mismatch and viewer-state controls.
When the game folds a wide input before simulating, compare the original slot
bytes as well as canonical state after correction. A control can flip two bits
at the same fold position to keep canonical state equal while changing the row.
Repeat the control after the frame has already been verified.

Validate original numeric tokens when parsing erases integer versus float syntax.
Check the complete integer grammar, including leading zeros, and preserve unsigned
field policy before negative zero normalizes. Reject duplicate decoded object keys,
including escaped equivalent spellings, before parsing overwrites their values.
Use the same strict decoder for successful runtime results and checked control
failures. Compare repeated results by exact type at each field. Test executable
provenance with a Godot wrapper that replaces itself after the version probe
and still runs the same editor. Passing cases alone cannot establish which
wrapper ran. Snapshot file identity and SHA-256 before first use and verify both
before success. Hash the same opened file whose metadata you compare, then
verify that its pathname still refers to that file.

Godot JSON parsers expose numeric fields as floats. After validating integrality
and bounds, reconstruct scenario records with explicit integers before emitting
a strict cross-language trace. Godot 4.3 and 4.7.2 stringify integral floats
differently; never weaken the Python integer schema to compensate. The production
session oracle's canonical scenario conversion protects this boundary.

Mutations must fail at the intended diagnostic and consumed-record position; unrelated failures do not count.
To check duplicate handshake identity, replace the repeated reply's token with
another outstanding token and keep its disposition. Require the first mismatch
at the changed token field. An invalid token would test shape instead.
Measure delivery counts at successful operations, rather than emitting the expected inventory.
Compare each operation's emitted packet contents along with its packet IDs.
Longer workloads can cross periodic protocol boundaries despite unchanged input cadence;
derive the full control-message schedule from source instead of repeating short-run totals.
For a directed byte queue, check every packet at its recipient's visit. Use the
fabric's departure time for queued flights, including reservations that survive
healing. Keep fixed samples by game frame so stalled and unlimited runs share
their canonical prefix.
If the raw codec subprocess has a tighter input bound, pass complete packets
with their delivery order and outgoing ownership. Validate callbacks separately
and keep the full trace for replay.
Before accepting a mutation's named rejection, validate its exact changed value and type alongside unchanged state;
an incorrect count or wrong type can reach the same error path as the intended fault.
Distinguish a fabricated missing-history inventory from physical eviction. Advance real queues,
verify the old frame tag is overwritten, and require the retained journal's exact original bytes.
For a modulo slot, pair the old tag with its capacity-offset replacement.
Check that the old tag was previously present. Missing startup input before delay prefill is a separate observation.
For injected packet loss, retain emission identities and reconcile emitted minus discarded packets with actual receipts.
A later equal payload cannot prove the first emission was lost. Reject a clean trace relabeled as loss and a restored discarded receipt.
Require prerequisite receipts before the decisions they enable in every compared runtime; a retry received only after COMMIT cannot prove recovery.
Capture action order at accepted publication and receipt. Bind each drained packet to that publication before counting distinct retry turns.
For selective loss, prove negotiation arrived. Record the first terminal transition separately from the event drain.
When receipt of a peer's abort ends the operation, record that packet alongside the terminal transition.
Assert departure-driven termination before presenting late work. Compare replay extent and original rows again after refusal.
Pair donor silence with a live donor that holds the same chunk. Bind commits to its release clock and invoke the advancement API directly after refusal.
Validate the complete operation identity against the agreed operation before comparing retry payloads; matching malformed identities are insufficient.
When control packets forward another participant’s certificate, sender direction cannot identify its owner.
Select acknowledgement-loss faults by the actual participant certificate too, and retain emission/delivery order
to distinguish a response to a repeated commit from an independently retried acknowledgement.
Require the earliest eligible delivered response to satisfy the ordering; a later valid retry cannot excuse an earlier invalid one.
Validate each packet’s actual ordered target handles and generations against its digest; an expected digest cannot certify an unchecked target list.
If a global floor prevents the proposed eviction, preserve that control and report the bound.
Compare an overwritten safe tag and the protected original row in the same minimum-capacity ring.
Bind the argument to the recipient's actual receipt, active membership and the prediction window.
Changing the inventory cannot establish that an original row was evicted.
Declare expected diagnostics independently; learning them from the validator makes rejection circular.
For idempotent input delivery, state equality can hide duplicate work. Also assert
exact queue occupancy, due-frame timing and once-per-frame sampling with a resampling mutant.
Activate each modeled bound: a catch-up speed equal to queue capacity never tests
clamping. Buffer more ready work than the selected speed and remove the production
clamp in an isolated control to prove the model rejects it.
Select mutated records by semantic kind. Require scenario-specific nonzero
observations and an expected control inventory before publishing success. A
shortened corpus that never reaches its named event must fail those gates.
For sparse or optional validation, independently require the exact validation
request schedule. Workload names and advance counts can stay green when validation
is disabled or every frame is checked; neither executes sparse validation.
Recording parity must exercise the source session's actual recording/export API;
constructing a replay directly proves playback only. Compare exported rows and
checksum presence against original delayed inputs and observed SAVE requests,
then round-trip each runtime's own format without implying file interchangeability.
For disconnected-history recordings, make status affect canonical game state. Repair a mutated status row's input digest
when testing state-checksum validation; a digest rejection alone does not prove playback applies the recorded status.
For mid-session extraction, retain the actual decoded early export through continued gameplay,
then play that retained object. Observe subsequent extraction success or refusal and later recording
contents independently; regenerating the early export after continuation cannot prove its ownership.
Legacy format acceptance must observe the decoder's actual version, not only a workload name.
Run independently packed files through each playback interface, then replace legacy bytes
with a valid current file and require rejection at the format identity boundary.
For snapshot-omission controls, derive localization from the first serialized
consumer of the missing field. A mutant that omits a field from every snapshot
can hide its immediate difference until a later scheduled event exposes it.

Before projecting intentional source/product differences, validate the excluded
inventory's exact peer membership, payload, count, order and allowed position.
Keep controls for invented local-peer events and duplicate notification suffixes.
Terminal freeze witnesses read the actual retained simulation frame after teardown,
require the completed frontier, and reject zero display defaults or later advancement.
Their mutants preserve earlier frame/state checks to reach the terminal boundary.
For deliberate gameplay divergence, retain valid serialized-state bounds. Drive
the game to domain edges and force rollback after divergence; require a genuine
checksum mismatch rather than accepting an unrelated callback failure.
A corruption control may desync before capture; require its typed cause and independently verified altered bytes.

Keep the observed first failure separate from later cleanup termination. A stopped counterpart cannot replace the required desync or erase canonical history.
For held packets, keep publication, release and socket consumption clocks separate. Bind a positive COMMIT to its real routes and the recipients' installed history.
Fence both browser endpoints at the recovered prefix before releasing new input.
For renderer qualification, sample the browser compositor before and after a
known state change. Console silence and post-draw events can coexist with stale
pixels. Bind the final sample to independently verified state.
Join a held relay carrier to its exact browser message. Require a unique candidate for SDK admission when the SDK reports envelope bytes alone.
When extending a browser witness, run the workflow's actual engine and browser axes.
Swap the browser assignments in a mixed receipt while preserving its browser inventory.
For retained local samples, check code, frame, bytes and status on the installed
backend during a real prediction stall. Check the authored sample independently.
Read typed outcomes and original histories from each runtime. Case names and assertion counts identify the tests and cannot establish runtime outcomes.
For an exported room with a closed browser page, join original page indices to UUIDs before closing. Start the SDK notice window at the controller action.
Rebuild speculative snapshots from bounded applied callback inputs. Use the observed delivery history in live cases whose prediction varies with arrival order.
Give fake engine subprocesses in receipt tests a fixture-local capacity directory. Keep real engine and browser probes on the shared lease.

Fingerprint the inputs to each schedule generator, including its upstream
source and locked build. Check that the tracked bundle matches the fingerprint
and full corpus inventory. Rebuild it with the selected observer when those
inputs change. Compare hinted and unhinted scenarios with the same live
oracle and record subprocess counts and canonical hashes. Revalidate the
whole hint and use its observations only for an exact matching prefix.

At a prediction cap, record both the first blocked call and an identical
retry. The blocked call can stage and send the current sample. Report the
confirmation frontier before staging and after submission. The retry sends
no duplicate sample and advances only if its admission frontier permits it.
When the API permits an omitted retry, reject changed buttons first and use
the empty retry to prove which retained bytes drive the canonical state.
After actual input arrives, compare rollback callbacks and forward frame
progress independently.
Service delayed receipt gossip before treating a stall as the nearest
reachable retention bound. Record physical slot tags before and after reuse.

For a configured flight boundary, measure the decoded row allowance and the
encoded packet separately. Use independent high-entropy and held inputs.
Run a matching control without the refused flight. Compare the next predicted
state and the repaired state after a later fitting flight.

When optimizing peer row assembly, configure one endpoint with its local
handles in reverse order. Use distinct samples and compare the decoded
row in negotiated slot order against independently generated bytes.

Receipt and snapshot tooling binds the working tree at run start and refuses
drift at the end (`launch.require_unchanged` over `source_files()`,
`native_source_snapshot` over `git ls-files --others`, plus commit and dirty
identity): never create, edit or commit any tracked file while an oracle
launcher, receipt capture or the parallel unittest runner holds the tree — including
creating or editing a non-ignored untracked file, which the same snapshots
count via `git ls-files --others` (their contents are hashed). Twice recorded before it was systematized: session 190's wrap receipts died
on "evidence identity changed" from a file created mid-run, and session 191
repeated it (a tooling file created during `test_godot_runner`, then a
mid-run commit failing the corpus's repository-identity check). Finish or
kill the run first; the definitive receipt always comes from the final head
with a clean tree. Mutant-check hygiene from the same session: never stash a
working-tree diff with `git diff > patch` and re-apply it later — the captured
patch goes stale the moment the tree moves (a checkout in between silently
restored a mutant); re-apply fixes by editing the file and verify the exact
changed lines after every checkout cycle.
