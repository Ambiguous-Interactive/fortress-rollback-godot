# Retrospective: 2026-12-24 aggregation model and max-width replay

## Work Under Review

- Scope: execute the pinned `FrameAdvantageAggregation` model with a fold
  mutant inside the pacing launcher; add a real maximum-width 65536-byte
  two-peer session with recording, replay round-trip and callback/expert
  playback; update parity ledger mappings, ownership inventory and docs.
- Issues addressed: #20 (bounded formal model execution), #34 and #45
  (maximum width simulated session and replay evidence), #13 (parity ledger
  and inventory mappings), #44 (launch queue).
- Investigation recorded: main Nightly 51499928931 failed the 4.3 mixed
  browser eight-seat Chromium role room at `online_wide_mesh.cjs:303` with
  one page still reporting relay for slot 6 while its replacement direct
  channel was open. Local unstressed and stressed reproductions passed, and
  no exact hosted reproduction was obtained.
- Trigger: large change (>300 lines, >10 files) and new verification tooling;
  a speculative fallback probe-retry change was reverted after grouped
  qualification showed it kept the peer's direct receipt clock fresh in the
  four-seat silent room.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The pinned `FrameAdvantageAggregation.tla`/`.cfg` pair was deferred in the ledger without direct positive TLC execution or a fold mutant. | verification gap (fixed) | `pacing_formal.py` now runs the pinned pair: 900,877 generated / 26,244 distinct / 0 queued / exit 0. A disconnected-inclusion fold mutant is rejected with exit 12 and `Error: Invariant FoldMatchesMaxSemantic is violated.` (471 generated / 230 distinct / 215 queued). The runtime trace consumes 69 transitions (70 distinct states); controls reject at transitions 1, 68 and 65. New `test_pacing_formal.py` has 6 passing tests. |
| 2 | Maximum supported input width 65536 had config/endpoint geometry checks but no real multi-peer session, rollback, recording or replay playback at that width. | test gap (fixed) | New `test_peer_session.gd::max_width_record_replay` runs a bounded two-peer session at width 65536, packet cap 131200, delay 1, window 8, capacity 24 and storage within 16 MiB. It forces withheld/reordered inputs and real rollback, compares every confirmed frame to an independent original-input reference, captures/decodes a v6 replay and plays it through callback and expert callbacks. 379 assertions per repeat, 0 failures on both pins (two invocations each). Mutants for width ceiling 65535, dropped last byte and flipped last byte failed named assertions. |
| 3 | A speculative silent-channel probe retry fixed a possible lost-probe delay but sent a direct quality report on every later report while pending; that refreshed the peer's direct receive clock in the four-seat silent browser room, preventing the peer from entering relay. | regression found and reverted | Grouped qualification run 51546186164 failed `SignalFish relay and Chromium WebRTC 4.3 online` and 4.7.2 at `browser_mesh_4-silent`; page 1 had `relay_received:1` and `relay_peers_seen:[]` while page 0 timed out on missing peer inputs. The fallback change and its test/documentation/knowledge updates were reverted before re-qualification. |
| 4 | The exact hosted Nightly 51499928931 page-0 relay-stuck shape was not reproduced locally (single, stressed and 2-core repeated rooms passed); the speculative retry was not proven to fix it and was removed rather than shipped. | open limit | Nightly artifact `progress/session-805/nightly-51499928931`; local receipts `repro-wide-mixed-43` (passed, 1,630 comparisons) and stress runs 1/2 (passed). The main Nightly issue remains tracked by #38/#75 and the launch queue #44. |
| 5 | The aggregation model remains deferred for release because runtime evidence projects one observed fold trace but not the model's own `SetAverage`/`SetConnectedCount`/`RecommendWait` transitions or three-remote partial-handle states. The maximum-width case is a bounded local two-peer fixture; browser/native build replay comparison and release certification remain open. | release limit | Ledger keeps `FrameAdvantageAggregation.{tla,cfg}` deferred with updated evidence; `docs/reference/INVENTORY.md` and `docs/oracle.md` record bounds. `coverage.py --release` is not claimed green. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Execute the pinned aggregation model and fold mutant in the nightly formal launcher; harden outcome parsing against timeout/tool markers and inconsistent state counts. | `scripts/oracle/pacing_formal.py`, `scripts/oracle/test_pacing_formal.py`, `docs/oracle.md`, `docs/reference/INVENTORY.md` | Both pinned editors: 69 observed transitions / 70 states, model 26,244 states, mutant rejected; `test_pacing_formal.py` 6 tests; `make test-oracle` 30 files. |
| 2 | Add maximum-width peer session recording/replay coverage and map it in ownership/ledger/docs. | `tests/unit/test_peer_session.gd`, `scripts/reference/ownership_probes.py`, `docs/reference/parity-ledger.json`, `docs/reference/INVENTORY.md` | Focused both-pin invocations and full `test_peer_session.gd` 26 cases / 12,987 assertions; `make gate` exit 0. |
| 3 | Revert the speculative fallback probe-retry change and its associated docs/tests after grouped qualification exposed the silent-room regression. | `addons/fortress_rollback/transport/signalfish_fallback.gd` and related files restored to main | Diff from main no longer touches fallback production behavior; grouped qualification re-run required before merge. |

## Prune Ledger

- Fixed at source: `docs/oracle.md` and `docs/reference/INVENTORY.md` record
  exact model counts, mutant invariant, runtime handles and remaining
  projection limits; ledger replay mappings include the maximum-width case.
- Retired: the unproven "retry every pending probe report" fallback change and
  its documentation claims were removed; the lesson is recorded here and in
  the 2026-12-24 incident notes instead of shipping a speculative behavior.
- Considered, kept: no new skill; existing testing/determinism/oracle guidance
  covers bounded model checks and mutant controls.
- Verify on touch: `make gate`; `make test-oracle`; `make test-reference`;
  `pacing_formal.py --offline` on both pins; focused max-width case on both
  pins.

## Outcome

- State: findings-acted.
- Follow-ups: `FrameAdvantageAggregation` remains explicitly deferred for
  release until its own transitions and partial-handle states are projected;
  maximum-width browser/native replay comparison remains under #34/#45. The
  hosted mixed-browser relay-stuck room remains an open #38/#75/#44
  investigation; the speculative fix was not retained.
