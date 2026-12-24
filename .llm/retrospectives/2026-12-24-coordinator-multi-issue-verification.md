# Retrospective: 2026-12-24 coordinator multi-issue verification

## Work Under Review

- Scope: one session PR branched from `main` at `96ef77c3` (`PR #807`) adds four
  independent, test-only verification slices across seven open issues (#20,
  #13, #34, #48, #27, #45 and #44): the pinned positive
  `SyncHandshakeV1Mismatch.cfg` fair-delivery model, a bounded fair-delivery
  handshake witness, checksum-disabled receive and quality-poll cadence cases,
  snapshot metadata queries with exact cap boundaries, and an eight-player
  lossy graceful-drop recording/replay witness.
- Issues selected as coordinator: #20/#13 formal fair-liveness evidence,
  #13/#34/#48 checksum and cadence audit gaps, #27/#45/#34 snapshot queries and
  eight-player replay, plus #44 launch-queue reconciliation.
- Trigger: cumulative test/documentation change over >10 files with a fresh
  three-subagent parallel implementation and a fresh-context adversarial
  review.
- Evidence base: integrated HEAD `d199c666`; `make gate` exit 0 (150-unit-suite
  test-changed run, both-pin compile 295 project + 39 probe scripts, 25
  harness files, 313 formatted files, 773 source-width files); `make
  test-oracle` 31/31 files; `make test-reference` 57/57 files;
  `inventory.py` verified 741 files / 401 source families; formal controls
  reproduced four counterexamples and verified the positive mismatch model
  (4,320 distinct states); focused both-pin six-suite run passed 76 cases with
  zero failures; mapped quality suites now 44 records / 30,233 assertions per
  repeat; `SyncHandshakeV1Mismatch.cfg` run in its own TLC metadir and receipt
  row.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The checksum/quality documentation and quality ledger rationale kept the earlier 38-record / 11,959-assertion mapped-suite totals after adding `quality_cadence` and `disabled_checksums`. | evidence drift (fixed) | Adversarial review finding 1; re-ran the three mapped suites at seed 1701 on both pins: 44 records (13 endpoint / 19 peer / 12 codec) and 30,233 assertions per repeat (4,252 / 19,868 / 6,113); fixed in `d199c666`. |
| 2 | Snapshot cap constants (65,536 slots; 16,777,216 bytes; 67,108,864-byte budget) were described as covered by `metadata_queries` without exact boundary assertions, so off-by-one cap mutations could survive. | test gap (fixed) | Adversarial review finding 2; `test_snapshot_history.gd:459-465` now pins accepted/refused pairs at all three boundaries; 181 assertions per repeat on both pins. |
| 3 | The generation monotonicity claim compared the renewed save only against the first generation and refused only that old generation, missing a reset to an intermediate generation. | test gap (fixed) | Adversarial review finding 3; `test_snapshot_history.gd:407-430` now compares against `replacing.generation` and refuses every prior generation through `inspect` and `begin_load`. |
| 4 | The fair-handshake documentation claimed loss, duplication and reordering counts were bounded while the test bounded only retry count. | evidence overclaim (fixed) | Adversarial review finding 4; `test_peer_session.gd:386-393` bounds all four counts by `FAIR_HANDSHAKE_RETRY_BOUND` (8); per-peer progress-before-single-completion event assertions added after CodeRabbit review on PR #808; 216 assertions per repeat on both pins; docs corrected. |
| 5 | The checksum/quality evidence paragraph claimed no ledger mapping changed while the snapshot slice added `metadata_queries` mappings. | evidence precision (fixed) | Adversarial review finding 5; `docs/reference/INVENTORY.md:4190-4193` now scopes the statement to the checksum/quality slice; snapshot/replay evidence records its mappings separately. |
| 6 | The positive `SyncHandshakeV1Mismatch.cfg` sibling config only extends `SyncHandshakeV1.tla`; running it against the wrapper filename or without its own output/metadir could misattribute or omit the positive verdict. | formal tooling gap (fixed) | `scripts/oracle/formal_controls.py` registers `POSITIVE_MODELS = (SyncHandshakeV1Mismatch.cfg, SyncHandshakeV1.tla)`, binds reviewed digests, records `positive_models`, and rejects mutation/missing/tool/parse/timeout/zero-state outcomes; local run printed `SyncHandshakeV1Mismatch: verified (4320 distinct states)` with receipt `working_tree_dirty=false`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Execute and receipt the pinned positive fair-delivery mismatch model with fail-closed tests, and add a bounded fair-delivery Godot handshake witness. | `scripts/oracle/formal_controls.py`, `scripts/oracle/test_formal_controls.py`, `tests/unit/test_peer_session.gd`, `docs/oracle-handshake.md`, `docs/oracle.md`, `docs/reference/INVENTORY.md` | 26 oracle tests OK; formal controls exit 0 with 4 controls + 1 positive model; focused `handshake_fair_delivery` 216 assertions/repeat both pins. |
| 2 | Cover checksum-disabled reports/tracker behavior and steady-state quality-report cadence with deterministic local tests and source-observed limits. | `tests/unit/test_peer_lifecycle.gd`, `tests/unit/test_peer_checksum_repair.gd`, `tests/unit/test_endpoint_lifecycle.gd`, `docs/input-exchange.md`, `docs/reference/INVENTORY.md`, `docs/reference/parity-ledger.json` | focused 13/636/124 assertions/repeat both pins; four targeted mutants failed named assertions; mapped suites 44 records / 30,233 assertions/repeat. |
| 3 | Cover snapshot metadata queries, exact cap boundaries and prior-generation refusal; extend lossy graceful-drop recording/replay to the eight-player maximum. | `tests/unit/test_snapshot_history.gd`, `tests/unit/test_peer_drop_replay.gd`, `docs/oracle-replay.md`, `docs/reference/INVENTORY.md`, `docs/reference/parity-ledger.json` | focused 181/23,915 assertions/repeat both pins; five-player case unchanged at 4,321 assertions; two targeted mutants/controls failed named assertions. |
| 4 | Reconcile launch queue #44 and issue evidence after merge, keeping release limits and 49 deferred families explicit. | Issue #44 and owning issue comments; this session log | Issue comments linked to merged PR and grouped qualification run. |

## Prune Ledger

- Fixed at source: checksum/quality mapped-suite totals now cite the current
  44-record / 30,233-assertion full three-suite run in inventory, input-exchange
  and ledger rationale; snapshot evidence states exact tested cap boundaries and
  latest-generation monotonicity; fair-handshake prose matches bounded counts.
- Retired: no old deferred decision or unsupported release claim was retired;
  exact Rust D14, 16,384-step/PeerStall, 4,000,000-frame soak, browser/native
  replay comparison and fair-liveness refinement remain explicit limits.
- Added durable facts: `.llm/knowledge/harness-tooling.md` records the base-module
  binding for positive TLA companions and the need to refresh cumulative audit
  totals after adding cases to mapped suites.
- Verify on touch: `make gate`, `make test-oracle`, `make test-reference`,
  focused six-suite both-pin run, `python3 scripts/reference/inventory.py`,
  `scripts/oracle/formal_controls.py --offline`.

## Outcome

- State: findings-acted.
- Follow-ups: #20/#13 formal fair-liveness refinement and release receipts,
  #34/#48 exact Rust schedules and sustained browser/native gates, #27/#45
  wider snapshot/replay platform acceptance, and #44 launch-queue
  reconciliation remain open with verified limits. No production runtime code
  changed.
