# Retrospective: 2026-12-23 formal and simulation infrastructure audit

## Work Under Review

- Scope: extend the bounded queue freeze projection with an idempotent
  refreeze row and control, add a seeded replay-decode mutation corpus, audit
  the remaining 110 source families under `specs/tla` (66),
  `scripts/verification` (17), `tests/simulation` (20), five fuzz targets and
  two `tests/network` families, and correct stale
  protocol/corpus documentation. Diff: 11 files (1,616 insertions / 588
  deletions); `docs/reference/parity-ledger.json` changes 1,855 lines and
  `INVENTORY.md` gains a new audit section.
- Trigger: large change plus external source audit; coordinator session
  addressing #13, #20, #34, #44, #48 (with replay evidence for #45).
- Evidence base: `inventory.py` on the pinned archive, `test_inventory.py`,
  coverage tests, `queue_formal.py` on both pinned engines, focused
  `test_input_queue.gd::frozen_delay` and `test_replay.gd::rejects_malformed_files`,
  `make test-oracle`, `make gate`, `make lint-source`, `make lint-llm` and
  current-head CI.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The frozen-queue TLA projection did not model an idempotent second `freeze_at`: Godot returns OK on an already-frozen queue, while the pinned `FreezeAt` action is guarded by `~frozen`. Adding the refreeze row before the adapter change made TLC deadlock at the refreeze row (transition 6, `traceIndex = 5`). | test gap (fixed) | Red receipt `.cache/session803/refreeze-red/freeze-observed/tlc.log`; adapter now maps accepted freeze while frozen to `UNCHANGED vars`. Green on 4.3 and 4.7.2: 11 transitions / 12 distinct states; stale-value control rejected at transition 8; refreeze-rollback control rejected at transition 7 (`.cache/session803/refreeze-green{43,472}/receipt.json`). `test_input_queue.gd::frozen_delay` pins idempotent refreeze and value preservation. |
| 2 | 110 formal, verification-tooling, simulation, fuzz and network families were still pending, including 37 files with no lexical markers (TLA modules, trace docs and JSON corpora). Top-level family decisions can record reviewed zero-marker families without weakening scope marker validation. | inventory gap (fixed) | `inventory.py` verified 741 files / 401 families; all three directories now have zero pending families; pending unscoped families dropped 275 -> 172, pending statuses 346 -> 236. `test_inventory.py` passes 14 tests. |
| 3 | `docs/oracle-p2p.md` still claimed Godot accepted overlapping flights past a missing reference while upstream dropped them. `input_endpoint.gd` now implements the pinned missing-reference staging gate and `test_input_endpoint.gd::reference_skip` pins it, matching `docs/protocol.md`. | stale documentation (fixed) | Session-803 simulation audit compared the four pinned corpus fixtures with current endpoint code; corrected the paragraph to describe the shared gate and the rapid schedule choice as a corpus choice, not a behavior exclusion. |
| 4 | `docs/reference/INVENTORY.md` claimed sticky mismatch and timeout remained separate/unprojected for `SyncHandshakeV1`, although `handshake_formal.py` implements both projections and controls. | stale documentation (fixed) | `handshake_formal.py:65-101,156-246,342-392`; row updated to say matching, mismatch and timeout are projected, with fair liveness upstream-only. |
| 5 | `docs/reference/README.md` primary references still pinned Fortress `d124c890` while the reviewed baseline is `25e8020d`, and the reference names files present at the current pin. | stale documentation (fixed) | Updated four primary reference links to `25e8020d1a5fd40c4f16b37f97b5ec5329a8566d`; `make lint-llm` and `make lint-source` pass. |
| 6 | The replay decoder had no seeded arbitrary-byte mutation corpus even though upstream `fuzz_replay_decode` requires no panic and round-trip for accepted bytes. | test gap (fixed) | Added 512 deterministic mutations to `test_replay.gd::rejects_malformed_files`; accepted mutations must re-encode byte-identically. Focused run passed on both pins. |
| 7 | Several models have no local TLA refinement, and the simulation audit found concrete uncovered axes: mixed reliable-delay/unreliable-loss classes in one mesh, 16,384-step/PeerStall endurance, exact D14 five-player replay, same-step two-target graceful removal and the 128-entry pending-output boundary. | limits/follow-ups | Recorded per-family in `parity-ledger.json` and `docs/reference/INVENTORY.md#scoped-formal-and-simulation-infrastructure-audit`; no unsupported behavior claimed; #34/#48/#49/#50 remain open. |
| 8 | `make test-reference` under full parallel load had one unrelated transient `test_owned_process` failure; the isolated case passed immediately. | environment/tooling fact | Full run reported 56/57 files with `test_an_interrupt_survives_a_sweep_anomaly_and_still_reaps` unconfirmed; isolated `unittest` passed in 0.014 s. Final delivery reran the relevant inventory/coverage checks. |
| 9 | Fresh-context adversarial review of the first candidate found three blockers and four advisories: deleting the previously covered `bounded-configuration-rejection` scope, unqualified Python unittest identities in `schedule.rs`, missing `unconfirmed_fallback` mapping for CoordinatedPeerDrop companions, stale line counts/citations, the replay mutation test not checking refused-decode state preservation, a wrong refreeze sample guard, and fair/mismatch prose overclaiming projections. CodeRabbit also flagged a missing value-only confirmed-read control and too-permissive Python qualifier shape. | review findings (fixed) | `supported_decisions` count restored to 58 decisions / 87 identities; all 11 Python identities resolve to registered cases; `inventory.py` requires exactly `Class.method` in ledger validation (`identity_errors`/`scoped_decisions`) without changing receipt-binding error precedence, and `test_inventory.py` has 15 tests; re-review confirmed `test_coverage.py` still passes. Stale counts/ranges and fair/mismatch prose corrected, including four deferred SyncHandshakeV1 rationales; `test_replay.gd` reuses one replay and asserts every refused decode preserves prior bytes; `refreeze_control` selects the frame-1 read and guards `02`; `confirmed_value_control` rejects a wrong confirmed read value at transition 7 on both pins. |


## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Extend `QueueFreezeObservedTrace.tla` for accepted refreeze no-op; add refreeze scenario and rollback control; add queue unit assertions. | `scripts/oracle/queue_formal.py`, `scripts/oracle/tla/QueueFreezeObservedTrace.tla`, `tests/unit/test_input_queue.gd`, `docs/input-queue.md` | `queue_formal.py --offline` both pins: 11 transitions / 12 states, controls at transitions 8 and 7; focused `frozen_delay` passes. |
| 2 | Add seeded replay mutation assertions and map upstream fuzz obligations. | `tests/unit/test_replay.gd` | Focused `rejects_malformed_files` passes on both pins; `make test-oracle` passes 29 files. |
| 3 | Record reviewed family decisions for all 110 formal/tooling/simulation/fuzz/network families, finalizing six existing scoped parents and covering 37 zero-marker files. | `docs/reference/parity-ledger.json`, `docs/reference/INVENTORY.md` | `inventory.py` 741 files/401 families; `test_inventory.py` 14 OK; `test_coverage*.py` OK. |
| 4 | Correct stale protocol/corpus and pin-reference documentation; record the ported-gate documentation lesson. | `docs/oracle-p2p.md`, `docs/reference/INVENTORY.md`, `docs/reference/README.md`, `.llm/knowledge/transport-tooling.md` | `make lint-source` 771 files/0; `make lint-llm` OK. |
| 5 | Address adversarial review blockers and advisories; restore covered scope, fix Python identities and timeout mapping, tighten control/refusal assertions, correct citations and fair/mismatch prose. | `docs/reference/parity-ledger.json`, `scripts/reference/inventory.py`, `scripts/reference/test_inventory.py`, `scripts/oracle/queue_formal.py`, `tests/unit/test_replay.gd`, `docs/reference/INVENTORY.md` | `test_inventory.py` 15 OK; Python identity validation over all ledger mappings; queue_formal both pins; focused replay tests both pins; `make gate`. |
| 6 | Run current-head gate and ship evidence. | branch head / PR | Recorded in session log and issue comments after merge. |

## Prune Ledger

- Fixed at source: `docs/oracle-p2p.md` missing-reference exclusion prose,
  `docs/reference/INVENTORY.md` handshake row, `docs/reference/README.md`
  primary pin links.
- Updated on touch: `.llm/knowledge/transport-tooling.md` gains the
  ported-gate documentation check row; `docs/input-queue.md` documents the
  refreeze projection and control.
- Considered but left: no new skill; the audit method stays in the session log
  and existing verification policy; no duplicate knowledge entry added.
- Verify-on-touch: `make gate`, `make test-oracle`, `make lint-source`,
  `make lint-llm`, `inventory.py`, `test_inventory.py`, `queue_formal.py` on
  both pins.

## Outcome

- State: findings-acted
- Follow-ups: 172 unscoped families remain (docs/wiki/skills, `tests/common`,
  remaining fuzz metadata, benchmarks and browser fixtures) for later #13 slices;
  exact mixed-transport mesh, long PeerStall/ring-recycling, D14 replay,
  same-step two-target drop and 128-entry output cap cases remain under
  #34/#48; unported CoordinatorFailover/NPeer/SpectatorFailover/fair-handshake
  models stay deferred under #48/#49/#50; #13/#20/#34/#44/#48 remain open for
  wider acceptance.
