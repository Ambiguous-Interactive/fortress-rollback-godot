# Retrospective: 2026-12-14 same-candidate Firefox/WebKit profile

## Work Under Review

- Scope: issue #39 and the native browser matrix. The slice runs the full
  configured Firefox/WebKit room set on the fixed candidate checkout and both
  Godot pins, audits all 20 room receipts, records the profile rows, and
  triages the red Nightly mixed-suspension room. Files:
  `docs/native-browser-matrix.md`, this artifact, one knowledge row and issue
  #762.
- Trigger: the launch queue named Firefox/WebKit as the last unrecorded
  same-candidate profile; the main Gate was green while Nightly 49205998414
  failed one Chromium/Firefox 4.7.2 mixed job.
- Evidence base: run 49212496659 at
  `7d3cd367bc27b81ced33c4aaf02ff8bf349ac7d5`; artifacts 16717387625 and
  16717253851; 20 room replays; 20 route and teardown checks; `make lint-source`
  (766 files, 0 violations); `make lint-llm`; `make gate`; merge-group Gate
  49216939697; session log `progress/session-761-firefox-webkit.md`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Both Firefox/WebKit pins pass all ten configured rooms at one fixed candidate. | fact | Run 49212496659 completed both Web jobs and room steps `success`; frames 40/40/40/40/40/111/346/40/40/40 on 4.3 and 40/40/40/40/40/116/304/40/40/40 on 4.7.2. |
| 2 | The two pins produce different addon digests, so each row must bind its own archive. | fact | 4.3 addon `e6920e6a...`, 4.7.2 addon `6a3f295a...`; both matched `qualification.json`, the receipt pin hash and the packaged module `9ad27d35...`. |
| 3 | Send-during-close warnings appear in only four of the six close/replacement rooms. | fact | 4.3: zero close, five recovery, three overlap; 4.7.2: four close, zero recovery, four overlap. All 16 map to `stream-close` proofs. The first prose said "the close and replacement rooms", which overclaimed. |
| 4 | The published table can be checked independently against the receipts. | technique | `progress/session-761-firefox-webkit/verify-rows.py` printed `verified 20 Firefox/WebKit profile rows against 2 receipts`; the adversarial reviewer's own parser independently matched every row. |
| 5 | The 4.7.2 Chromium/Firefox mixed suspension room fails one-way: the paused page resolves while the other pages never receive its relay rows and restore direct first. | fact | Nightly 49205998414 and its rerun; ten local focused runs with three passes and seven failures; instrumented failures held the paused page in `relay_peers` for 86-98 publications with no relay row from it. |
| 6 | The first PR head's Gate failed the GDScript compile step while the same local `make gate` passed and the next head's Gate passed. | fact | Gate 49214267327 `Harness checks` failed at `GDScript compiles on both pinned engines` with exit 2; Gate 49215872470 on `8c7311f` passed the same step. Not reproduced locally. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Record the 20 Firefox/WebKit rows, audit prose and warning counts. | `docs/native-browser-matrix.md` | ZIP digests, addon and module hashes, 20 room replays, 20 route checks. |
| 2 | Name all six recorded profiles and remove the remaining-profile and branch-fixed wording. | `docs/native-browser-matrix.md` | Adversarial review and `make lint-llm`. |
| 3 | Fix the warning lead-in overclaim and the stale branch clause. | `docs/native-browser-matrix.md` commit `8c7311f` | Row verifier and `make lint-source`. |
| 4 | File the red Nightly reproduction with acceptance and controls. | #762 | Hosted run, artifact 16718186484, local red/green counts. |
| 5 | Record the one-way `during` failure diagnostic. | `.llm/knowledge/transport-tooling.md` | Instrumented local runs and the issue evidence. |

## Prune Ledger

- Fixed at source: the matrix text no longer claims a remaining profile or a
  branch-fixed condition, and no longer says every close/replacement room
  warned.
- Added: one matrix section, one retrospective, one knowledge row and #762.
  No new skill; the existing witness and fallback procedures still apply.
- Considered but out of scope: fixing #762 in this session. The missing
  relay direction needs a production fallback change plus a deterministic
  witness, which is a separate slice from recording the matrix.
- Verify-on-touch: `make lint-source` (766 files, 0 violations), `make lint-llm`
  and `make gate` (25/25 harness tests).

## Review

- A fresh-context adversarial reviewer parsed the table with its own script,
  recomputed both artifact ZIP digests, verified all 20 rows against the
  receipts, replayed every room, and checked the warning proofs and anchors. It
  found two low findings: the warning lead-in overclaimed and the
  branch-fixed sentence was stale. Both were fixed in `8c7311f`; no data
  mismatch was found.
- OpenAI review returned zero findings on both heads. CodeRabbit approved
  `2ec3cb35` and then hit its review limit on `8c7311f`; the rate limit is
  unavailable coverage for that head, not a clean result. Cursor Bugbot was
  unavailable for billing. The authenticated feedback scan covered all four
  surfaces at the merged head.
- Hosted merge-group Gate 49216939697 passed; the PR merged as `18ee12ef`.

## Outcome

- State: findings-acted
- Merged PR #761 as `18ee12efcda1cabbad74a5ba24c0087467e1d85f`; local `main`
  matches `origin/main`.
- Follow-ups: #762 owns the red 4.7.2 mixed suspension room. #39 keeps its
  remaining lifecycle and transport scope under #38 and #75.
