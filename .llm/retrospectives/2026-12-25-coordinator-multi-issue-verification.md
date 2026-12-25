# Retrospective: 2026-12-25 coordinator multi-issue verification

## Work Under Review

- Scope: one session PR branched from `main` at `ebfe5d2e` (`PR #808`) adds
  three independent verification slices across seven open issues (#13, #20,
  #25, #27, #34, #45, #48): direct execution of the pinned `TimeSync`,
  `InputQueue` and `Rollback` positive TLA+ models plus resolution of four
  archived negative-control ledger decisions; direct certified-freeze queue
  and session validation coverage; and a three-player two-cut coordinated-drop
  recording/replay witness.
- Issues selected as coordinator: #20/#13 formal positive-model execution and
  negative-control classification; #25/#27/#48/#13 certified freeze contract;
  #45/#48/#27/#34 multi-slot drop recording/replay; #44 launch-queue
  reconciliation.
- Trigger: cumulative test/documentation change over 12 files with three
  parallel subagent slices and fresh-context adversarial review.
- Evidence base: integrated HEAD `2d193014`; `formal_controls.py --offline`
  exit 0 with four registered counterexamples and four positive models
  (4,320 / 104,976 / 56,540 / 1,796,835 distinct states, zero queued);
  focused both-pin runs at seed 1701 with `--verify-inventory --jobs 1` pass
  `certified_freeze` 301, `freeze_validation_edges` 180 and `two_cut_drops`
  258 assertions per repeat; `make test-oracle` 31 files 0 failed;
  `make test-reference` 57 files 0 failed; `inventory.py` verifies 741 files /
  401 source families with 45 deferred, 0 pending and
  `semantic_audit_complete` false; `make gate` and `make lint-source` 773/0
  pass on the final commit.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Negative-control TLC generated/distinct counts were recorded as fixed evidence, but expected-failure runs stop at the first counterexample and vary with `-workers auto`; a later receipt produced different counts. | evidence nondeterminism (fixed) | Adversarial review finding 1; removed exact control counts from `docs/oracle.md`, `docs/reference/INVENTORY.md` and four ledger rationales; documented early-stop variance while keeping deterministic positive-companion/model counts. Two runs observed 591/249 vs 465 distinct and 2,065/870 vs 875 distinct. |
| 2 | The verdict parser accepted any unrecognized column-zero `Error:` line (for example `Error: Deadlock reached.`) on an otherwise clean positive log, and the first fail-closed draft rejected real TLC counterexample banners. | verification tooling gap (fixed) | Adversarial review finding 2; `formal_controls.py` now rejects unexpected column-zero `Error:` lines in both branches while allowing the registered violation and TLC's two trace banners; fake-transcript regressions cover deadlock-only, mixed and banner-plus-error logs. |
| 3 | Three reclassified negative-control entries mapped a Python unittest identity that hardcoded only the first control's counterexample. | evidence mapping (fixed) | Adversarial review finding 3; `OutcomeTests.test_registered_counterexample_is_required_verbatim` now loops all registered controls with matching exit codes. |
| 4 | The Session 809 certified-freeze summary omitted the `FreezeConvergence.tla` mapping and claimed no statuses changed even though the formal slice reclassified four configs. | evidence drift (fixed) | Adversarial review finding 4; `docs/reference/INVENTORY.md` now lists every mapping and separates the formal slice's four status changes. |
| 5 | The non-`PackedByteArray` assertion used `[]`, which Godot converts to an empty `PackedByteArray` at the typed call boundary, so it did not prove the type guard ran; it also duplicated empty-width coverage. | test precision (fixed) | Adversarial review finding 5; removed the ambiguous assertion and doc phrase and re-measured `freeze_validation_edges` 180, suite total 19,671 (queue 2,117 + history 17,554) on both pins. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Execute `TimeSync.cfg`, `InputQueue.cfg` and `Rollback.cfg` as direct positive TLA+ models with reviewed-digest binding, unique output/metadir and fail-closed outcomes; resolve four archived negative-control configs as intentional divergences. | `scripts/oracle/formal_controls.py`, `scripts/oracle/test_formal_controls.py`, `docs/oracle.md`, `docs/reference/INVENTORY.md`, `docs/reference/parity-ledger.json` | Offline TLC receipt with 4 controls + 4 models; 27 focused oracle tests and 31-file `make test-oracle` pass; inventory 45 deferred / 0 pending. |
| 2 | Add direct certified-freeze queue coverage and session freeze validation edge coverage with seven targeted mutants. | `tests/unit/test_input_queue.gd`, `tests/unit/test_peer_drop_history.gd`, `scripts/reference/ownership_probes.py`, `docs/input-queue.md`, `docs/peer-lifecycle.md`, `docs/reference/INVENTORY.md`, `docs/reference/parity-ledger.json` | Focused both pins seed 1701: `certified_freeze` 301, `freeze_validation_edges` 180 assertions/repeat; 24 cases / 19,671 assertions/repeat. |
| 3 | Add two-cut coordinated-drop recording/replay with callback/expert validation and slot-specific rewrite controls. | `tests/unit/test_replay_drop.gd`, `scripts/reference/ownership_probes.py`, `docs/oracle-replay.md`, `docs/reference/INVENTORY.md`, `docs/reference/parity-ledger.json` | Focused both pins: `two_cut_drops` 258 assertions/repeat; two production mutants failed named assertions; `peer_drop_replay` sanity passed both pins. |
| 4 | Record durable verification lessons and reconcile queue evidence after merge. | `.llm/knowledge/harness-tooling.md`, `.llm/knowledge/gdscript-runtime.md`, issue comments | Harness lint and knowledge entries reviewed with this retrospective. |

## Prune Ledger

- Fixed at source: removed non-reproducible negative-control state counts;
  documented TLC early-stop variance and banner handling; corrected
  certified-freeze ledger summary and assertion totals; removed the ambiguous
  untyped array assertion and doc phrase.
- Retired: the stale session-809 claim that no decisions or statuses changed;
  no earlier deferred decision was reopened.
- Added durable facts: expected-failure TLC counts vary with worker order while
  exhaustive positive companions/models stay stable, and fail-closed Error-line
  parsing must allow TLC's exact counterexample banners; typed GDScript
  `PackedByteArray` parameters coerce matching arrays at call entry.
- Verify on touch: `make gate`, `make test-oracle`, `make test-reference`,
  `formal_controls.py --offline`, focused both-pin three-suite run,
  `inventory.py`, `make lint-source`.

## Outcome

- State: findings-acted; fresh delta review approved all five fixes.
- Follow-ups: 45 deferred families remain under #13/#20/#24/#25/#27/#30/#31/
  #33/#34/#42/#48/#49/#50; direct positive model checks do not replace the
  narrower runtime projections, signed-truncation or fair-liveness limits;
  browser/native replay and release coverage remain open with #34/#45/#44.
  No production runtime code changed.
