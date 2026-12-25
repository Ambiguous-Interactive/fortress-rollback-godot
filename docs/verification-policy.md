# Verification and release evidence

Development contract for [B4](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/15).
The [implementation plan](../PLAN.md) owns supported product decisions and
GitHub task issues own changing implementation status.
Use authenticated MCP first and authenticated `gh` for capability gaps when
reading or recording hosted evidence; follow
[GitHub operations](../.llm/skills/github-operations/SKILL.md).

## Evidence before closure

Each behavior task records the following in its issue and implementation PR:

| Field | Required evidence |
| --- | --- |
| Contract | Observable behavior/invariant, upstream revision and source/test identity, or reviewed divergence |
| Hypothesis | A falsifiable prediction identifying what the change should repair or establish |
| Red | Actual failing reproduction or negative control, command, seed, input and exit status |
| Change | Smallest complete repair of the failure class, including a sweep for related defects |
| Green | Exact commands, versions, features and actual results of applicable gates |
| Independence | Expected canonical state bytes from input history or independent invariants, alongside upstream comparison |
| Limits | Unsupported configurations, omitted gates, unexplained differences and linked follow-up issues |
| Review | Author review, fresh adversarial review when required, resolutions and retrospective |

A bug fix must fail before the repair and pass afterward. Run the same regression
on a pre-regression revision when one exists. If the defect predates the available
history, say so; do not invent a passing base. Tests are justified by a credible
failure, rather than mirroring implementation internals.

Upstream test success demonstrates the pinned reference, not the Godot port.
Issue creation, successful startup, connection events and flat memory charts
cannot substitute for implemented behavior, canonical state equality or measured
allocation evidence.

## Evidence layout and reproduction

Checked-in development contracts, pins and compact baseline summaries belong
under `docs/`. Reproducible entry points belong under `scripts/`. Large upstream
trees, downloaded tools, browser exports and raw result logs belong in ignored
development caches; CI uploads relevant logs as artifacts. Never package these
materials with the runtime addon. Preserve source revision, source/license
notices and transformation history for translated fixtures or models.

Every result bundle records:

- Repository commit, pin-manifest digest and revisions of all external inputs.
- Engine/editor/template pair, Rust features/lockfile/toolchain, browser runner
  and browser build, model checker and model revision as applicable.
- Exact invocation and working directory, OS/architecture and relevant hardware.
- Explicit scenario seed, scenario-format version, configuration and operation
  sequence; protocol time/delivery decisions where networking is involved.
- Exit status, completion marker and count of executed tests/consumed records.
- First differing frame/record/byte, expected and actual values, and minimized
  scenario retaining validity and the original failure class for any divergence.

Use lossless strings or byte encodings for wide integers in JSON; never let a
browser number conversion truncate checksums. Redact credentials before uploading
logs. Reproduction must use committed pins and verified cache artifacts, not a
developer's undocumented global installations. A cache miss in offline mode,
digest mismatch, missing feature or tool error fails explicitly.

The devcontainer carries a CI-verified real-browser capability (#385): its
image installs the pinned Playwright dependency libraries, post-create
acquires the digest-bound Chromium and Firefox builds recorded in
`docs/reference/pins.json`, and Devcontainer Verify re-checks the whole
section — digests included — inside a freshly built container on x64 and
arm64. Browser-witness evidence may therefore be produced locally in the
devcontainer when the run records the same pinned browser builds, engine
pins and receipts a hosted job would; the hosted Reference Baseline and
Nightly matrices remain the qualification surface for their gates, and the
devcontainer surface does not substitute for a hosted matrix cell.

## Test tiers

| Tier | Required scope |
| --- | --- |
| PR | Harness/tooling gates; changed-path unit and core tests; exact fixed differential corpus; independent invariants; short seeded network faults for 2–8 players; minimum Godot 4.3 and pinned current stable |
| Nightly | Larger seeded exploration, valid shrinking, comparator/runner/model mutations, bounded models and real exported-browser transport integration |
| Release | PR/nightly evidence plus Linux/macOS/Windows state-byte equality; Chromium/Firefox/WebKit and mixed peers; direct/relay/fallback; sustained bounded-memory runs; clean addon install without development tools |

The [CI iteration guide](reference/iteration.md#what-runs-on-a-candidate)
describes which checks run on PRs and merge candidates. The
[Nightly Axes workflow](../.github/workflows/nightly.yml) runs Firefox witnesses
and scoped model checks. [The supported release
task](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44)
tracks the remaining release gates and the release evidence bundle.

Until a tier exists and has completed successfully, its gate is **missing**, not
green. Select the scope appropriate to the implementation task; an early baseline
task need not pretend to exercise nonexistent rollback code. Release acceptance
requires every advertised supported feature's gates, even if a path-filtered CI
workflow did not run. Report actual Safari/device evidence separately from WebKit
automation. Performance budgets come from repeated measurements of noise and
reference hardware, not arbitrary portable-CI time thresholds.

## Review coverage and external review services

The same missing-not-green rule applies to review checks. A skipped, paused,
billing-blocked or otherwise unavailable external review check is **missing
review coverage**, never a passed review. Its check result is reported as
unavailable by name; it is never counted as clean coverage or used to satisfy a
review gate.

Session review coverage comes from reviews that actually ran at the delivered
head: fresh adversarial review, an external automatic review that produced
findings or an explicit clean result, and the complete paginated feedback scan.
Each recorded review names the exact commit it covered; a review of an earlier
head does not cover a later repair commit, and review coverage is re-established
after every push. Agents must not explicitly trigger a bot review to produce
coverage; ordinary automatic review is the only acceptable automatic form.
Where a configured external service pauses itself after reviewed commits, the
pause is recorded as a limitation with the last covered and first uncovered
heads, and independent adversarial review carries the remaining coverage.
Restoring or reconfiguring an external review service is an owner action in
that service, not a repository change; review availability is tracked in
[#307](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/307)
and Bugbot availability in
[#276](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/276).

## One owner at a time on a development host

The local test runner starts one process per suite. Its default worker count is
the number of CPUs, so on a many core host `make test-godot` saturates the
machine. A browser witness that runs at the same time then misses the two
second production deadline, and its session ends with `PROTOCOL_FAILED`. That
failure looks like a transport fault, but a scheduling pause causes it.

`scripts/host_capacity.py` makes the ownership explicit. The host is one
exclusive file lock, so exactly one process owns it. A probe that needs a
responsive host takes the host before it starts, and the runner reads the
owner before its parallel wave and runs that wave serially while another owner
holds it. The runner takes the host of its own while its wave runs, so a
witness that starts later waits for the host instead of competing for it. Every
host-sensitive launcher takes the host: the ownership, native relay, transport
and online example witnesses wait for a free host, and the runner takes it
without waiting. A rejected invocation still fails fast, because the transport
witness leases only after its cheap argument checks. The
operating system ends the lock with its owner, so the host of a process that
is gone never blocks the next probe.

All checkouts and scratch copies for one host account use the same local lock
at `/tmp/fortress-rollback-host-capacity-<uid>/host.lock`. The path ignores
checkout roots, `HOME`, `TMPDIR` and XDG cache settings. The local filesystem
also avoids checkout mounts whose file-lock support differs from the host.
Tests can isolate leases with `FORTRESS_HOST_CAPACITY_DIR`, a nonempty absolute
directory inherited by their subprocesses. Invalid or inaccessible locations
fail without falling back to another namespace. The actual lease directory
must belong to the effective user and deny group/world writes. Existing unsafe
directories are refused without changing their permissions. Keep that override identical
across cooperating processes; omit it for ordinary development.

Pruning and scratch replacement preserve the lock inode and its ancestors,
even when idle. Removing an idle lock could race with a new owner and create
two independently locked inodes. Process exit releases ownership; metadata is
only a name, never proof of a live owner. A CI runner has its own machine, so
its jobs keep their parallelism and their gates.

## Seeds and repeatability

Use explicit fixed seeds in the PR corpus. Exploring jobs record each seed and
its generator/version before execution. Keep minimized failures permanently with
provenance. Run twice with all fixture state reset and compare ordered semantic
records and canonical state bytes; fresh-process repetition catches leaked state.
Do not compare timing, temporary paths, random protocol token spellings or test
completion order as semantics. A projection may normalize these representations
only while preserving identity relationships, duplicate/ACK relationships and
event/request order. Document the projection; do not normalize actual disagreement.

Missing tests, zero matching cases, unknown records, truncated traces, partial
consumption, parse/load errors, uncaught script errors, crashes and watchdog
expiration all fail. An upstream failure is recorded and investigated, never
hidden through golden regeneration or by dropping its case from the inventory.

## Independent and formal claims

When upstream disagrees with an independent invariant, minimize and investigate
before choosing either result. Intentional divergence records the upstream
revision/test, conflicting invariant, reproducible evidence, chosen behavior,
compatibility impact and review decision. It remains visible in the parity ledger.
Golden updates require the same review as a behavior change.

A bounded model establishes only its stated domain and assumptions. Record bounds,
fairness/recovery assumptions, runtime-to-model mapping, unmapped transitions,
full trace consumption and non-vacuity witnesses. Mutation controls must prove
that invalid transitions are rejected for the intended reason. Timeout, tool
failure and parse failure are not successful invalid-transition rejection.
Rust-specific Kani/SMT/Loom results do not establish GDScript correctness.

## Performance claims

Measure before optimizing; correctness gates remain mandatory afterward.
Benchmark steady frames, maximum rollback, snapshots, serialization and
polling. Vary players, input widths, snapshot sizes and supported prediction
windows. Separate library, client simulation and transport cost.

Record workload, warmup, CPU, OS, engine/browser versions and repeated
samples. Report p50/p95/p99, memory high-water, buffer growth, bandwidth and
stalls. Establish regression budgets from measured noise and reference
hardware. Portable CI must not fail on arbitrary unstable timing thresholds.

Prefer preallocated rings, reusable batches/scratch buffers and dense
indexing. Prove snapshot isolation before removing copies. The initial
guarantee is bounded storage and no intentional steady-state growth. Claim
zero allocations only for measured paths using instrumentation with a
known-allocation positive control; flat memory alone is insufficient.

The [developer scorecard](user-journeys.md#performance-scorecard) publishes the
current p50 table and refresh command. Run the benchmark on both pinned engines
at least every ten merged sessions while #43 is open and before any performance
claim; the nightly model job records it continuously.

## Product scorecard and session value

[Developer journeys](user-journeys.md) is the product scorecard: local sync-test,
effects integration, two-peer session, browser room, replay, spectator playback,
diagnostics and the native backend. Each row names its acceptance evidence and
gap owner; `scripts/check_user_journeys.py` validates the paths and `make`
targets.

Every session PR states its `Developer/player impact:` and the observable
acceptance check. A supporting change that names no direct impact must name the
supported-path defect or named release gate it unblocks. Source audits,
parity-ledger bookkeeping, formal-model expansion, additional verification
harnesses and documentation-only churn are not session goals when the queue is
empty; they are supporting work for a defect or gate.

While any `ready` journey has a concrete gap or a supported-path defect is open:

- Prefer a change to shipped behavior, the public developer interface, examples,
  onboarding or a measured performance result.
- Keep runtime-free work bounded: each such PR names the defect or gate it
  unblocks. Do not land two consecutive runtime-free sessions unless both name
  a blocking gate or verified defect.
- If five consecutive merged PRs or the last ten merges changed no shipped
  behavior or user-facing surface, stop feature and verification selection.
  Run `python3 scripts/product_health.py --count 10`, report `health: replan`
  and re-plan scope with the owner before the next session.

The scorecard is refreshed with executed evidence, not estimates.
`make onboarding-smoke GODOT=<editor>` runs the documented clean-project addon
plus examples flow; record its measured duration and command count in
[developer journeys](user-journeys.md). `make product-scorecard GODOT=<editor>`
refreshes the onboarding and hot-path JSON receipts. The nightly `models` job
repeats both on both pinned engines. A performance change updates the scorecard
table and #43.

## Session queue and discovery

[The launch tracker](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44)
owns the ordered next tasks. [Developer journeys](user-journeys.md) owns the
product outcomes and gaps. The milestone tracks launch scope. GitHub sub-issues
group work, and blocked-by relationships record actual prerequisites.

1. Check current main CI. Fix a reproducible red main first, then any verified
   critical issue. Resume an eligible unfinished session PR before choosing new
   work. An eligible PR has a current in-scope task and a path to green.
2. Read the ordered issue links from top to bottom. Skip closed, superseded,
   blocked, and already-in-progress items. Verify live prerequisite state and record any
   blocker on its owning issue. Select one distinct outcome with an acceptance
   check that fits a session. If the queue has no ready item, select the highest
   priority gap in [developer journeys](user-journeys.md) or split a blocking
   epic into a session-sized GitHub child with bounded acceptance.
3. Record the hypothesis, `Developer/player impact:`, baseline or red case, and
   command and result for acceptance. At merge, update the owning issue and
   launch queue. If the list runs out, check the milestone for ready work and
   refresh the list.
4. If no user-impactful slice is ready, stop and report the blocking issues or the
   verified release candidate. Do not substitute a source audit, ledger edit,
   formal-model expansion, or extra verification harness as filler.

Only hard implementation prerequisites block selection. External-only gates
(hosted browser rooms, physical devices, native relay captures) belong in
separate qualification issues or explicit exclusions; they must not block
unrelated journey or optimization work. Split broad epics rather than leaving
one all-or-nothing acceptance gate that hides ready slices.

| Priority | Use |
| --- | --- |
| Critical | Fix first. Red main, confirmed-state corruption, or another verified unsafe condition. |
| High | Blocks a criterion for the current supported release. |
| Normal | Actionable independent work. |
| Low | Deferred work or an optional improvement. |

Use one category per task: bug, enhancement, documentation, task, or
investigation. Search open and closed issues before filing. Add evidence to an
existing issue when it covers the same outcome. Otherwise record impact,
affected revision, reproduction or observation, an acceptance check, and the
owning issue or dependency. Give uncertain attribution a falsifiable
investigation in Fortress Godot. File upstream when evidence identifies the
responsible component, only in `Ambiguous-Interactive` or `wallstop` repositories.
Follow [GitHub operations](../.llm/skills/github-operations/SKILL.md).

## First supported native release

Launch the native backend on Linux, macOS, Windows, and Web. Advertise only the
architectures and settings proved by the candidate archives. Start with the
four-byte input schema, fixed membership of 2–8 seats, the GDScript driver and
sync-test entry points, and the documented stock Rust interoperability profile.
Exercise callback ordering, typed failures, bounded queues, mixed-backend
refusal, and the upgrade path for existing callers and artifacts. Switch the
default after replacement acceptance. Retain legacy callers, readers and
fixtures where the replacement has yet to qualify.

Use the installed native addon and both Godot pins. Run the configured
Chromium, Firefox, WebKit and mixed-browser profiles over direct and forced
relay at 2, 4 and 8 seats, plus the four-seat fallback and lifecycle cases.
Require actual original confirmed inputs, byte-identical canonical state,
observed route changes, and clean teardown or the expected terminal result.
Keep physical Safari, signed mobile exports, and advanced native parity
separately gated. The [launch contract](native-launch-contract.md) maps each
candidate surface, archive and compatibility path to its evidence or gate.

## Release checklist

- The [developer journeys](user-journeys.md) scorecard is current on both pinned
  engines, and `python3 scripts/check_user_journeys.py` passes.
- Every supported API/behavior has a mapped passing port test or reviewed
  applicability decision. Run the [coverage producer and verifier](reference/README.md#coverage-certification)
  with `--release` on each required engine bundle. Label experimental features
  and record their exclusion from supported claims.
- Applicable differential, independent, property, fault, model and platform
  gates ran at the release commit with no unexplained divergence.
- Runner/comparator/model negative controls fail on their intended defects;
  each evidence stream is complete and non-vacuous.
- Engine/export/browser versions, network profiles, bounded storage limits,
  performance environment and known exclusions are published.
- Addon packaging contains only runtime files and required attribution;
  clean native/web installation works without Rust, model tools or reference
  caches, and `make onboarding-smoke GODOT=<editor>` passes on both pins.
  Constructing a candidate does not authorize publishing a release.
- Bind packages, browser and platform receipts, performance measurements, and
  coverage to the same candidate and pins. Reject missing or mismatched
  evidence. Require zero open critical or high issues that affect the
  advertised release, and verify a return to the known-good backend or package.
- Reviewer feedback and CI failures are resolved, task/parent status reflects
  actual evidence, and the retrospective records the delivery. Publish exact
  evidence in the issue and PR. Keep the session log in local `progress/`.

## Task closure checklist

- Check each issue requirement against current files and exact executed gates.
  Check boxes with evidence rather than leaving implemented requirements open,
  and close the issue when its stated outcome passes. Move residual or
  external-only scope into a linked follow-up issue; an epic's remaining
  expansion is not a reason to keep completed implementation open.
- Keep issue bodies current rather than append-only logs: the state that blocks
  a dependency must reflect what is actually unfinished.
- Record every evidence field above, with commands, negative-control diagnostics
  and scope limits; link the implementation PR and its final commit.
- Resolve explicit prerequisites or record why closure remains blocked. Existing
  artifacts for a prerequisite do not establish its full acceptance automatically.
- Apply code review and fresh adversarial review to risky changes. Preserve user
  work and commit regenerated harness artifacts with their canonical sources.
- Complete the required retrospective, resolve current-head CI and feedback,
  merge the session PR, and update the issue and parent checklist accurately.
- Run `make disk` before ending; delete or reclaim bulky scratch and keep
  machine-local `progress/` artifacts bounded to the session log and named
  receipts.

## Current worked example

Run these commands from the repository root with Python 3.11 or later.
They use committed fixtures and the Python standard library.

```sh
git rev-parse HEAD
python3 -m unittest discover -s scripts/reference -p test_inventory.py -v
python3 -m unittest discover -s scripts/reference -p test_coverage.py -v
python3 -m unittest discover -s scripts/oracle -p test_contract.py -v
```

The inventory tests reject fabricated mappings and a false claim of audit
completion. The coverage tests accept a complete fixture bundle and reject
altered artifacts, stale evidence and incomplete results. Removing one of two
fresh native runs fails even when the bundle records the changed artifact digest.
The trace tests reject a removed operation. Swapping two input frames preserves the final
state and schema, and the independent invariant rejects the resulting
`submitted history` mismatch. Each negative control checks the specific
reason for rejection.

Run the [runner controls](test-runner.md#failure-controls-and-scope) with
both pinned Godot editors. The `after_completion_error` fixture reports a
completed case before an uncaught script error. The launcher marks that case
`case_aborted`. The category repeat controls compare in-process and
fresh-process results with seed `9223372036854775807`. The Python fixture
commands above use no simulation seed.

The CLI fixture below builds its own scoped bundle and checks exit 1 with
`incomplete semantic audit blocks release coverage certification` when it
passes that bundle to `coverage.py --release`.

```sh
PYTHONPATH=scripts/reference python3 -m unittest test_coverage.CoverageVerifierTests.test_main_exit_codes
```

Use the [receipt producer](reference/README.md#coverage-certification) to
assemble and verify a bundle from actual launcher output on each pinned editor.
Release mode requires a complete ledger audit, tracked in
[B2](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/13).
