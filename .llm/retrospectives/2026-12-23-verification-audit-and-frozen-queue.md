# Retrospective: 2026-12-23 verification audit and frozen queue repeat

## Work Under Review

- Scope: add a bounded frozen-queue repeat projection through the pinned
  `InputQueue.tla` model, harden queue trace validation, pin a multi-local
  peer delay refusal and record 25 reviewed verification, simulation, session,
  network, fuzz and benchmark applicability scopes under #13 with
  #20/#34/#44 reconciliation. Diff before this artifact: 10 files,
  +1,267/-13 (`docs/reference/parity-ledger.json` adds 881 lines / 25 scopes;
  new `scripts/oracle/tla/QueueFreezeObservedTrace.tla`).
- Trigger: large change (>10 files and >300 ledger lines), external source
  audit and adversarial-review findings.
- Evidence base: queue_formal.py on both pinned engines, queue contract tests,
  `make test-oracle`, `inventory.py` and its 14 tests, lint checks, focused
  `test_peer_session.gd::multiple_locals`, full local `make gate` and PR CI.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The first frozen-repeat scenario froze at the latest added frame, so the projection was degenerate: replacing production `_last_actual = agreed.bytes.duplicate()` with `_last_actual = _last_actual.duplicate()` preserved every observed byte and passed both TLC runs. | test gap (fixed) | Adversarial review blocker. New scenario adds `0=01,1=02,2=03`, freezes at earlier frame 1, clears the production correction marker with `reset`, and checks that first post-cut frame 2 returns disconnected `02` while later tail frame 4 also repeats `02`, not `03`. That catches both latest-value mutations and `_frozen_frame = _last_added`/`frame + 1`. `queue_formal.py --offline` on both pins: `frozen-repeat` consumes 10 transitions / 11 distinct states; control raises the first disconnected read to latest `03` and TLC rejects at transition 7. Receipts `.cache/session802/queue-formal-final-{4.3,4.7.2}/receipt.json` show `working_tree_dirty=false`. |
| 2 | The queue trace contract accepted malformed per-kind records (for example an add with `accepted=false`, `bytes="zz"`, `status="disconnected"`), and the Godot observer mapped any unknown OK status to `predicted`. | validation gap (fixed) | `scripts/oracle/queue_contract.py` now validates per-kind frame/bytes/status shapes; `tests/oracle/queue_trace.gd` fails unknown statuses; `test_queue.py::test_record_shape_validation_is_kind_specific` covers 13 invalid shapes and passes with 7 queue/formal tests OK. |
| 3 | Several reviewed rationales overclaimed or mis-cited pinned sources: nonexistent freeze transitions in `invariants.rs`, sparse-save helpers in `input_delay.rs`, `docs/session.md` citations and a missing `loss` mapping in `p2p.rs`, Rust-vs-Godot wording for two formal launchers in `differential.rs`, inaccurate line ranges in `oracle.rs`/`shrink.rs`/`metamorphic.rs` and a `shriners` typo. | documentation accuracy (fixed) | Adversarial advisories 2-6; corrected in `docs/reference/parity-ledger.json` against pinned line checks (`invariants.rs` tests at 77-1389, `oracle.rs` tests at 1481-2835, `shrink.rs` tests at 1104-2269, `metamorphic.rs` tests at 210-1107). |
| 4 | `docs/reference/INVENTORY.md` said only zero-marker families remained pending although many non-zero-marker families remain unreviewed; `docs/input-queue.md` dropped reclamation and rollback from confirmed-overwrite exclusions without adding them to the new projection. | documentation scope (fixed) | Adversarial advisories 8-9; inventory now names examples of pending non-zero-marker families, and input-queue restores reclamation/rollback outside the confirmed-overwrite projection while documenting frozen-repeat bounds. |
| 5 | The pinned `InputQueue.tla` `InputValue` domain is `0..3`; using larger sample bytes fails TLC for the wrong reason. | model boundary (technique) | `specs/tla/InputQueue.tla` `InputValue == 0..3`; scenario samples `01`, `02`, `03` stay in domain. |
| 6 | The 25-family applicability audit found no missing supported runtime behavior: upstream verification, simulation, network, fuzz and benchmark assets are test-only carriers or tooling divergences with local cases/launchers. | audit | `docs/reference/INVENTORY.md#scoped-verification-simulation-and-infrastructure-audit`; `inventory.py` verified 741 files / 401 families; `test_inventory.py` 14 tests OK; pending unscoped families 300 -> 275, leaving only `fortress:src/sessions/hot_join.rs` pending under `fortress:src/**` (#50). |
| 7 | The Godot test launcher fails an otherwise green run with `failure: source_changed` if a tracked file is edited during execution. | tooling fact | A mid-gate `INVENTORY.md` edit turned 150 passing suites into exit 2; recorded in `.llm/knowledge/harness-tooling.md`; rerun on committed tree exited 0. |
| 8 | Remaining gaps are concrete: zero-marker model/corpus/tooling fixtures and hot join; `tests/network/soak.rs` long-run boundedness, arbitrary-byte codec fuzz corpus and memory-benchmark acceptance; #13/#20/#34/#44 remain open for wider acceptance. | limits/follow-ups | Subagent audit reports and `docs/reference/INVENTORY.md`; no unsupported runtime behavior claimed. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add earlier-cut `frozen-repeat` scenario, TLA adapter and latest-value control; map reset conditionally to modeled `ResetPrediction` and document marker limits. | `scripts/oracle/queue_formal.py`, `scripts/oracle/tla/QueueFreezeObservedTrace.tla`, `docs/input-queue.md` | queue_formal on Godot 4.3 and 4.7.2: 10 transitions, 11 states, control rejected at transition 7, receipts clean. |
| 2 | Add per-kind queue trace validation and unknown-status refusal; pin schema and shape regressions. | `scripts/oracle/queue_contract.py`, `tests/oracle/queue_trace.gd`, `scripts/oracle/test_queue.py` | `PYTHONPATH=scripts/oracle python3 -m unittest test_queue test_queue_formal`: 7 tests OK; `make test-oracle`: 29 files, 0 failed. |
| 3 | Add multi-local peer delay refusal assertions discovered by the audit. | `tests/unit/test_peer_session.gd::multiple_locals` | Focused seed 1701 run passed; full local `make gate` selected all 150 unit suites. |
| 4 | Record 25 reviewed scopes, correct rationales, pending statement and exclusion limits. | `docs/reference/parity-ledger.json`, `docs/reference/INVENTORY.md`, `docs/input-queue.md` | `inventory.py` verified 741 files / 401 families; `test_inventory.py` 14 tests OK; `make lint-source` 771 files 0 violations; `make lint-llm` OK. |
| 5 | Record the source-snapshot gate failure mode in harness knowledge. | `.llm/knowledge/harness-tooling.md` | `make lint-llm`; pre-commit harness checks passed. |
| 6 | Re-review current head after one fix round and run final local gate before delivery. | branch `session-802-applicability-audit`, PR #802 | Recorded in session progress and final delivery evidence; full `make gate` exit 0 on final commit. |

## Prune Ledger

- Fixed at source: `docs/reference/parity-ledger.json` rationales now cite the
  actual pinned source lines, launcher roles, docs and test IDs; removed the
  false `invariants.rs` freeze and `input_delay.rs` sparse-save claims and
  the wrong `docs/session.md` citation.
- Updated on touch: `docs/reference/INVENTORY.md` formal-applicability row
  names the bounded retained-cut freeze projection and its limits; pending
  wording no longer overstates the reviewed set. `docs/input-queue.md`
  restores reclamation/rollback exclusions and documents the earlier-cut
  scenario, reset handling and remaining limits.
- Considered but left: no new skill is needed; queue-formal procedure stays in
  `docs/input-queue.md` and tooling caution stays in harness knowledge.
- Verify-on-touch: `make gate`, `make test-oracle`, `make lint-source`,
  `make lint-llm`, `inventory.py` + `test_inventory.py`, queue_formal on both
  pins.

## Outcome

- State: findings-acted
- Follow-ups: #13/#20/#34/#44 remain open for their wider acceptance;
  zero-marker model/corpus/tooling fixtures, `tests/network/soak.rs`
  long-run boundedness, arbitrary-byte codec fuzz corpus, memory-benchmark
  acceptance and `fortress:src/sessions/hot_join.rs` (#50) remain pending.
