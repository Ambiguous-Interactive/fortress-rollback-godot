# Retrospective: 2026-12-13 same-candidate WebKit profile

## Work Under Review

- Scope: issue #39 and the native browser matrix. The slice runs the full
  configured WebKit room set on the fixed candidate checkout and both Godot
  pins, audits all 20 room receipts, and records the profile rows. Files:
  `docs/native-browser-matrix.md` and this artifact.
- Trigger: the launch queue named the WebKit profile as the next ready task
  after the Firefox profile landed.
- Evidence base: run 49141032473 at
  `7d3cd367bc27b81ced33c4aaf02ff8bf349ac7d5`; artifacts 16687848781 and
  16687738054; 20 room replays; 20 route and teardown checks; `make
  lint-source` (766 files, 0 violations); `make lint-llm`; `make gate`; session
  log `progress/session-758-same-candidate-webkit.md`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Both WebKit pins pass all ten configured rooms at one fixed candidate. | fact | Run 49141032473 completed both Web jobs and room steps `success`; 20 room replays; frames 40/40/40/40/40/110/292/40/40/40 on 4.3 and 40/40/40/40/45/118/251/40/40/40 on 4.7.2. |
| 2 | The 4.3 replacement rooms can emit one send-during-close warning each. Both map to a completed `stream-close` proof on the closed reciprocal channel, and the final peers snapshot shows the old channel and connection retired. | fact | 4.3 `mesh-recovery:4` and `mesh-recovery-overlap:4` each report one `closeErrors` entry in `physical channel close`; the replay asserts its proof. The existing knowledge row already requires this check; no new row. |
| 3 | Addon archive digests differ across the two pins, so each receipt must bind its own archive. | fact | 4.3 addon `6834deee...` and 4.7.2 addon `f434d98b...`; each matched its own `qualification.json`, receipt and staged/exported Web module `9ad27d35...`. |
| 4 | The profile instruction named Firefox as the next run after the Firefox profile had landed. | harness | `docs/native-browser-matrix.md:69-73` named `qualification=firefox`; the already-recorded Firefox section is directly below it. The wording now names no profile, so later profile sessions do not edit it again. |
| 5 | The docs table can be checked independently of the archive audit script. | technique | `progress/session-758-verify-rows.py` printed `verified 20 WebKit profile rows against 2 receipts` from the two ZIPs. |
| 6 | Playwright 1.64.1 still resolves WebKit 27.2, matching the historical stock rows. | fact | Every receipt peer reports `webkit 27.2`; the pinned browser install step uses Playwright 1.64.1. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Record the 20 WebKit room rows and the audit prose, including the accepted 4.3 warnings. | `docs/native-browser-matrix.md` | ZIP digests, addon and module hashes, 20 room replays, 20 route checks. |
| 2 | Remove WebKit from the remaining-profile list and point at the recorded section. | `docs/native-browser-matrix.md` | `make lint-source` and `make lint-llm`. |
| 3 | Replace the hardcoded next-profile name with "each remaining profile" so the instruction stays correct while the three mixed profiles land. | `docs/native-browser-matrix.md` | `make lint-llm`; the remaining list is the single source of profile order. |
| 4 | Verify the published table against both receipts with a separate parser. | Machine-local `progress/session-758` | 20 rows, one per cell and pin. |

## Prune Ledger

- Fixed at source: the Chromium profile's next-run instruction named Firefox
  after Firefox was recorded. It now points at the remaining-profile list, so
  the instruction cannot go stale once per profile.
- Added: one matrix section and one retrospective. No new knowledge row: the
  existing WebKit warning rule already covered the observed close warnings.
- Considered but out of scope: committing the table verifier. It needs the
  external artifact ZIPs, so CI cannot gate it; the reproducible audit recipe
  stays in the matrix document and the parser remains machine-local.
- Considered but out of scope: the retrospective store is above the ~15-file
  guidance; consolidation is a store-wide task, not part of this slice.
- Verify-on-touch: `make lint-source` (766 files, 0 violations) and
  `make lint-llm` (sizes, index, stubs and links valid).

## Review

- The archive audit is the independent review. It recomputes both ZIP digests,
  matches each addon and packaged Web module, checks the ten cells and every
  browser version per receipt, verifies each log hash, replays every room
  through the checkout's comparator and shape assertions, and checks route,
  teardown, leave and expiry behavior independently of the witness verdict.
- A fresh-context adversarial review checked the new docs claims against the
  two receipts and the replay output. Its blocker (the run instruction lost the
  qualification selector on 617dbd8e) is already fixed in 0fbaecb7. Its
  advisory finding (the Firefox section is below the instruction, not above)
  is fixed in this artifact.
- Hosted review and merge evidence belongs to the session PR and the merged
  commit record.

## Outcome

- State: findings-acted
- Follow-ups: #39 owns the three mixed profiles on the same candidate branch.
  #75 keeps live relay congestion, asymmetric routes and terminal
  SDK/incarnation cases.
