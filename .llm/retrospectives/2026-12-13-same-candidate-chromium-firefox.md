# Retrospective: 2026-12-13 same-candidate Chromium/Firefox profile

## Work Under Review

- Scope: issue #39 and the native browser matrix. The slice runs the full
  configured Chromium/Firefox room set on the fixed candidate checkout and both
  Godot pins, audits all 20 room receipts, and records the profile rows. Files:
  `docs/native-browser-matrix.md` and this artifact.
- Trigger: the launch queue named the Chromium/Firefox profile as the next ready
  task after the WebKit profile landed.
- Evidence base: run 49174044461 at
  `7d3cd367bc27b81ced33c4aaf02ff8bf349ac7d5`; artifacts 16701112925 and
  16701721975; 20 room replays; 20 route and teardown checks; `make lint-source`
  (766 files, 0 violations); `make lint-llm`; `make gate`; session log
  `progress/session-759-same-candidate-chromium-firefox.md`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Both Chromium/Firefox pins pass all ten configured rooms at one fixed candidate. | fact | Run 49174044461 completed both Web jobs and room steps `success`; 20 room replays; frames 40/40/40/40/40/103/300/40/40/40 on 4.3 and 40/40/40/40/47/102/204/40/40/40 on 4.7.2. |
| 2 | Browser peers alternate Chromium and Firefox by peer index, and the frozen game slots can differ from those indices. | fact | Every receipt names Chromium 156.0.8078.4 and Firefox 157.0 in alternating order; for example, 4.3 `mesh:4` peer indices [0,1,2,3] map to slots [3,0,1,2]. The docs name browser peers, not seats. |
| 3 | No room reported a close warning, so this profile adds no warning exception. | fact | All 20 `closeErrors` arrays are empty and every departure command reports code 0 and state `offline`. |
| 4 | The 4.7.2 close room and both overlap rooms need their own frame counts, not a copy of the WebKit or Firefox profiles. | fact | 4.7.2 `mesh-close:4` replayed 47 frames, `mesh-recovery:4` 102 and `mesh-recovery-overlap:4` 204; the same 4.3 rooms replayed 40, 103 and 300. |
| 5 | The docs table can be checked independently of the archive audit script. | technique | `progress/session-759-verify-rows.py` printed `verified 20 Chromium/Firefox profile rows against 2 receipts`, including the alternating browser name and version per peer. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Record the 20 Chromium/Firefox room rows and the audit prose. | `docs/native-browser-matrix.md` | ZIP digests, addon and module hashes, 20 room replays, 20 route checks. |
| 2 | Record that browser peers alternate by peer index while game slots differ. | `docs/native-browser-matrix.md` | Per-peer names and versions in both receipts. |
| 3 | Remove Chromium/Firefox from the remaining-profile list and point at the recorded section. | `docs/native-browser-matrix.md` | `make lint-source` and `make lint-llm`. |
| 4 | Verify the published table against both receipts with a separate parser. | Machine-local `progress/session-759` | `verified 20 Chromium/Firefox profile rows against 2 receipts`. |

## Prune Ledger

- Fixed at source: the remaining-profile list now names only Chromium/WebKit and
  Firefox/WebKit, so the next session cannot select an already recorded profile.
- Added: one matrix section and one retrospective. No new knowledge row: the
  mixed-profile index and slot rule already exists in the archive-audit section.
- Considered but out of scope: committing the table verifier. It needs the
  external artifact ZIPs, so CI cannot gate it; the parser remains machine-local.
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
- A fresh-context adversarial review checked the new docs claims against the two
  receipts. It found the frozen-slot statement overstated the two-seat rooms:
  both 4.3 two-seat rooms and 4.7.2 `mesh:2` keep slot equal to peer index. The
  sentence now says the slots can differ, matching the archive-audit contract.
- Hosted review and merge evidence belongs to the session PR and the merged
  commit record.

## Outcome

- State: pending-review
- Follow-ups: #39 owns the Chromium/WebKit and Firefox/WebKit profiles on the
  same candidate branch. #75 keeps live relay congestion, asymmetric routes and
  terminal SDK/incarnation cases.
