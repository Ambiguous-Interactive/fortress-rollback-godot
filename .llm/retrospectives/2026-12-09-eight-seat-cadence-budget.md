# Retrospective: 2026-12-09 eight-seat cadence budget

## Work Under Review

- Scope: PR #736. Seven files, +101/−15: the large-room constants and seat-tier
  selector in `examples/online/match.gd`, the seat-count table case, a
  fake-clock reciprocal-half case, the fallback guide, the changelog, the
  transport-tooling knowledge row, and the ownership-probe case registration.
  The follow-up retrospective PR adds the harness-tooling knowledge row.
- Trigger: launch queue #44's head #685. The 2026-12-09 Nightly failed both
  mixed jobs with `receive_silence` on open channels; the 4.3 healthy room ran
  at 1.5-1.7 confirmed frames/s against the 1.2 s four-seat window.
- Evidence base: archived 2026-12-09 mixed receipts; the pre-change and
  post-change focused unit runs; `make gate`; local arm64 4-CPU wide-mixed
  runs; PR-tier Gate, the grouped qualification and the re-run after the
  ownership fix.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The fixed 1.2 s window was a four-seat claim applied to eight seats. At the 4.3 room's cadence it covered about two routine intervals, so a slow poll chain read as peer silence. | fact | 33 `receive_silence` activations, all 1.21-1.35 s (full) or 0.60-0.93 s (half) past the last direct receipt. |
| 2 | The reciprocal half is the binding constraint, not the full window. A 2.4 s watch leaves the half at 1.2 s, below the measured 1.35 s maximum, so the half path can fire just before the next routine receipt. A 2.8 s watch puts the half at 1.4 s and the expiry at 8 s. | decision | Fake-clock case: 2.4 s selects relay at 1,350,000 µs; 2.8 s stays direct and fires at 1,400,001 µs. |
| 3 | Doubling only the eight-seat tier would leave seats 5-7 on the four-seat values, although the measured cadence follows page count. The tier now covers every room above four seats. | technique | 8 equality failures on the pre-change source across seats 5-8; 48 assertions pass after. |
| 4 | The four-seat tier must not move. The open-channel suspension witness pauses a page for 2.1 s and requires the pause to cross the watch and stay under the 4 s expiry. | constraint | `online_mesh_suspension.py::_validate_gap`; four-seat rooms pass locally and hosted. |
| 5 | The shipped lobby sets `follow_transport_plans` for every mesh room, so shipped direct rooms take the tier. A direct `Match` caller that leaves it false keeps the base watch; the guide now states that scope. | fact | `examples/online/lobby.gd:228`; the `[8, false]` table row is a relay-only control with no fallback. |
| 6 | A 2.8 s watch is calibrated to the hosted sample, not an unbounded load. A local 4-CPU room at about 1.2 confirmed frames/s still reaches 1.806 s on the reciprocal half. | fact | 4.3 eight-seat firefox role room: one half activation at 1.806 s; the room aborted in the witness prediction precondition before the route verdict. |
| 7 | The slow-room failure is a witness race, not a new route defect. The fault-start conditional can be evaluated after the receiver already confirmed past the withheld frame. | fact | `online_wide_mesh.cjs` waits for `confirmed < missingFrame`, then re-evaluates it for the correction; the 1.2 fps room lost the race. |
| 8 | The hosted x64 room remains the qualifier. The local passing rooms are real evidence but do not substitute for the hosted matrix cell. | constraint | Verification policy's missing-not-green rule; #685 acceptance. |
| 9 | The ownership probe's selected-suite inventory and host-copy list judge a new suite case. A transport suite must not preload the online example just to read a constant: the PR Gate does not run that job, but the grouped qualification does. | fact | The first merge group failed `test_selected_suite_declarations_match_inventory` and `test_web_host_and_copy_inventory_cover_selected_suites` on `beac9b9e`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add the large-room constants and one seat-tier selector. | `examples/online/match.gd` | `make gate`; both pinned engines compile. |
| 2 | Pin every supported seat count and the non-following control. | `tests/unit/test_online_route_startup.gd` | 8 pre-change failures; 48 post-change assertions in two fresh processes. |
| 3 | Drive the production constant through the real fallback at the 1.35 s gap and the 1.4 s boundary. | `tests/unit/test_signalfish_fallback_failure.gd` | Red on 2.4 s in both processes; 16 green assertions on 2.8 s. |
| 4 | Record the user-visible budget change and its scope. | `CHANGELOG.md`, `docs/signalfish-fallback.md` | `make lint-source`, `make lint-llm`. |
| 5 | Record the measured budget decision. | `.llm/knowledge/transport-tooling.md` | `make lint-llm`. |
| 6 | Replay the archived rooms and count every activation. | issue #685 | 4.3: 24 full + 9 half; 4.7.2: 21 full + 11 half; maxima 1.35 s and 1.06 s. |
| 7 | Run the wide-mixed witness locally. | issue #685 | 4.7.2 8-healthy 403 comparisons, 0 activations; both 8-seat roles pass with only the deliberate close; 4.3 8-healthy 366 and 8-chromium 974 with no `receive_silence`. |
| 8 | Register the new case and keep the transport suite independent. | `scripts/reference/ownership_probes.py`, `tests/unit/test_signalfish_fallback_failure.gd` | `test_ownership_probes` 30 tests pass; the grouped re-run is the gate. |

## Prune Ledger

- Fixed at source: the knowledge row no longer only says "compare with the
  measured rate"; it records the shipped budget, the reciprocal-half reason and
  the four-seat constraint.
- Added: the seat-tier table case and the fake-clock half case. They are the
  deterministic checks for the rule; no new skill or prose-only rule. The
  harness knowledge row records the ownership-inventory and copy-set coupling.
- Retired: the "four intervals" wording, which was false at 0.667 s. The guide,
  changelog and knowledge now state the 1.4 s half and the 8 s expiry.
- Considered, kept: no cadence-derived estimator yet. The measured hosted
  cadence has a fixed budget derived from its maximum gap; a slower room is
  recorded as a stress case, and the estimator stays the next hypothesis if the
  hosted run still selects relay.
- Budget: knowledge remains at nine topic files; no new files.
- Verify-on-touch: focused suites, `make gate`, local browser rooms.

## Outcome

- State: `findings-acted`
- PR #736 squash-merged as `8108802a01b7977f387ece47db579c1a7326d6b6`.
  The merge-group Gate run 48385883036 succeeded with no failed jobs; local
  `main` equals `origin/main` at that commit.
- #685 carries the accepted evidence and stays open for the hosted x64
  eight-seat healthy and both receiver-role rooms on both pins. The next
  scheduled Nightly is the qualifier; a cadence-derived watch is the next
  hypothesis if it still records receive silence.
- #44 names the shipped budget and the remaining hosted qualifier.
