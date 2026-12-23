# Retrospective: 2026-12-23 completed source applicability audit

## Work Under Review

- Scope: complete the remaining 172 unscoped upstream source families and
  finalize all 64 pending scoped parent decisions in the parity ledger; add
  bounded regressions for the default 128-entry pending-output boundary,
  same-step two-target coordinated peer drop (with a production barrier fix),
  and five-player lossy graceful-drop recording/replay; reconcile stale
  inventory/protocol/replay documentation. Issues addressed: #13, #20, #34,
  #44, #45 and #48.
- Diff: ledger decisions for 236 families, `INVENTORY.md` completed-audit
  section and stale-prose reconciliation, `peer_drop_barrier.gd` same-turn
  roster exclusion, three regression additions in the endpoint/peer/drop/replay
  suites, ownership inventory and replay/lifecycle docs, CHANGELOG fix entry,
  two knowledge rows and this retrospective.
- Trigger: large change (>300 lines, >10 files) plus a production defect found
  by a new red test.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | 64 scoped families still carried `pending` parent decisions even though their named scopes were reviewed and mapped, so `release_decision_errors` continued to report every parent as unreviewed. | inventory gap (fixed) | Finalized each parent from its scopes while preserving scope objects: 5 covered/supported (union of covered-scope test IDs), 11 excluded, 48 divergent. `inventory.validate(..., release=True)` now reports only the 55 explicit deferred decisions plus the two expected global release-gate messages; 0 pending decisions remain across 401 families. |
| 2 | 172 unscoped families in docs/wiki, upstream `.agents/skills`, test infrastructure, examples, benchmarks, fuzz metadata and the unsupported hot-join source still lacked reviewed applicability decisions. | inventory gap (fixed) | Five parallel audit streams produced 236 decisions validated by `validate_decisions.py`; every mapped GDScript case and Python test identity was checked to exist, `inventory.py` verified 741 files / 401 families, and `test_inventory.py` passed 15 tests. |
| 3 | Historical pin-review rows 111/316 classify only the reviewed socket-metrics hunks of telemetry docs, while the full-file family decisions are intentional divergences with local diagnostic/statistics carriers; leaving that unexplained invited a false stale-doc reading. | documentation boundary (clarified) | `docs/reference/INVENTORY.md#completed-source-applicability-audit` records that pin reviews remain historical hunk classifications and the full-file `docs/telemetry.md`/`wiki/Telemetry.md` decisions map to local carriers. |
| 4 | Two peers leaving in the same service turn failed closed: the first barrier's fixed participant list still named the second target, so observing its joint departure aborted the pending operation and terminated both survivors. | production bug (fixed) | New `same_step_multi_drop_majority` failed 57 assertions with two `participant_lost` terminations, no frozen slots and no `peer_dropped` events before the fix. `_exclude_simultaneous_departure` updates the roster/digest only for an unanswered same-turn barrier; post-fix focused case passed 1,138 assertions per repetition and all 24 drop suites plus 105 changed unit suites passed on 4.7.2. Progressed or later participant loss still fails closed through unchanged assertions. |
| 5 | The default 128-entry pending-output boundary was only exercised by small-capacity and option-validation tests, leaving the exact 128 accepted / 129 refused / ACK release recovery path unpinned. | test gap (fixed) | Added `test_input_endpoint.gd::pending_output_boundary` (306 assertions) and `test_peer_session.gd::pending_output_boundary` (788 assertions); a `>=` to `>` mutation at `input_endpoint.gd:246` failed 15 endpoint and 7 peer-session assertions. |
| 6 | The D14 five-player lossy graceful-drop limit had only three-peer donor-recovery replay coverage and no bounded five-player recording/replay analogue. | test gap (fixed) | Added `test_peer_drop_replay.gd::five_player_lossy_graceful_drop` (4,321 assertions per repetition) with seeded 5-peer encoded loss/reorder, donor backfill, repeated certified cut, byte round-trip and callback/expert playback; a replay cut-row mutant failed 137 assertions per repetition. |
| 7 | Upstream test fixtures carry stale tool pins (`tests/godot-emscripten` names Godot 4.7.1/Emscripten 4.0.20/Playwright 1.65.1 while local pins are 4.3/4.7.2, Emscripten 3.1.74, Playwright 1.64.1); `benches/input_queue.rs` benchmarks `Frame` primitives, not `InputQueue`. | source facts recorded | Ledger decisions cite the actual pinned files and record the emscripten/build wrappers as outside the supported pin set rather than claiming local parity; benchmark obligations map to local driver/session cases. |
| 8 | 55 decisions remain explicitly `deferred` to owning issues (#20, #24, #25, #27, #30, #31, #33, #34, #42, #48, #49, #50) and any deferred decision still blocks `coverage.py --release`. | release limit | `semantic_audit_complete` stays false and no coverage certification is claimed; `INVENTORY.md` and the ledger record the owners and remaining axes. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Completed all remaining applicability decisions and finalized scoped parents. | `docs/reference/parity-ledger.json`, `docs/reference/INVENTORY.md` | `inventory.py` 741/401; `test_inventory.py` 15 OK; `validate_decisions.py` 236 decisions; release validation only deferred blockers. |
| 2 | Fixed same-turn multi-target barrier roster and added its regression. | `addons/fortress_rollback/core/peer_drop_barrier.gd`, `tests/unit/test_peer_drop_simultaneous.gd`, `docs/peer-lifecycle.md`, `CHANGELOG.md` | Focused red 57 failures -> green 1,138 assertions; 24 drop suites, `test_peer*.gd` and 105 changed unit suites pass (4.7.2); both-pin focused suite pass. |
| 3 | Added default 128 pending-output boundary tests. | `tests/unit/test_input_endpoint.gd`, `tests/unit/test_peer_session.gd`, `scripts/reference/ownership_probes.py` | Endpoint 306 and peer 788 assertions; boundary mutant failed 15/7 assertions; `make gate` exit 0 pre-commit. |
| 4 | Added five-player lossy graceful-drop replay regression and docs. | `tests/unit/test_peer_drop_replay.gd`, `docs/oracle-replay.md`, `scripts/reference/ownership_probes.py`, ledger D14/census mappings | Focused 4,321 assertions twice; replay cut-row mutant failed 137; focused both-pin run passed. |
| 5 | Recorded durable lessons and reconciled stale pending prose. | `.llm/knowledge/harness-tooling.md`, `.llm/knowledge/transport-tooling.md`, `docs/reference/INVENTORY.md` | `make lint-source` 771 files/0 after edits; `make lint-llm` pending final gate. |

## Prune Ledger

- Fixed at source: `docs/reference/INVENTORY.md` opening, "remain pending"
  statements, session-803 limit prose, D14/census rationales,
  `docs/peer-lifecycle.md`, `docs/oracle-replay.md`, `CHANGELOG.md` and
  ownership inventory expectations.
- Updated on touch: `harness-tooling.md` gains the scoped-parent
  finalization rule; `transport-tooling.md` gains the same-turn barrier roster
  rule and its red/green evidence.
- Considered but left: historical pin-review hunk classifications remain
  unchanged as provenance, with the full-file mapping reconciled in
  `INVENTORY.md`; no new skill was added because the workflow fits existing
  audit/verification policy and knowledge notes.
- Verify-on-touch: `python3 scripts/reference/inventory.py`;
  `python3 -m unittest scripts/reference/test_inventory.py -q`;
  `make gate`; focused two-pin test run; `make test-oracle`;
  `make test-reference`; `make lint-source`; `make lint-llm`.

## Outcome

- State: findings-acted
- Follow-ups: 55 deferred decisions remain owned by #20/#24/#25/#27/#30/#31/
  #33/#34/#42/#48/#49/#50; exact Rust D14/16k schedules, mixed-class mesh
  simulation, browser/mobile release packaging and long-run soak remain
  explicit limits. Session PR and post-merge evidence are recorded in the
  issue and session log.
