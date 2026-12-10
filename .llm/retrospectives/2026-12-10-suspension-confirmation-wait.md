# Retrospective: 2026-12-10 suspension confirmation wait

## Work Under Review

- Scope: PR #741. The four-seat open-channel suspension witness in
  `scripts/reference/browser/online_mesh_suspension.cjs`, its Node bound test,
  and the Python verifier in `scripts/reference/browser/online_mesh_suspension.py`.
- Trigger: launch queue #44's remaining item #739. Nightly 48423294284 on
  `53ef83fc` passed the eight-seat rooms and stopped at the four-seat
  `suspended-silent` room's fixed 4 s relay-confirmation wait.
- Evidence base: branch Nightlies 48440699451, 48445433678, 48448173149,
  48450739536, 48454039288, 48457007910 and the passing 48459919556;
  the focused 4.3 and 4.7.2 rooms; `make test-reference` (56 files); `make gate`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The fixed 4 s wait is shorter than the 4.3 room's 2.99 s confirmation gap plus the confirmation window. | fact | Nightly 48423294284 `4.3-online-mesh-4-mixed-browser-suspended-silent.log`: `page.waitForFunction: Timeout 4000ms exceeded`; `confirmation_max_gap_us=2991120`. |
| 2 | A post-resume `page.evaluate` that read the scheduling gap shifted the non-silent room's relay window. The pre-fault gap plus the measured pause is the same upper bound without touching the page after resume. | fact | Nightlies 48440699451 and the first fix head: both pins failed the `suspended` wait after the extra evaluation; the `before` sample already carries `confirmation_max_gap_us`. |
| 3 | The shipped fallback does not put every page on every relay route for a 2.1 s pause. The relay route restores after the 1 s readiness grace, and the direct and relay directions can differ. | fact | Nightly 48448173149 and 48457007910: `4.3-online-mesh-4-mixed-browser-suspended.log` ends with every page direct, while `relay_peers_seen` names the paused page; the silent room leaves only the silent partner relay. |
| 4 | The incoming relay carrier, not the live route at the sample instant, is the input proof. The page's published `relay_peers_seen` is the outgoing route proof; the silent partner must appear in both. | decision | Passing Nightly 48459919556: 4.3 plain 702 comparisons / 7 controls, 4.3 silent 621 / 9, 4.7.2 plain 692 / 6, 4.7.2 silent 598 / 9. |
| 5 | A fallback sample can be meaningful without a post-fence snapshot of its own, but it must advance the confirmed frontier and its relay carrier must cover an end-state canonical frame. The end state keeps the four post-promotion canonical frames. | decision | The final verifier accepts the archived hosted receipts with a strict fallback advance and one post-fence fallback snapshot; the `short_wait` control still rejects 4 s. |
| 6 | The Python verifier did not read the new wait receipt; a 4 s regression would pass the end-to-end room. | fact | `online_mesh_suspension.py` consumed only the five phase keys; `_validate_wait` now recomputes the bound from the recorded pause and page gaps. |
| 7 | The final wait could pass and the later lobby sample retain only newer packets, so the returned direct evidence no longer covered the passed snapshot. | fact | Local plain-pause room before `freezeAfter`: the wait passed and the verifier failed `missing original direct input`. |
| 8 | The measured bound stays inside the 120 s room watchdog: the hosted waits were 24.9-27.1 s; the restore and direct waits add 9.5 s. | fact | Nightly 48459919556 wait receipts and room step durations. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Derive the wait from the measured pause plus the page's pre-fault confirmation gap, six measured intervals, with a 4 s floor and 30 s cap. | `online_mesh_suspension.cjs` | Node bound table; `_validate_wait` recomputes it from the receipt. |
| 2 | Record the first input beyond the cut on every page; use the relay carrier when present and the direct receipt otherwise. | `online_mesh_suspension.cjs` | Focused and hosted rooms on both pins. |
| 3 | Require the silent partner in the page's relay history and at the end; use the end-state snapshots for the fallback carrier. | `online_mesh_suspension.py` | Silent rooms on both pins; `silent_route_flicker` control. |
| 4 | Reject a room whose pages never used relay; keep the strict fallback advance, one post-fence fallback snapshot and four end-state snapshots. | `online_mesh_suspension.py` | Archived hosted receipts revalidated with the same counts. |
| 5 | Recompute the wait in the Python verifier and add the `short_wait` control. | `online_mesh_suspension.py` | `short_wait` in every hosted control list; the new Python unit test. |
| 6 | Freeze the direct and relay receipts at the final wait. | `online_mesh_suspension.cjs` | Local plain-pause room passes the direct check after the freeze. |
| 7 | Pin the bound table, the silent arming, the timeout rejection and the validator boundary. | Node and Python tests | `node --test` 4 cases; the Python wait test. |

## Prune Ledger

- Fixed at source: the fixed 4 s confirmation wait; the all-page relay
  assumption; the six-confirmation gate for the plain pause.
- Fixed at source: the assumption that a relay route must be live at the sample
  instant; the incoming carrier is the input proof and the route history is the
  outgoing proof.
- Added: the measured wait check and the `short_wait` control; the Node bound
  table; the Python wait boundary test. No new script.
- Considered, kept: the 30 s cap. It is inside the 120 s room watchdog and above
  the hosted 27.1 s wait.
- Considered, retired: a post-resume scheduling read. It changed room timing and
  is unnecessary; the pre-fault gap plus the pause is the measured upper bound.
- Budget: one retrospective file and one knowledge row.

## Review

- OpenAI reviews on the intermediate heads found the all-page relay requirement,
  the direct-input substitution and the single post-cut input concern. The
  first is adjudicated by the #739 acceptance amendment recorded in the issue
  comment: the production route is per page. The second is bounded by the
  room-wide relay check and the silent partner; the third by the strict fallback
  advance, one post-fence fallback snapshot and the end-state canonical frames.
- CodeRabbit's two minor test findings: the Python wait boundary test is added;
  the frozen receipt lifecycle is covered by the real local and hosted rooms and
  remains an advisory unit-seam limit.
- The first adversarial review found the four-gap/six-confirmation mismatch, the
  pre-fault gap read, the weak silent fixture and the unwired Python receipt.
  All four were addressed in the fix round; the final hosted Nightly is green.

## Outcome

- State: `findings-acted`. Nightly 48459919556 on `d21367d5` passed all 30 jobs.
  The four suspension rooms passed on both pins with the counts above.
- PR #741 final head `85da9a31` (the JavaScript witness bytes are the
  `d21367d5` bytes; the final delta tightens the Python verifier and adds its
  unit test). The archived receipts pass the stricter verifier.
- #739 updated with the accepted evidence and the per-page acceptance amendment.
- Retro: findings-acted.
