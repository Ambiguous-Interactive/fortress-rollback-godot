# Retrospective: 2026-12-13 same-candidate Chromium profile

## Work Under Review

- Scope: issue #39 and the native browser matrix. The slice runs the full
  configured Chromium room set on one fixed candidate checkout and both Godot
  pins, audits all 20 room receipts, and records the profile rows. Files:
  `docs/native-browser-matrix.md`, `.llm/knowledge/harness-tooling.md`, this
  artifact.
- Trigger: the launch queue named the same-candidate matrix as the next ready
  task after the mixed WebKit rooms landed.
- Evidence base: run 49044149597 at
  `7d3cd367bc27b81ced33c4aaf02ff8bf349ac7d5`; artifacts 16646313452 and
  16646762364; 20 room replays; `make lint-source`, `make lint-llm` and
  `make gate`; Gates 49045538139 (`a8bc146b`), 49046712516 (`2c85a619`) and
  grouped 49047029673 (72 success, 2 skipped, `CONTROLS: success`,
  `MATRIX: success`); OpenAI 0 findings; CodeRabbit rate limited on the final
  head. Merge commit: #751 `d9981dd6d2bb84edb42141eb9e0d685e844d64b5`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | A branch pinned to the code checkout lets separate sessions qualify the same code while docs-only evidence lands on `main`. | technique | `qualify/native-candidate-7d3cd367` resolves to `7d3cd367bc27b81ced33c4aaf02ff8bf349ac7d5`; the run's `head_sha` matches. |
| 2 | One full profile dispatch covers all ten configured rooms on both pins in about 12 minutes. | fact | Run 49044149597 started 00:10:14 and completed 00:22:10; both Web jobs concluded `success`. |
| 3 | Both pins can produce the same addon archive digest even when the receipt `staged` inventories differ in generated `.uid` entries. | fact | Both receipts name addon `09b760a353a13afc3c8daa6946d216907a9e6eb3bea211f1b1599acc28114b02`; the 4.7.2 staged map adds `fortress.gdextension.uid` and extra SDK `.uid` files. |
| 4 | Expected cell lists must be sorted on both sides before comparison: lexical order puts `mesh-close` before `mesh-startup`. | technique | The first audit printed `false` for `cells` and `attempted_cells`; sorting both sides made all 20 rooms pass. |
| 5 | The close room's `afterClose` snapshot precedes relay fallback, so relay counts can be absent there and must compare as zero. | technique | The first room audit failed the increase check on undefined; treating missing as 0 passes both pins and the historical Chromium receipt. |
| 6 | The local audit did not require one terminal snapshot per slot, so a missing expiry could pass. | harness | Deleting one `terminal` entry from the 4.3 close log passed before the fix; it now fails with `every seat reports a terminal snapshot`. |
| 7 | Three docs claims were broader than the receipts: addon-to-pins binding, browser slot order, and describing cross-seat snapshot equality as an independent canonical check. | rule | A fresh-context review named each claim; the corrected wording is limited to `qualification.json`, the receipt, page order, and cross-seat equality. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Record the 20 Chromium room receipts at one candidate. | `docs/native-browser-matrix.md` (PR #751) | ZIP digests, addon and module hashes, receipt/log equality, 20 replays. |
| 2 | Require all ten configured room shapes per remaining profile on the fixed ref. | `docs/native-browser-matrix.md` (PR #751) | The remaining-acceptance text and the `cell=all` default note. |
| 3 | Record the fixed-candidate qualification rule. | `.llm/knowledge/harness-tooling.md` | The knowledge row cites this run, section and branch. |
| 4 | Enforce terminal completeness in the machine-local audit and keep a failing control. | `.cache/scratch/session-751/audit-room.cjs` | `progress/session-751-terminal-control.out` fails; `progress/session-751-audit-3.log` replays 20 rooms. |

## Prune Ledger

- Fixed at source: the generic "the release needs all configured profiles"
  sentence in `Remaining acceptance`. It now names the recorded profile and the
  ten-shape requirement for the five remaining profiles.
- Fixed at source: three overstatements in the new section, replaced with the
  exact receipts and cross-seat comparison wording.
- Added: one matrix section and one knowledge-row sentence. No new script is
  committed; the audit harness stays in machine-local `.cache/scratch/`.
- Verify-on-touch: `make lint-source` (766 files, 0 violations) and
  `make lint-llm` (index, stubs and instructions valid).

## Review

- The archive audit is the independent review. It recomputes both ZIP digests,
  matches the addon and packaged Web module, verifies the ten cells per
  receipt, checks each log hash, and replays every room through the checkout's
  comparator and shape assertions.
- A fresh-context adversarial review found six advisory items on the earlier
  heads. The three docs wording defects and the `cell=all` default were fixed
  in 2c85a619; the terminal-length gap was fixed in the local audit. The
  comparator-path item needed no repo change because the working-tree client
  and recovery scripts hash-match the candidate checkout. A focused re-review
  of that fix diff returned CLEAN.
- CodeRabbit's one finding on head a8bc146b was fixed in 04bd14ac and the
  thread is resolved. Its review on the current head was rate limited (check
  run `9a4dd54a`, Prepare review scope skipped), so the stale changes request
  on a8bc146b was dismissed with that rationale. Bugbot reported on-demand
  usage disabled. Both are recorded as unavailable coverage, not clean review.

## Outcome

- State: `findings-acted`
- Follow-ups: #39 owns the Firefox, WebKit, Chromium/Firefox,
  Chromium/WebKit and Firefox/WebKit profiles on the same candidate branch.
  #75 keeps the live relay congestion, asymmetric-route and terminal
  SDK/room-incarnation cases with #38.
