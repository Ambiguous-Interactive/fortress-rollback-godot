# Retrospective: 2026-12-12 mixed WebKit acceptance

## Work Under Review

- Scope: issue #75 and the native browser matrix. The slice adds the
  Chromium/WebKit and Firefox/WebKit four-seat `mesh-recovery:4` and
  `mesh-recovery-overlap:4` receipts on both Godot pins, the corrected
  close-warning audit check, the matrix section, and the remaining-acceptance
  update. Files: `docs/native-browser-matrix.md`,
  `.llm/knowledge/harness-tooling.md`, this artifact.
- Trigger: the launch queue named the two missing mixed profiles after the
  Chromium/Firefox rooms landed.
- Evidence base: runs 49037236228, 49037238467, 49037240876 and 49037243028 at
  `02ea8f94249dea61a5a4a65999d495085237b45f`; eight ZIP digest checks; twelve
  replacement replays; eight mutation controls; the historical Chromium/WebKit
  `mesh-close:4` log; `make lint-source`, `make lint-llm` and `make gate`;
  Gates 49038857816, 49039255661 and 49041515295; grouped run 49041743294.
  Merge commits: #748 `093ae1c7`, #747 `598306f1`, #749 `e296bdf9`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Both mixed WebKit profiles pass the four-seat replacement and overlap rooms on both pins with stock budgets. | fact | Eight room steps `success`; frames 94/90, 189/247, 104/114 and 230/373; grouped run 49041743294 completed 74 jobs with zero failures. |
| 2 | WebKit physical-close warnings are closure evidence, not teardown defects. A blanket `closeErrors == []` audit rejects valid WebKit fault rooms. | technique | Chromium/WebKit overlap 4.3 reported three warnings, Firefox/WebKit 4.3 four and 4.7.2 two; each has a `stream-close` proof on the old reciprocal channel, and no departure error. The recovery rooms reported none, so warning-free is not assumed. |
| 3 | The corrected check must reject an unproved, wrong-type or out-of-phase warning while accepting the known WebKit send text, and it must run for every room shape. | technique | Eight mutations of the 4.3 Chromium/WebKit overlap log fail with the named proof, phase, sender, counterpart or text reason; twelve replacement logs and the historical Chromium/WebKit `mesh-close:4` log pass. |
| 4 | The audit check and the evidence it judges must not land in one change. | rule | The OpenAI review on PR #747 found the gate change; PR #748 carries the check with its own controls, and #747 carries only the receipts. |
| 5 | A transient proof snapshot cannot be required to carry `connectionClosed`; the final peers snapshot is the authoritative retirement evidence. | technique | Clearing `connectionClosed` only in the proof snapshot still passes, while the final `peers` check fails with `the old channel and connection retires`. |
| 6 | The four-seat replacement and overlap matrix is complete for Chromium, Firefox, Chromium/Firefox, Chromium/WebKit and Firefox/WebKit on both pins. | fact | The matrix section and the [remaining-acceptance update](../../docs/native-browser-matrix.md#remaining-acceptance). |
| 7 | The overlap rooms keep the same retry shape across profiles: pair 0-1 recovers after the dropped first Offer on attempt 2, and pair 2-3 on attempt 1. | fact | `recoveryEvidence.pairs` in all four overlap receipts. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Record the eight WebKit rooms with archive, addon and frame counts. | `docs/native-browser-matrix.md` (PR #747) | ZIP digests, receipt checks and room replays. |
| 2 | Accept WebKit warnings only with a completed `stream-close` proof and keep teardown errors fatal. | `docs/native-browser-matrix.md` and `.llm/knowledge/harness-tooling.md` (PR #748, hardened by #749) | Twelve replacement replays, the historical `mesh-close:4` log and eight mutation controls. |
| 3 | Apply the warning rule to every room shape and let the final peers snapshot own connection retirement. | `docs/native-browser-matrix.md` (PR #749) | `mesh-close:4` replay; proof-only `connectionClosed` mutation passes while the final retirement check fails. |
| 4 | Replace the stale mixed-overlap gap with the next remaining #75 cases and #39. | `docs/native-browser-matrix.md` (PR #747) | `make lint-source`; `make lint-llm`. |

## Prune Ledger

- Fixed at source: the claim that Chromium/WebKit and Firefox/WebKit overlap
  cells remain open.
- Fixed at source: the blanket zero-close-error audit rule. It now accepts only
  a proved physical-close warning and keeps departure and teardown errors
  fatal.
- Fixed at source: the generic warning rule and proof type; the audit now runs
  for every room shape and requires `stream-close`.
- Added: one matrix section and one knowledge-row sentence. No new script is
  committed.
- Verify-on-touch: `make lint-source` (766 files, 0 violations) and
  `make lint-llm` (index, stubs and instructions valid).

## Review

- The archive audit is the independent review of the eight receipts. Each
  replay compares original input rows and canonical snapshots through
  restoration and two frames past the restored frontier.
- The eight mutation controls are the negative controls for the corrected
  warning check. Each fails for the named defect, and the four prior
  Chromium/Firefox logs still pass.
- OpenAI review on the combined PR #747 found that the check and the evidence
  it judged were in one change. The split landed the check in #748 (merged as
  `093ae1c7`) and rebased #747 onto it; the review thread is resolved.
- OpenAI review on the rebased head reported a 180-column table violation.
  `scripts/check_source_line_lengths.py` excludes Markdown, `make lint-source`
  reports 766 files with zero violations, and the file already had 48
  over-180 table rows. The finding was declined with that evidence and the
  thread resolved.
- A fresh-context adversarial review found the wrong room count, a proof type
  that was not `stream-close`, a warning rule scoped only to replacement
  cells, and the transient `connectionClosed` requirement. The room-count fix
  is in #747; the other three are in #749 with their controls.
- CodeRabbit was rate limited on both heads and produced no finding. Bugbot
  reported on-demand usage disabled. Recorded as unavailable coverage, not a
  clean review.

## Outcome

- State: `findings-acted`
- Follow-ups: #39 owns the same-candidate matrix. #75 keeps the live relay
  congestion, asymmetric-route and terminal SDK/room-incarnation cases with
  #38.
