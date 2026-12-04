# Infrastructure Test Evidence

Use for subprocess runners, receipts, staging, tool provenance and caches.

Temporary Git repositories must clear caller Git environment overrides for every
Git command and invoking Python child. Disable unrelated global/system configuration
and default XDG ignore/attribute files with explicit `core.excludesFile` and
`core.attributesFile` overrides; disable system attributes too.
Use `scripts/git_test_environment.py`; test with an external staged index and
verify the caller's HEAD, status and index bytes remain unchanged.

Scope diagnostic environment variables to their intended child process; unrelated
helpers can interpret the same variable differently and corrupt structured output.
Keep the browser's temporary directory short enough for its generated Unix
socket paths. Store full logs and exported projects under a separate output root.
Give concurrent Godot exports separate `XDG_CACHE_HOME` directories. Fresh
projects still use the same `godot/packtmp` with a shared cache root.

Tool probes must check process exit status before accepting version text or a
completion marker. Test both empty failures and plausible output followed by
nonzero exit. A completed result stream must account for every selected test,
including expected-panic cases; reject partial output even if listed tests pass.
A whole-suite coverage claim must account for every case in the engine's
independent listing. Use a real passing filtered run as the negative control.
Select a corpus mutation's target by its case name so inserting a case cannot
move the mutation to a different behavior.
When a turn polls and then advances a simulation, record the events from each
operation separately. Sample frame, frontier and lifecycle from the same phase.
Executable Python test modules keep `unittest.main()` after every test class.
Verify a newly added class by direct selection as well as discovery; import-only runs can hide an early entry point.

Decode structured UTF-8 child-process output with explicit `encoding="utf-8"`
and strict errors. A successful JSON parse after locale decoding can still
contain corrupted feedback. Exercise real emitted bytes under a forced non-UTF-8
parent decoder, including malformed stdout and stderr; mocks returning decoded
strings cannot expose this boundary. Decoding failures must report sanitized
errors without revealing captured CLI output or credentials.

Fault fixtures must unconditionally assert that their injection ran and created the intended state. A production refactor can bypass an old observation hook while leaving its test green.
Attach the rejection assertion before publishing a fault that can trigger it.
Await the publisher and assertion together to cover both completion orders.

Write a case-specific failure receipt before starting an outer wrapper such as Xvfb.
Let the probe replace it once it begins. Clear only runner-owned logs and
preserve partial stdout/stderr on timeout. Identify the failed command with a
fixed phase label to avoid exposing arguments or environment variables. Capture
bounded in-loop state snapshots before the outer watchdog when
the inner timeout can occur later: include pending work and receipt/status
gossip needed to distinguish throughput from confirmation stalls. Local passes
do not supersede CI failures for the same source candidate. A failed rerun
must never leave a stale success receipt beside logs from its replacement.
Retire companion evidence such as timing metadata under the same output claim
when a new invocation invalidates its receipt.
Publish the terminal verdict atomically after retiring owned processes and
services. When publishing to a new directory, use an atomic no-replace
operation. Plain rename can replace an empty destination created between
the existence check and the rename. Record every observed invocation used
as evidence. Label commands rebuilt from inputs as reproduction commands. Keep completed room observations and captured identities in failed
receipts with their original verification limits. Snapshot export identities
before removal, including when verification after export fails. Carry cleanup
errors separately from the originating failure. When a browser close error
changes the child exit code, capture the pre-close code and run the usual
verdict validator on it before deciding which failure came first.
Checkpoint replay instructions before each timed workload. If the workflow
can kill the workload, seal available artifacts in a separate always-running
step with time reserved before the job deadline.
Use a distinct exit status for an intentionally failing hosted control.
Confirm the exact diagnostic on fresh runs before using that status. Verify the
uploaded ZIP against the service digest before checking its unpacked manifest.
Finalize fixtures before declaring a verification snapshot frozen. An intervening
edit restarts affected fresh-process and source-inventory checks.
Coordinate one source freeze across parallel agents when launchers fingerprint an entire
helper directory, even when their selected workloads are unrelated.
Copy a shared tool into a private cache when its fingerprint includes inode
metadata. A new hardlink can change the original tool's change time during a run.
Inventory-contract tests also need frozen declarations and registries; importing expected cases before an author adds cases creates a mixed-source failure.
Read actual runtime settings after automation initializes; requested profile
values can be overridden before the behavior under test executes.
Use observable session behavior and a contrasting control when no getter exists.
Name helper-derived settings and trace where production installs them.
Validate fresh service startup as well as warm state: asynchronous catalogs may
need bounded readiness polling rather than one successful configuration read.

Run the full CI entry point under both process and job watchdogs. Successful
pages do not qualify an inventory that exceeds the job deadline. Split long
inventories into declared partitions while retaining cases, assertions and repeats.
Include cold tool/OS preparation in the outer job budget; a warm setup duration cannot reserve a valid verification window.
Localize stalled package acquisition before changing budgets again; preserve repository signature and checksum authentication when selecting mirror alternatives.
Size harness command envelopes after encoding and serialization; a binary payload cap does not include hex expansion or JSON overhead.
Measure receipt write budgets through the production scratch file and atomic
publisher. Verify the real controller deadline separately with a full-size room.
Dependency-only baseline refreshes must preserve readable recordings from known compatible source revisions.
Exercise original provenance metadata as well as newly generated fixtures; regenerated fixtures alone hide rejection regressions.
Verify that matrix selectors reach the actual command arguments; a declared partition alone can silently repeat the full workload.
When optimizing away child work, assert actual process launches as well as result parity; aggregation may already discard empty work.
Report host-capacity waiting separately from execution time, unless explicitly measuring end-to-end latency.
Keep optional benchmark observations outside the default timed loop.
A separate entry point can reuse the same workload and observe completed
frames without adding a per-frame branch to the timing baseline.
Profile observers as well as runtime calls. When an observer reads only scalar
metrics, compare the narrow read against the full trace before replacing an
owned diagnostic snapshot.
Sample a stock Web export's actual Wasm linear-memory capacity at completed
workload boundaries. Prove the observer can see a known page growth in a
separate memory object. Label capacity and live managed bytes separately,
since each answers a different question from allocation frequency.
Sample queue high-water at ownership transfer and after drain. For a wall
interval budget, subtract nested work from its enclosing interval before
adding the separately measured phases.
Give combined discovery an independent bounded budget; one shard's execution deadline does not cover every selected suite.
Executable Python fixtures must quote interpreter paths and preserve invocation identity when controls mutate their own executable.
Apply fault mutations to the Python program before rendering wrappers, and assert each mutation target exists.
Bind each partition to its inventory, engine, phase and source/tool identities;
require the complete union and reject gaps or undeclared overlaps before qualification.
Native runs wait within their host-capacity budget before starting engine children,
then retain requested parallelism and known slow-case isolation under the lease.
Acquire the lease before replacing a shared browser installation. Hold it
through browser execution and verification of the final tool inventory.
Timeouts must fail explicitly without starting children. Determine lease ownership
from successful lock acquisition, never from matching owner names.
Host-wide locks must coordinate independent checkout roots by default. Exercise real
cross-root contenders and keep the lock inode through pruning, even when idle;
unlinking an idle lock can race with acquisition. Validate shared directory ownership
and permissions before opening its lock. Bound child readiness reads as well as exit waits.
Verify owned descendants have exited before accepting final file inventories.
Keep the identity from enumeration even if the signal is declined or the process
leaves an ownership scan. Check that identity for retirement without using it
alone to authorize a new signal. After the last tracked process dies, scan for
children it could have started before exiting. Inject missed delivery and a late
child to test both checks.
Exercise cancellation while waiting, during an active worker wave, between process
spawn and ownership registration, and immediately after registration before body entry.
Acquisition, registration and body entry must share the cleanup scope. Reap leaders
and observe descendant retirement before returning host capacity. Report signal
attempt, acceptance and observed retirement separately, with the syscall and the
last matching PID, start tick and process state. Repeated signals must not interrupt
retirement. Verify queued work stays fenced and unresolved cleanup produces a
failed receipt. Exercise both a rejected signal and an accepted send that leaves
the owned process alive. An unconfirmed target still belongs in the once-only
cleanup summary with its observed status.
Linux process-stat reads can raise `ProcessLookupError` after opening a disappearing process. Treat it and `FileNotFoundError` as absence; propagate unrelated errors.
Parse process-stat metadata as bytes; process command names can contain non-UTF-8 bytes and closing parentheses.
On Linux, inspect child lists across every `/proc/<pid>/task/*/children`; the main thread's list omits worker-thread launches.

Keep a copied probe's exact case inventory, native selection, Web host selection and CI success-marker counts
aligned when extending a shared suite. Platform-specific I/O must assert equivalent
contracts with equal assertion counts when full native/Web records are compared. Verify preload dependencies are copied;
exercise the affected probe, since the root unit runner cannot prove its staging.
Use a relative sibling preload when a fixture runs in both the repository and
a staged project that moves both scripts to its root. Verify both layouts.
Before adding arguments to an inherited fixture helper, inspect every override. A signature change can pass the new suite
while making a different descendant fail to parse; use a separately named helper when call contracts differ.
Freeze source/helper hashes before staging; verify copied and relocated authored bytes before adapting them.
Verify tools before use and recheck sources/tools before publication; end-only hashes cannot identify executed bytes.
When engine import creates metadata, first verify authored sources are unchanged.
Allow only metadata paired with existing inputs, then freeze the complete
post-import inventory through export and execution.
Verify supplied pinned executables against bytes extracted from the verified
archive; a version string and unchanged execution hash do not prove provenance.
Check recorded executable digests during independent receipt verification as
well as assembly. A rebuilt manifest can retain a valid version and name a
different executable.
When an executable identity helper changes its return shape, exercise each production caller through
receipt publication. Compare the full fingerprint across tool probes and use its digest in the receipt.
Replay formal observations against the persisted projection, configuration and
log before crediting the reported outcome.

When a runtime file moves into the addon, update the explicit required inventory in
`scripts/package_addon.py` and run the package builder tests before the full gate.
A clean import can succeed after an entire optional subsystem was omitted. Delete
a required subsystem and add an unknown development script as negative controls;
both must fail before constructing a successful candidate.
Install the shipped archive as the sole source of its addon directories in a
clean acceptance project. Copying a runtime from the checkout while separately
installing a native library lets a binary-only package pass the game witness.
When an installed driver adds an optional binding entry point, qualify its typed
result with the current package and test the prior binary's capability refusal.
For a Web side module, compare the browser response bytes with the installed
archive member. Keep controller measurements authoritative in the receipt.
For callback cancellation, let the callback report success and require dispatch
to stop anyway. An ordinary callback failure can hide a broken cancellation guard.
Keep a retained view and check that it stays expired after the callback returns.
In threaded witness launchers, bound each wait before checking for interruption.
A signal delivered to a worker can leave the main thread asleep in a long join.
Register child cleanup before checking readiness. Hash a cell's receipt under
its output claim, so a later run cannot replace the receipt used by the lane.
Interrupt a cold download separately from a running browser. If foreground
setup prepares the verified archives, run workers offline so a cache loss
cannot start a download under their host lease.
Exercise serialized corruption through the installed decoder and player. A mutant that
disables a validation-status getter proves reporting only; bypass the actual comparison
and require the corrupted-recording check to fail before claiming validation coverage.

Pair file producers with every advertised import path using the exact game identity and initial state,
and compare actual playback with the original canonical state. Also exercise the maximum advertised output size.
Include per-row checksums, statuses and maximum metadata; short fixtures can hide a smaller consumer cap.
Share the byte limit between native and browser pickers and test rejection one byte above it before reading.
Check the minimum valid output too: zero input rows can still carry a valid initial-state checksum.
Keep download eligibility, exported bytes and visible instructions consistent at that boundary.

Concurrent processes for one Godot project share `user://`. Give writable test
fixtures process-owned paths and check open, write and removal results before
asserting application behavior. Reproduce interference with a second process;
a missing-file test can observe a peer's recreated or truncated file instead.
`OS.get_process_id()` is unavailable on Web; use it only in native branches.
Web fixtures use the page's isolated filesystem and keep equivalent assertion counts.

The native unit runner executes suites during `SceneTree._initialize()`, before
nodes acquire live GUI focus. Direct handler calls can verify action gates, but
cannot prove viewport routing, editable focus, popup consumption or tooltip delivery. Exercise those
contracts in a deferred live scene with real input events; inspect rendering after
layout settles. Keep native/Web assertion inventories equal when platform UI differs.
Exercise wheel propagation over sliders when adding scroll containers; verify scrolling preserves unrelated playback and failure evidence.
Browser test hosts must also defer scene-creating suites until their own `_ready` returns.
A root already inside the tree can still reject `add_child` while setting up children;
native initialization and an independently deferred witness do not exercise that host boundary.

## Faster local iteration

`make test-godot` runs each suite in its own fresh-process pair across CPUs, slowest first from `.cache/tests/durations.json`.
The tracked unit timings set the four-second case split for full and changed local unit runs. The ignored cache includes
engine startup and scheduling delays. Use it to order work without feeding a contention spike back into process count.
The record matches `--jobs 1`. `make test-focus SUITE=res://tests/unit/x.gd`
selects one suite. `make test-changed` runs suites that can reach files changed since `origin/main`.
Merge-group qualification runs the full inventory. A reachable unresolved reader also selects the full inventory.
Edits to [reviewed indirect readers](../../../../scripts/changed_suites.py) expire their exact fingerprints and report `unresolved_resource`.
Review the actual read targets before refreshing a fingerprint. Verify the selector with `PYTHONPATH=scripts python3 -m unittest scripts/tests/test_changed_suites.py -q`.
If a fixed-input generated script needs a reviewed digest, isolate its source and literal inputs from the caller.
Run the selector against the real checkout after moving it. Verify an unrelated document, a literal file read and an opaque dependency.
Direct launcher calls default to 30 seconds; pass `--timeout 180` when selecting long stress or full-duration replay cases, as the full Makefile target does.
When using a restricted CPU mask, pass a job count that fits it. The Godot launcher's default counts machine CPUs.
Compare the same case inventory by name and through changed-suite selection to isolate discovery time.
For competing CI layouts, compare the complete case records, longest job and summed runner-seconds on the same source revision.
The [iteration study](../../../../docs/reference/iteration.md) records both workloads.
Scope tool installation to the matrix legs that actually invoke it; preserve every verification command when removing unused setup.
The oracle launcher defaults to four independent scenario workers; `--jobs 1`
selects serial diagnosis. Preserve deterministic receipt order and unique logs.
When two cases share an acceptance check, finish each case's independent
planner, wire checks and replay in its own output namespace. Compare their
canonical evidence before publishing the common receipt. Verify exact
artifact inventories and digests in serial and concurrent modes.
Join a held relay delivery on exact carrier bytes and its unique server epoch
and sequence. Retransmits can carry the same envelope with distinct stamps.
Check admission ordinals against nondecreasing service turns before crediting
the held carrier with the first required row.
For changes to a hashed P2P generation input, run the schedule-hint test
before pushing. For orchestration-only changes, replay the prior hints
against the pinned source and verify every generated schedule matches
before refreshing their fingerprint.
Concurrent native launchers must use distinct `--results` paths: a focused review
can overwrite the default `latest.json` receipt from a full-suite run.
Keep a subagent's verification turn active until its child processes finish.
Parent agents may not be able to poll child-owned tool sessions; hand back
completed receipts instead of assuming session IDs transfer. The handoff must
identify the full selected inventory, engine, phase and source/tool identities,
include source hashes, and record the child's terminal exit status. Attach that
status separately when the receipt schema does not store it. Partial inventories
or missing exit status do not qualify as completed verification.
For reproducible oracle commands and receipt provenance, see
[replay probes](../../../../docs/oracle-replay.md) and
[spectator probes](../../../../docs/spectators.md).
Clear owned success receipts on parse and execution-option rejection, including
malformed worker values; real subprocess controls verify mode isolation and help.
Give distinct launcher modes separate default directories. Keep one success
receipt per run and bind helper executables and their build features in it.

Keep verified source timestamps when bytes, modes, entry inventories and symlinks
match freshly extracted pinned archives. A timestamp-only cache or a hash of an
old receipt is insufficient. Cache downloaded Cargo crates and registry indexes,
then unpack afresh: Cargo does not revalidate already-unpacked `registry/src`
against crate checksums. Never restore that source tree as trusted CI evidence.
