# Retrospective: 2026-12-20 advance and drive step-pipeline audit

## Work Under Review

- Scope: test-only audit of the pinned `P2PSession` frame-advance and
  drive-step pipeline (`advance_frame`, `recover_confirmed_inputs`, the shared
  `drive_frame(mode)`, its poll pass, the confirmation fold, `adjust_gamestate`
  repair order, wait advice and the advance decision) at revision
  `25e8020d1a5fd40c4f16b37f97b5ec5329a8566d`, mapped to the port's
  `_prepare_step`/`_prepare_recovery`, the core `_begin_advance` plan and the
  driver's ordered callbacks. Adds `test_peer_session.gd::step_service_surface`
  (117 assertions per fresh process), strengthens
  `test_peer_lifecycle.gd::statistics` (+2 assertions, exact threshold and the
  `skip_frames == frames_ahead` equality), the ledger scope
  `advance-drive-step-pipeline`, one inventory section, four documented
  boundaries (U1-U3 plus the advice constants) and one knowledge row. No
  production change.
- Trigger: the remaining `p2p_session.rs` step paths named by the 2026-12-19
  player-registry retrospective and finished on the request side by the
  2026-12-20 caller-disconnect retrospective; the launch queue (#44) has no
  ready launch task after #762.
- Evidence base: focused runs at seed 1701 on 4.3 and 4.7.2 (two fresh
  processes per invocation), full `test_peer_session.gd` (23 cases) and
  `test_peer_lifecycle.gd` suites on both pins, nine targeted production
  mutants across `session.gd` and `peer_session.gd`, `make lint-source`,
  `make lint-gd`, `make lint-llm`, `make suite-inventory`, `inventory.py`
  (741 files/401 families) and `git diff --check`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Pinned `advance_frame` (6415-6419) and `recover_confirmed_inputs` (6465-6467) delegate to one shared `drive_frame(mode)` (6476-6833) whose mode flips only the local-input proof/send, the frame-0 save, the simulation advance and the stall accounting; the drive polls first, folds the confirmed frontier once, repairs through `adjust_gamestate` in `LoadGameState -> (SaveGameState?, AdvanceFrame)` order, records replay rows, publishes wait advice at skew 3 with a 60-frame re-arm and decides the advance by lockstep equality or `frames_ahead < max_prediction` with NULL-confirmed read as the current frame. | fact | Pinned `src/sessions/p2p_session.rs` at `25e8020d`, SHA-256 `5dce451f…92ec4f`; tests 30245-30550, 27612-27700, 34146-34180, 17575-17912; `replay_recording.rs` 327-580. |
| 2 | The port maps the drive onto `_prepare_step`/`_prepare_recovery` (peer_session.gd 451-506/424-449) feeding the core plan (`session.gd` 542-598), whose ordered requests the driver consumes before the result drains core events and emits one completion per configured attempt. The plan order matches the pinned repair order. | fact | `step_service_surface` correction sequence `load@0, advance@0, save@1, advance@1, save@2, advance@2`. |
| 3 | A paced advance returns an explicit `PREDICTION_STALL` with no batch where the pinned drive returns `Ok` without an `AdvanceFrame` request (a save-only request set remains possible); a stalled step can still complete a correction batch. | intentional divergence (D1) | `session.gd` 583-597; contracts.md 88, 164-167; pinned `Ok` arm 6817-6830 with the pre-decision save block 6651-6656. |
| 4 | The port's stall counter includes lockstep waits that the pinned `record_stall` excludes by comment (6827-6829); rejected and recovery calls never count in either. | intentional divergence (D2) | `session.gd` 583-586, 650-651; session.md 283; `test_driver_recovery.gd` 193-195. |
| 5 | Event-queue overflow terminates with a retained `event_capacity_exceeded` terminal cause where the pinned queue evicts the oldest routine event for any incoming event, rejects an incoming routine event when only durable events are queued and otherwise replaces the oldest durable event; a disconnect cause is never silently dropped and drains stay one-shot and owned. | intentional divergence (D3) | `peer_session.gd` 1105-1125; peer-lifecycle.md 123; pinned 16906-16941 and `event_drain.rs` 63-91. |
| 6 | Idle recovery runs zero callbacks where the pinned drive in a save mode still returns a `SaveGameState`-only batch (lockstep returns no requests); recovery never advances, never consumes a staged sample and never counts a stall. | intentional divergence (D4) | `session.gd` 580-582; session.md 232-237; pinned `replay_recording.rs` 386-393. The `idle_recovery_plans_save` mutant reproduces the pinned shape and dies on `idle recovery runs no game callback`. |
| 7 | A pending coordinated drop refuses the step with `PREDICTION_STALL` where the pinned session caps the fold with `held_at` (11997, min-cap inside `confirmed_frame` 11969-11974) and keeps advancing; no speculative confirmation or advance passes an uncommitted cut. Machinery stays with #48. | intentional divergence (D5) | `peer_session.gd` 476-479; peer-session.md 177; pinned `confirmed_frame` 11905-12010. |
| 8 | Peer-tier `StepResult.events` is the core-session event seam and stays empty; endpoint events harvest at receive/service time, not at step time, so a failed step neither carries nor loses queued events. A partial-publication pressure recipe delivers only an ACK before the failing step, so a retention case must deliver the inbound rows itself. | fixed at source (U1 + technique) | `peer_session.gd` 391-397, 493-499, 1042-1074; `driver.gd` 497-513; the first part-4 draft observed zero queued events at the failing step. Documented in `docs/peer-session.md` 97-104. |
| 9 | A backpressured step consumes the observed clock (sample rejections do not), so the identical retry is valid at the same `now_us`. | fixed at source (U2) | `peer_session.gd` 466, 827; `driver.gd` 199; documented in `docs/peer-session.md` 60-64; pinned by `_scheduled_inputs` and the pressure recipe. |
| 10 | `frames_ahead` refreshes only on report-bearing services; a bare poll reports the previously sampled value. The wait advice average divides by `2 * time_sync_window`, so a replayed advantage of `3 * 2 * window` hits the threshold exactly. | fixed at source (U3 + technique) | `peer_session.gd` 1137-1141; `endpoint_lifecycle.gd` 138; documented in `docs/peer-lifecycle.md` 42-50; `statistics` pins `skip_frames == frames_ahead` and `frames_ahead == 3`. |
| 11 | The runner rejects receipts with `source_changed_during_capture` when tracked files change during a capture; two receipts were invalidated this way. Never edit tracked files while a runner capture is in flight. | technique | `full-lifecycle-4.7.2` first attempt and `mutants/wait_advice_off_by_one.json` first attempt (`"failure": "source_changed_during_capture"`). |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add the step-service-surface case: result surface, attributed one-shot drains, peer-tier stall accounting with a conflicting-retry refusal, exact correction plan order, callback-free idle recovery, failed-step event retention, one completion per attempt. | `tests/unit/test_peer_session.gd` | 117 assertions per fresh process, twice per invocation, both pins. |
| 2 | Strengthen the statistics case: replay advantage `3 * 2 * window`, exact threshold, `skip_frames == frames_ahead`, `frames_ahead == 3` and bare-poll stability. | `tests/unit/test_peer_lifecycle.gd` | 40 assertions per fresh process, 0 failures, both pins. |
| 3 | Register the new case in the ownership inventory. | `scripts/reference/ownership_probes.py` | `make suite-inventory`. |
| 4 | Record the pinned drive contract, the port mapping and the five divergences in the ledger. | `docs/reference/parity-ledger.json` scope `advance-drive-step-pipeline`, markers [6415, 6465, 6476, 6847, 11920, 16906] | `inventory.py` verified 741 files/401 families; `python3 -m json.tool`. |
| 5 | Document the audit with the pinned test-coverage map and the three boundaries plus the advice constants. | `docs/reference/INVENTORY.md`, `docs/peer-session.md`, `docs/peer-lifecycle.md` | `make lint-source`; `make lint-gd`; `git diff --check`. |
| 6 | Add the session-surface/event-harvest and wait-threshold traps. | `.llm/knowledge/transport-tooling.md` | `make lint-llm`. |
| 7 | Run nine targeted production mutants across `session.gd` and `peer_session.gd`; retarget the stall-count mutant to the arm the peer tier actually executes. | `progress/session-792/mutants.py`, `mutants/`, `mutants2.log` | `TOTAL 9 KILLED / 0 OTHER`, named assertion failures, restore byte-clean. |

## Prune Ledger

- Fixed at source: none in production code; the audit found no reachable
  defect. Three documentation gaps (failed-step event retention, backpressure
  clock consumption, `frames_ahead` refresh timing) were corrected in
  `docs/peer-session.md`/`docs/peer-lifecycle.md`.
- Added: one test case, one strengthened case (+2 assertions), one ledger
  scope, one inventory section, three doc paragraphs, one knowledge row, one
  mutant script/log and this retrospective.
- Considered but out of scope: the pinned confirmation-fold poll-time cache
  (no port counterpart; fold-count surface only), hot-join pauses (not
  applicable to fixed membership), spectator flushes (no spectator endpoints in
  the peer tier), the relay floor-round HOLD (`floor-round` scope), the
  coordinated-drop machinery (#48), live transport qualification (#75).
- Verify-on-touch: the focused case and both full suites on both pins, the
  nine mutants, `make lint-source`, `make lint-gd`, `make lint-llm`,
  `make suite-inventory`, `inventory.py` and `git diff --check`.

## Coordinator notes

- The session ran as a coordinator: a fresh-context source-audit subagent
  produced `progress/session-792-source-audit.md` (31-row contract table, no
  production defect), the coordinator wrote the focused case from its outline,
  and a fresh-context adversarial review subagent reviewed the final diff. The
  audit's proposed case shape needed two corrections on the real port surface
  (result-events seam; pressure-recipe delivery order), recorded in the session
  log as red-green corrections rather than silent rewrites.

## Review

- Fresh-context adversarial review of the working-tree diff found **no
  blockers and five advisories**. It re-ran `inventory.py`, `python3 -m
  json.tool`, the ownership-probe registration test, source line lengths,
  `git diff --check`, the focused case (117 assertions × 2 fresh runs on
  4.7.2) and `statistics` (37 × 2); verified the pinned `p2p_session.rs`
  SHA-256 against the ledger family; checked ~25 pinned line citations with
  fresh `sed -n` views (drive_frame, poll-first, Running gate, fold cache,
  advance decision, stall arm, enqueue_event, wait constants, replay_recording,
  fleet, adjust_gamestate, fail-closed, and the port cites); traced the skew-3
  arithmetic (`endpoint_lifecycle.gd` 138: 6/2 = 3 at publish, (6−(−1))/2 → 3
  after the second sample), the stall/retry accounting (the conflicting retry
  returns before both `_count_stall` sites) and all twelve completion entries;
  confirmed all six `port_test_ids` exist and every mutant target is
  verbatim-unique; and confirmed no production file is touched.
- Fix round (one, per the review rules): (1) the ledger rationale's `held_at`
  pointer corrected from the unrelated 12004-12009 to held_at 11997 with the
  min-cap inside `confirmed_frame` at 11969-11974; (2) the statistics label
  reworded to `re-arm holds one recommendation across the service window`;
  (3) two bare-poll assertions added to `statistics` (39 assertions per fresh
  process, 0 failures, both pins, receipts re-captured).
- CodeRabbit review at the first pushed head requested changes with eight minor
  findings, all documentation-accuracy corrections; OpenAI review at the same
  head reported zero findings. All eight were fixed in one round: the retro's
  D1 row now states the pinned save-only request set (the pre-decision save
  block 6651-6656 runs before the advance decision), the D3 row states the
  durable-only overflow branches (`event_drain.rs` 63-91), the D4 row limits
  the SAVE-only idle recovery to save modes, the D5 row cites `held_at` 11997
  with the min-cap at 11969-11974, the U3 row and the statistics case pin
  `frames_ahead == 3` explicitly (the case rose to 40 assertions per fresh
  process), `docs/peer-lifecycle.md` states the strictly-after-sixty re-arm,
  and the INVENTORY completion claim excludes BUSY calls.
- A final complete feedback scan runs on the fix head immediately before
  merging; its outcome closes this section.
- Adversarial advisories recorded as not applied, with evidence: the empty core-event
  assertions are deliberate divergence-surface pins without kill power against
  this mutant set (the retention guarantee is carried by the retained-size and
  one-shot drain assertions); and the `send_reports` gate cannot be
  mutant-proven in this fixture — a `bare_poll_refreshes` mutant attempt
  SURVIVED (`mutants/bare_poll_refreshes.json`) because the endpoint average
  only changes through input-frame sampling (`Lifecycle.sample`), which cannot
  run between the report-bearing services and the bare poll. The added bare-poll
  assertions still guard the reset/loss direction, and the re-arm interval +60
  stays doc-pinned for the same fixture limitation.
- External review availability: recorded at delivery in the session record.

## Outcome

- State: findings-acted (three documentation gaps fixed; both case-design
  corrections applied; one mutant retargeted after the first attempt survived
  on an untaken arm).
- Focused result: `step_service_surface` passes 117 assertions per fresh
  process in two fresh processes per invocation on Godot 4.3 and 4.7.2 at seed
  1701.
- Full-suite result: recorded at the clean candidate commit (bundles bind the
  candidate).
- Mutation result: nine targeted mutants fail named assertions (`TOTAL 9
  KILLED / 0 OTHER`), including the pinned-shaped idle-recovery batch and the
  off-by-one advice payload.
- Limits: pinned session-level drive pipeline only. Wire-level input/ACK/
  checksum behavior stays with the protocol scopes; the coordinated-drop
  agreement stays with #48; live transport and browser qualification stays
  with #75. No production file changed and no production defect was found.
- Retro: findings-acted.
