# Retrospective: 2026-12-13 same-candidate Firefox profile

## Work Under Review

- Scope: issue #39 and the native browser matrix. The slice runs the full
  configured Firefox room set on the fixed candidate checkout and both Godot
  pins, audits all 20 room receipts, and records the profile rows. Files:
  `docs/native-browser-matrix.md`, `.llm/knowledge/harness-tooling.md`, this
  artifact, and follow-up issue #753.
- Trigger: the launch queue named the Firefox profile as the next ready task
  after the Chromium profile landed.
- Evidence base: run 49059419526 at
  `7d3cd367bc27b81ced33c4aaf02ff8bf349ac7d5`; artifacts 16652977801 and
  16654115482; 20 room replays; run 49057106475 (first 4.7.2 attempt);
  run 49058600023 (single-cell repeat); `make lint-source`, `make lint-llm`
  and `make gate`; session log
  `progress/session-753-same-candidate-firefox.md`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Both Firefox pins pass all ten configured rooms at one fixed candidate. | fact | Run 49059419526 completed both Web jobs and room steps `success`; 20 room replays; frames 40/40/40/40/40/102/374/40/40/40 on 4.3 and 40/40/40/40/40/105/259/40/40/40 on 4.7.2. |
| 2 | The first 4.7.2 attempt aborted only on Godot's removed-peer receive-cursor print, before the confirmed-history check. The same cell and the full profile passed on rerun. The witness treats every console `ERROR:` line as fatal, so this is a false red until classified. | harness | Run 49057106475 artifact 16651519351, seat 2, `physical channel close`: `ERROR: Method/function failed. Returning: ERR_UNAVAILABLE`; the production wrapper handles the matching empty read in `addons/fortress_rollback/transport/signalfish_webrtc.gd`; run 49058600023 passed the cell and run 49059419526 passed all 20 rooms. Tracked by #753. |
| 3 | Addon archive digests differ across builds of the same pin, so each receipt must bind its own archive. | fact | The first 4.3 build was `cc397992...` and the rerun was `3fb1728d...`; the 4.7.2 rerun was `0335fd98...`. Each archive matched its own `qualification.json`, receipt and staged/exported Web module. |
| 4 | The docs table can be checked independently of the archive audit script. | technique | `.cache/scratch/session-753/verify-doc-rows.py` printed `verified 20 Firefox profile rows against 2 receipts` from the two ZIPs. |
| 5 | The fixed candidate ref lets evidence land on `main` while later profiles dispatch the same code checkout. | fact | `qualify/native-candidate-7d3cd367` resolves to `7d3cd367`; every run's `head_sha` matches. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Record the 20 Firefox room rows and the audit prose. | `docs/native-browser-matrix.md` | ZIP digests, addon and module hashes, 20 room replays. |
| 2 | Remove Firefox from the remaining-profile list and point at the recorded section. | `docs/native-browser-matrix.md` | `make lint-llm` and `make lint-source`. |
| 3 | Record the witness false red and open a precise follow-up. | `.llm/knowledge/harness-tooling.md`, #753 | Failed artifact 16651519351, single-cell run 49058600023, full rerun 49059419526. |
| 4 | Verify the published table against both receipts with a separate parser. | Machine-local `progress/session-753` | 20 rows, one per cell and pin. |

## Prune Ledger

- Fixed at source: the remaining-acceptance sentence listed Firefox among the
  five profiles that still need a full run. It now names the recorded Firefox
  profile and keeps WebKit, Chromium/Firefox, Chromium/WebKit and Firefox/WebKit.
- Added: one matrix section, one knowledge row and one follow-up issue. No new
  committed script; the table verifier and archive audit stay machine-local.
- Verify-on-touch: `make lint-source` (766 files, 0 violations) and
  `make lint-llm` (sizes, index, stubs and links valid).

## Review

- The archive audit is the independent review. It recomputes both ZIP digests,
  matches each addon and packaged Web module, checks the ten cells and every
  browser version per receipt, verifies each log hash, and replays every room
  through the checkout's comparator and shape assertions.
- A fresh-context adversarial review checked every new docs claim against the
  two receipts. Findings and dispositions are recorded below once available.
- The CI Gate and grouped qualification run provide the delivery evidence.

## Outcome

- State: findings-acted
- Follow-ups: #39 owns the WebKit and three mixed profiles on the same
  candidate. #753 owns the witness diagnostic classification. #75 keeps live
  relay congestion, asymmetric routes and terminal SDK/incarnation cases.
