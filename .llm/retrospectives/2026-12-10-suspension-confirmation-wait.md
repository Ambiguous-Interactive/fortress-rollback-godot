# Retrospective: 2026-12-10 suspension confirmation wait

## Work Under Review

- Scope: #743 and #739. The four-seat open-channel suspension production fix
  (`addons/fortress_rollback/transport/signalfish_fallback.gd`), its fake-clock
  regression in `tests/unit/test_signalfish_fallback_failure.gd`, the restored
  all-page witness in `scripts/reference/browser/online_mesh_suspension.cjs`,
  and the restored Python verifier.
- Trigger: the original #739 acceptance requires relay confirmation on all four
  pages. The first merged witness relaxed that to a per-page route and accepted
  direct input for affected peers; the review rejected the unapproved acceptance
  amendment, and #739 was reopened.
- Evidence base: hosted Nightly 48459919556 (per-page receipts), the red focused
  rooms, the all-peer fake-clock case, the focused 4.3 and 4.7.2 four-seat
  plain and silent rooms, `make test-reference`, `make gate`, and the branch
  Nightly.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The fallback armed a direct receive watch only after a direct send. A page with no pending send never started its silence clock, so it did not detect a paused peer. | fact | `signalfish_fallback.gd:277-281` before the fix; the all-peer fake-clock case failed with `relay_peers=[]` before the fix. |
| 2 | A watch created or restarted at resume measures the resume, not the pause; `_silence_due` applies the reciprocal half only when `last_direct >= since_us`. | fact | `signalfish_fallback.gd:560`; the hosted 4.3 plain room showed direct inputs for the paused page on pages 0, 1 and 3. |
| 3 | A per-page relay acceptance that accepts `direct.used` is a weakened check. It cannot prove the acceptance's all-page relay requirement. | fact | The withdrawn #739 amendment and the merged line `online_mesh_suspension.cjs:85`; the review finding. |
| 4 | Arming every fixed-roster peer's watch at route setup makes the focused 4.3 and 4.7.2 plain and silent rooms carry relay input on all four pages. | fact | The local 4.3/4.7.2 receipts show the paused page receiving all three relay carriers and every peer receiving the paused page's relay carrier. |
| 5 | The measured wait from the earlier slice remains valid: six intervals of the measured pause plus page pre-fault gap, with a 4 s floor and 30 s cap. | fact | The focused waits were 17.5-23.7 s; the hosted per-page waits were 24.9-27.1 s. |
| 6 | The final wait could pass and the later lobby sample retain only newer packets, so the returned direct evidence no longer covered the passed snapshot. | fact | Local plain-pause room before `freezeAfter`: the wait passed and the verifier failed `missing original direct input`; the freeze binds the receipt. |
| 7 | The Python verifier must read the wait receipt or a 4 s regression passes the end-to-end room. | fact | `_validate_wait` recomputes the bound from the recorded pause and page gaps; `short_wait` is rejected. |
| 8 | The first amendment's per-page conclusion is stale. The all-page requirement is reachable with the production fix and must remain the judge. | decision | #739 reopened; #743 tracked; the all-peer watch passes both pins locally. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Arm a receive watch for every fixed-roster peer at route setup; skip local/relay peers; re-arm after channel changes and restores. | `signalfish_fallback.gd` `_arm_direct_watches` | The all-peer fake-clock case and all fallback suites. |
| 2 | Add the all-peer fake-clock case and register it with the ownership probes. | `test_signalfish_fallback_failure.gd`, `ownership_probes.py` | Red before the fix (`relay_peers=[]`), green after ([V, W]). |
| 3 | Restore the all-page witness: required relay route, relay-only affected inputs, six-confirmation gate and four fallback snapshots. | `online_mesh_suspension.cjs`, `.py` | Focused 4.3/4.7.2 plain and silent rooms pass with all-page relay keys. |
| 4 | Keep the measured wait, the frozen final receipt and the Python wait check. | `.cjs`, `.py` | Node bound test; focused rooms; `short_wait` control. |
| 5 | Correct the stale retrospective and knowledge row; add the fallback guide line and the changelog entry. | `.llm`, `docs/signalfish-fallback.md`, `CHANGELOG.md` | `make lint-llm`, `make lint-source`. |

## Prune Ledger

- Fixed at source: the per-page relay acceptance from the withdrawn amendment;
  the missing all-peer receive watch; the fixed 4 s confirmation wait from the
  original failure.
- Fixed at source: the claim that the production cannot meet the all-page
  requirement; the watch arming was the cause.
- Added: the all-peer fake-clock case, the wait boundary test and the
  `short_wait` control. No new script.
- Retired: the per-page route rule and the direct-input fallback in the witness.
- Budget: one retrospective file, one corrected knowledge row and one guide
  paragraph.

## Review

- The review rejected the unapproved amendment and required the all-page check
  or a production fix. The production fix and restored witness are the result.
- The original OpenAI finding that direct input can substitute for relay input
  is resolved by restoring the relay-only predicate, not by an amendment.
- The CodeRabbit test findings are addressed by the all-peer fake-clock case,
  the wait boundary test, and the restored all-page verifier.

## Outcome

- Hosted Nightly <run> on <sha>: <result>.
- #743 tracks the production fix; #739 closes only after the hosted 4.3 and
  4.7.2 all-page receipts pass.
- Retro: findings-acted.
