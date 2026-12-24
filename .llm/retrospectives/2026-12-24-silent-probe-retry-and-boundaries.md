# Retrospective: 2026-12-24 silent-probe retry, aggregation model and max width

## Work Under Review

- Scope: fix the red Nightly mixed-browser room through an unanswered
  silent-channel quality probe retry; execute the pinned
  `FrameAdvantageAggregation` model with a fold mutant; add a real
  maximum-width 65536-byte two-peer session with replay round-trip and
  playback; reconcile documentation, ledger mappings and ownership inventory.
- Issues addressed: #38, #75 (fallback restoration and mixed-browser
  recovery), #20 (bounded formal model execution), #34 and #45 (maximum
  width simulated/replay evidence), #13 (parity ledger mappings), #44
  (launch queue reconciliation).
- Diff: `signalfish_fallback.gd` probe retry state and logic, new
  `test_signalfish_fallback_failure.gd::probe_loss_retry`, new
  `test_peer_session.gd::max_width_record_replay`, `pacing_formal.py`
  aggregation model and mutant, new `test_pacing_formal.py`, oracle,
  ledger, fallback/CHANGELOG/knowledge documentation.
- Trigger: large change (>300 lines, >10 files), production bug found
  from red main Nightly evidence, and new verification tooling.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | A released fallback page held a restored-channel direct probe pending until one full `direct_silence_us` window passed after a lost report or reply. Later quality reports while `silent.token` was pending were sent only over relay (`waiting` gate in `_queue_relay_or_probe`), so each failed probe cycle cost a whole silence window before retrying. | production bug (fixed) | Nightly 51499928931 on main `82daca6a` failed only `Nightly SignalFish chromium-firefox WebRTC 4.3 mixed` in `browser_mesh_8-mixed-browser-chromium` at `online_wide_mesh.cjs:303`: seat 0/slot 1 had `relay_peers=[slot6]` with replacement channel open and all 7 direct slots, while seat 1/slot 6 restored direct. Prior archived room `nightly-main-764` had the same one-sided shape. |
| 2 | `SilentRoute` did not retain the outstanding quality probe packet or its batch dispatch time, so retrying could not preserve the original freshness anchor. The fix resends the same probe report on later quality reports, keeps the original `sent_at` anchor, and suppresses re-arming a token whose reply won the same poll. | production fix | `_proof_fixture` in `test_signalfish_fallback_failure.gd::probe_loss_retry`: red on both pins (85 assertions/run, 4 failures: retry `actual=1 expected=2`, expired replacement `actual=2 expected=3`); green 16 cases x 2 fresh runs on 4.3 and 4.7.2 (`probe_loss_retry` 89 assertions/run, 0 failures). Focused local single-room mixed-browser probe passed on both pins with `relay_peers=[]` after restoration (4.3: 1,277 comparisons/22 controls; 4.7.2: 1,652/22). |
| 3 | The pinned `FrameAdvantageAggregation.tla`/`.cfg` pair was deferred in the ledger with no direct positive TLC execution or fold mutant, and the runtime pacing trace did not explicitly cite `FoldMatchesMaxSemantic` as the model invariant. | verification gap (fixed) | `pacing_formal.py` now runs the pinned pair: 900,877 generated / 26,244 distinct / 0 queued / exit 0; the disconnected-inclusion fold mutant is rejected with exit 12 and `Error: Invariant FoldMatchesMaxSemantic is violated.` (471 generated / 230 distinct / 215 queued). The runtime trace consumes 69 transitions (70 distinct states); controls reject at transitions 1, 68 and 65. New `test_pacing_formal.py` has 6 passing tests. |
| 4 | Maximum supported input width 65536 had config/endpoint geometry checks but no real multi-peer session, rollback, recording or replay playback at that width. | test gap (fixed) | New `test_peer_session.gd::max_width_record_replay` runs a bounded two-peer session at width 65536, packet cap 131200, delay 1, window 8, capacity 24 and storage within 16 MiB. It forces withheld/reordered inputs and real rollback, compares every confirmed frame to an independent original-input reference, captures/decodes a v6 replay, and plays it through callback and expert callbacks. 379 assertions per repeat, 0 failures on both pins (two invocations each). Mutants (`MAX_INPUT_WIDTH` 65535, dropped last byte, flipped last byte) failed the named assertions. |
| 5 | The aggregation model remains deferred for release because runtime evidence projects one observed fold trace but not the model's own `SetAverage`/`SetConnectedCount`/`RecommendWait` transitions or three-remote partial-handle states. The maximum-width case remains a bounded local two-peer fixture; browser/native build replay and full release coverage remain open. | release limit | Ledger keeps `FrameAdvantageAggregation.{tla,cfg}` deferred with updated evidence; `docs/reference/INVENTORY.md` and `docs/oracle.md` record bounds. `coverage.py --release` is not claimed green. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Retry the outstanding silent-channel quality probe on later reports while preserving its anchor and cleaning raced tokens. | `addons/fortress_rollback/transport/signalfish_fallback.gd` | Red 85 assertions/4 failures per run both pins; green focused failure suite both pins; fallback, fallback-mesh and failure suites pass. |
| 2 | Pin probe retry, raced reply and stale retry anchors in unit coverage. | `tests/unit/test_signalfish_fallback_failure.gd`, `ownership_probes.py` | `probe_loss_retry` 89 assertions/run, 16 cases x 2 fresh runs per pin. |
| 3 | Execute the pinned aggregation model and fold mutant in the nightly formal launcher and cover parser/runner controls. | `scripts/oracle/pacing_formal.py`, `scripts/oracle/test_pacing_formal.py`, `docs/oracle.md`, `docs/reference/INVENTORY.md` | Both pinned editors: 69 observed transitions / 70 states, model 26,244 states, mutant rejected; `./scripts/oracle/test_pacing_formal.py` 6 tests; `make test-oracle` 30 files. |
| 4 | Add maximum-width peer session recording and replay coverage and map it in the ledger/inventory. | `tests/unit/test_peer_session.gd`, `docs/reference/parity-ledger.json`, `docs/reference/INVENTORY.md` | Focused both-pin invocations and full `test_peer_session.gd` 26 cases / 12,987 assertions; `make gate` exit 0. |
| 5 | Update user-facing fallback/replay documentation and durable transport knowledge. | `docs/signalfish-fallback.md`, `CHANGELOG.md`, `.llm/knowledge/transport-tooling.md` | `make lint-source` 772 files / 0 violations; `make lint-llm` OK. |

## Prune Ledger

- Fixed at source: fallback docs now describe retry of an outstanding probe
  and its preserved freshness anchor; `CHANGELOG.md` records the user-visible
  recovery behavior.
- Updated on touch: `transport-tooling.md` records the silent-probe retry
  invariant and the one-sided archival evidence; `docs/oracle.md` and
  `INVENTORY.md` record exact model state counts, mutant invariant, runtime
  handles and remaining projection limits; ledger replay mappings gain the
  maximum-width case.
- Retired: "ordinary reports continue over relay only" assumed no probe retry
  was needed; the acknowledged limit now names the one-cycle retry behavior.
- Verify on touch: `make gate`; `make test-oracle`; `make test-reference`;
  focused fallback failure suite on both pins; focused max-width invocation
  on both pins.

## Outcome

- State: findings-acted.
- Follow-ups: `FrameAdvantageAggregation` remains explicitly deferred for
  release coverage until the model's own transitions and broader partial-handle
  states are projected; browser/native maximum-width replay comparison remains
  under #34/#45. The hosted Nightly room was not reproduced with the exact
  stuck shape locally; the fix is supported by the red unit fixture, the
  one-sided archived failure shape and focused single-room probes on both pins.
