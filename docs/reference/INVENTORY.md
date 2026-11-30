# Upstream source inventory

The [parity ledger](parity-ledger.json) is a reproducible **source-family discovery
baseline**, advancing [B2 / issue 13](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/13).
It is not a completed semantic applicability audit or evidence of port coverage.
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
`covered`, `deferred`, `not-applicable` and `intentional-divergence`. Every generated
decision is `pending` with `unknown` applicability and no mapped port test IDs.
The checked-in ledger includes executable scopes for ordinary queue and
prediction-strategy behavior. The raised-frontier P2P case and spectator model
witnesses are linked in four pending family decisions. These family decisions
and both queue family decisions have `unknown` applicability.
Owning tasks are conservative routing suggestions, explicitly provisional; unknown
sources stay assigned to B2 instead of disappearing. Known-failure, legacy-wire,
regression and witness artifacts remain pending evidence, including Loom/Kani/SMT
and allocation-related assets. Rust-specific execution mechanisms are not grounds
for discarding behavioral obligations.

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

The [strategy audit](../input-queue.md#prediction-strategy-applicability)
records executable repeat-last coverage and reviewed applicability for blank
prediction, custom strategies and Rust trait behavior. Both family decisions
remain pending. Freeze, membership recovery, the rest of the prediction
lifecycle and formal obligations belong to the wider audit.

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

The GDScript codec uses its own wire layout. Its [protocol contract](../protocol.md)
owns the independent golden fixtures and malformed-packet tests. Exact encoded
bytes, complete variant classification and rejection before state mutation
remain behavioral obligations of each codec. The native backend runs the
upstream codec directly. The ledger records these distinctions as scoped source
inspection. P1 still owns whole-family coverage and release evidence.

## Scoped SignalFish lifecycle audit

The [membership contract](../signalfish-membership.md#freeze-membership-and-configure-a-peer)
links the pinned SDK and server lifecycle code. The SDK filters roster events
using the server epoch. Its public binary signal omits per-packet epochs, so
the adapter requires a new rollback lifetime after an accepted reconnect of a
frozen member. The existing [lifecycle witnesses](../signalfish-membership.md#room-departure-and-process-death-end-the-session)
track the observable restart fence. Transparent replacement remains S4 work.
This source inspection covers the roster and binary-signal boundary.

## Remaining B2 requirements

Issue 13 stays open. The next source audit must:

- Split families into stable semantic API/configuration/default/feature and
  invariant entries, resolve each lexical candidate, and review ownership.
- Identify passing contracts versus old, intentionally failing or known-failure
  fixtures; preserve all fixtures with their expected outcome and provenance.
- Decide applicability for Rust/runtime-specific mechanisms while retaining
  relevant concurrency, ownership, bounded allocation and error obligations.
- Map supported behaviors to real Godot port test IDs and reproducible test evidence;
  introduce a semantic release gate that verifies the evidence rather than trusting
  arbitrary test ID strings or an audit-complete flag.
- Audit canonical local guidance against upstream events, frame semantics, binary
  formats, timer boundaries and reusable formal models; audit SignalFish lifecycle
  against its separately pinned SDK/server trees. Those trees are outside this
  Fortress-only discovery snapshot.

Source families route to their existing milestone tasks; unresolved semantics and
the guidance audit remain explicitly owned by B2. This snapshot cannot close B2
or its parent epic.
