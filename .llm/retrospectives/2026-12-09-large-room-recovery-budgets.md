# Retrospective: 2026-12-09 large-room recovery budgets

## Work Under Review

- Scope: PR #738. Seven files: the seat-tier pair-recovery selector in
  `examples/online/lobby.gd`, the 6 s large-room watch and 16 s expiry in
  `examples/online/match.gd`, the seat-table and fake-clock cases, the WebRTC
  and fallback guides, and the changelog. The branch Nightly is the hosted
  qualifier.
- Trigger: launch queue #44's head #685. Nightly 48411316165 on `ac3f322f`
  passed the 4.7.2 mixed job and failed only the 4.3 eight-seat chromium role
  room at the post-release wait.
- Evidence base: archived 4.3 and 4.7.2 mixed artifacts from 48411316165,
  48418122619 and 48423294284; branch Nightly 48423294284 on `53ef83fc`
  (29 of 30 jobs passed); the focused two-process cases; `make gate`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The 4.3 eight-seat chromium role held replacement signaling for roughly 42 s while relay carried the match. Three fixed eight-second SDK attempts (about 24.5 s) expire before the witness releases signaling, so no replacement attempt remains and the pair cannot restore direct. | fact | `4.3-online-mesh-8-mixed-browser-chromium.log` from 48411316165: `mesh_repair_acceptance.at_us=13206525`, failure `host_now_us=85668280`, and `online_wide_mesh.cjs:303` is the 30 s post-release wait. |
| 2 | The first failure is not a route-verifier miss. The archived state has all seven direct recipients in `direct_slots`, the target pair on `relay_peers`, and `replacement_channel: closed`; the exact relay carrier and correction were accepted. | fact | The same room log and `mesh_repair_acceptance.accepted=true`. |
| 3 | Raising the replacement budget makes the failing 4.3 chromium role pass on the next hosted run. | fact | Nightly 48418122619 on `180e1623`: 4.3 chromium role passed; 4.7.2 mixed passed again. |
| 4 | The 4.3 firefox role then exposes the next fixed budget: slot 5's first `receive_silence` fires at 2.845 s, 45 ms past the 2.8 s large-room watch. The unaffected link sends relay traffic to slots 0, 1 and 4, so the verifier rejects the room. | fact | 48418122619 `4.3-online-mesh-8-mixed-browser-firefox.log`: route trace `last_direct_us=18386879`, `transport_us=21231879`; failure `during slot 0: relay=[3, 5] expected=[3]`. |
| 5 | A 3.2 s full window is not enough: the reciprocal half is 1.6 s, below the 2.845 s gap, so an unaffected link with newer relay traffic still selects relay early. The full window must exceed 5.69 s for the half to cover the gap. | fact | OpenAI review on `54e6940d` and the fallback's `direct_silence_us / 2` reciprocal rule; fake-clock case. |
| 6 | Both failures are the same class: a fixed budget measured on the faster hosted rooms is shorter than the supported eight-seat 4.3 room's slow path. The recovery budgets must follow the seat tier like the watch already does. | decision | `WIDE_MESH_PAIR_RECOVERY_MS`, `LARGE_MESH_SILENCE_US`, and the #685 cadence evidence. |
| 7 | A 6 s full window puts the reciprocal half at 3 s, above the 2.845 s gap, and a 16 s expiry leaves 4 s for relay handoff after two windows. Thirty seconds per replacement attempt covers the 42 s hold. | decision | Seat tables; 6 s / 2 > 2.845 s and 90 s > 42 s guards. |
| 8 | Two-seat rooms keep the SDK default and three/four-seat rooms keep eight seconds and 1.2 s / 4 s. The fast role rooms pass on both pins; changing them would be an unmeasured behavioral change. | constraint | Seat table `[2, 0]`, `[3, 8000]`, `[4, 8000]`; 4.7.2 mixed receipts. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add the seat-tier replacement selector and the 30 s large-room budget. | `examples/online/lobby.gd` | `make gate`; both pins compile. |
| 2 | Raise the large-room watch to 6 s and the expiry to 16 s. | `examples/online/match.gd` | `make gate`; both pins compile. |
| 3 | Pin every seat count, the 42 s hold, the 2.845 s gap and the 3 s reciprocal boundary. | `tests/unit/test_online_route_startup.gd`, `tests/unit/test_signalfish_fallback_failure.gd` | 10 route assertions and 17 fake-clock assertions in two fresh processes; the tables fail on the pre-change constants. |
| 4 | Record the user-visible budgets and their measured basis. | `CHANGELOG.md`, `docs/signalfish-webrtc.md`, `docs/signalfish-fallback.md` | `make lint-source`, `make lint-llm`. |
| 5 | Address the review's reciprocal-half finding with the 6 s / 16 s tier. | this PR | The 3 s half clears the 2.845 s measured gap; the fake-clock case pins it. |
| 6 | Re-run the hosted qualifier after each budget change. | branch Nightlies 48418122619, 48422593449 and the review-fix run | Results recorded below. |

## Prune Ledger

- Fixed at source: the "2.8 s watch" and "eight seconds for every mesh above
  two seats" claims are now 6 s / 16 s and a 30 s large-room attempt, with the
  2.845 s and 42 s measurements named.
- Added: the seat table case, the fake-clock boundary and the knowledge row.
  They are the deterministic checks for the rule; no new script.
- Retired: the assumption that a 3.2 s full window covers the 2.845 s gap; the
  reciprocal half is the binding constraint. Also retired the assumption that
  the faster hosted rooms' budgets cover the supported 4.3 eight-seat role path.
- Considered, kept: no cadence-derived estimator yet. The 6 s watch is the
  smallest measured raise that covers both paths; the estimator stays the next
  hypothesis if a room still exceeds it.
- Budget: one retrospective file and one knowledge row; no new scripts.

## Review

- OpenAI review on `54e6940d` found the reciprocal-half constraint. Addressed
  in `53ef83fc` with the 6 s / 16 s tier and the 2.845 s / 3.000001 s case; the
  inline thread is resolved. OpenAI review on the final head `c5a7476a`
  reported 0 findings.
- CodeRabbit approved `180e1623` and reported no actionable comments. Its
  check is neutral/skipping on `c5a7476a`; the last covered commit is
  `180e1623`, so the final head has unavailable CodeRabbit coverage. The final
  head changes only the legacy-scope guide, the test intent line and the
  knowledge row; `git diff 53ef83fc..c5a7476a -- examples/ addons/` is empty.
- The fresh-context adversarial subagent found no actionable defects. Its
  advisories are addressed: the replacement guide now names the legacy backend,
  the stale test intent line is updated, and the durable knowledge row is in
  this PR. The native backend's SDK default and the 155 ms half-window margin
  are recorded as advisory scope limits; the next hypothesis remains the
  cadence-derived estimator.
- `scripts/github/pr_feedback.py --pr 738 --expected-head c5a7476a` covered all
  four REST surfaces with complete pagination and no truncation; check
  annotations are green on the final Gate, and the only failing nightly job is
  the four-seat suspension wait filed as #739.

## Outcome

- State: `findings-acted`. PR #738 squash-merged as
  `d6de9725b80490ab470af88b0d54c48e06b05f29`. The grouped qualification
  [48427062803](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/48427062803)
  succeeded and local `main` equals `origin/main` at that commit.
- #685 closed as completed. Branch Nightly 48423294284 on `53ef83fc` passed
  the eight-seat healthy and both role rooms on both pins: 4.3 384/886/1,040
  comparisons with 6/20/20 route controls, 4.7.2 362/987/1,099 comparisons
  with 8/22/22 controls. The only failure was the four-seat
  `suspended-silent` room's 4 s relay-confirmation wait; that room uses the
  unchanged four-seat budgets and is filed as #739.
