# Retrospective: 2026-12-14 same-candidate Chromium/WebKit profile

## Work Under Review

- Scope: issue #39 and the native browser matrix. The slice runs the full
  configured Chromium/WebKit room set on the fixed candidate checkout and both
  Godot pins, audits all 20 room receipts, and records the profile rows. Files:
  `docs/native-browser-matrix.md` and this artifact.
- Trigger: the launch queue named the Chromium/WebKit profile as the next ready
  task after the Chromium/Firefox profile landed.
- Evidence base: run 49193993389 at
  `7d3cd367bc27b81ced33c4aaf02ff8bf349ac7d5`; artifacts 16709998102 and
  16710067104; 20 room replays; 20 route and teardown checks; `make lint-source`
  (766 files, 0 violations); `make lint-llm`; `make gate`; session log
  `progress/session-760-same-candidate-chromium-webkit.md`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Both Chromium/WebKit pins pass all ten configured rooms at one fixed candidate. | fact | Run 49193993389 completed both Web jobs and room steps `success`; 20 room replays; frames 40/40/40/40/40/96/268/40/40/40 on 4.3 and 40/40/40/40/49/106/232/40/40/40 on 4.7.2. |
| 2 | Chromium/WebKit reports accepted send-during-close warnings in the close and overlap rooms on both pins. | fact | 4.3 close two warnings and overlap one; 4.7.2 close seven and overlap three. Every warning is in the injected `physical channel close` and maps to a `stream-close` proof with one closed reciprocal counterpart. The existing warning rule already covers them; no new knowledge row. |
| 3 | Browser peers alternate by peer index while the frozen game slots can differ. | fact | Every receipt names Chromium 156.0.8078.4 and WebKit 27.2 in alternating order; the docs name browser peers, not seats. |
| 4 | The two pins produce different addon archive digests, so each receipt must bind its own archive. | fact | 4.3 addon `37b08c67...` and 4.7.2 addon `f57cc537...`; both receipts and the packaged Web module `9ad27d35...` matched. |
| 5 | The docs table can be checked independently of the archive audit script. | technique | `progress/session-760/verify-rows.py` printed `verified 20 Chromium/WebKit profile rows against 2 receipts`, including the alternating browser name and version per peer. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Record the 20 Chromium/WebKit room rows, the accepted warnings and the audit prose. | `docs/native-browser-matrix.md` | ZIP digests, addon and module hashes, 20 room replays, 20 route checks. |
| 2 | Remove Chromium/WebKit from the remaining-profile list and point at the recorded section. | `docs/native-browser-matrix.md` | `make lint-source` and `make lint-llm`. |
| 3 | Verify the published table against both receipts with a separate parser. | Machine-local `progress/session-760` | `verified 20 Chromium/WebKit profile rows against 2 receipts`. |

## Prune Ledger

- Fixed at source: the remaining-profile list now names only Firefox/WebKit, so
  the next session cannot select an already recorded profile.
- Added: one matrix section and one retrospective. No new knowledge row: the
  mixed-profile index, slot rule and warning proof already exist in the
  archive-audit section.
- Considered but out of scope: committing the table verifier. It needs the
  external artifact ZIPs, so CI cannot gate it; the parser remains
  machine-local.
- Considered but out of scope: the retrospective store remains above the ~15-file
  guidance; consolidation is a store-wide task, not part of this slice.
- Verify-on-touch: `make lint-source` (766 files, 0 violations) and
  `make lint-llm` (sizes, index, stubs and links valid).

## Review

- The archive audit is the independent review. It recomputes both ZIP digests,
  matches each addon and packaged Web module, checks the ten cells and every
  browser version per receipt, verifies each log hash, replays every room
  through the checkout's comparator and shape assertions, and checks route,
  teardown, leave and expiry behavior independently of the witness verdict.
- A fresh-context adversarial review independently confirmed both ZIP digests,
  the addon and Web module hashes, the ten cells, the 20 table rows, peer
  alternation, the prose frame counts, every warning proof and the remaining
  profile edit against the two receipts. It ran the checkout comparators for
  all 20 rooms and both recovery assertions. It found no actionable findings.
- Hosted review and merge evidence belongs to the session PR and the merged
  commit record.

## Outcome

- State: findings-acted
- Follow-ups: #39 owns the Firefox/WebKit profile on the same candidate branch.
  #75 keeps live relay congestion, asymmetric routes and terminal
  SDK/incarnation cases.
