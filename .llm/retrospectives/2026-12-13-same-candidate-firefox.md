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
| 2 | The first 4.7.2 attempt aborted only on Godot's removed-peer receive-cursor print, before the confirmed-history check. The same cell and the full profile passed on rerun. The witness treats every console `ERROR:` line as fatal, so this is a false red until classified; the line alone is not proof, because the wrapper accepts the read only after its empty-buffer, non-local UUID and absent-peer guards. | harness | Run 49057106475 artifact 16651519351, seat 2, `physical channel close`: `ERROR: Method/function failed. Returning: ERR_UNAVAILABLE`; the wrapper guards in `addons/fortress_rollback/transport/signalfish_webrtc.gd`; run 49058600023 passed the cell and run 49059419526 passed all 20 rooms. Tracked by #753. |
| 3 | Addon archive digests differ across builds of the same pin, so each receipt must bind its own archive. | fact | The first 4.3 build was `cc397992...` and the rerun was `3fb1728d...`; the 4.7.2 rerun was `0335fd98...`. Each archive matched its own `qualification.json`, receipt and staged/exported Web module. |
| 4 | The docs table can be checked independently of the archive audit script. | technique | `.cache/scratch/session-753/verify-doc-rows.py` printed `verified 20 Firefox profile rows against 2 receipts` from the two ZIPs. |
| 5 | The fixed candidate ref lets evidence land on `main` while later profiles dispatch the same code checkout. | fact | `qualify/native-candidate-7d3cd367` resolves to `7d3cd367`; every run's `head_sha` matches. |
| 6 | The Godot 4.3 compile skip is nondeterministic: `webrtc_physical.gd` can load three times without the expected crash. A docs-only PR failed Gate 49061219610 attempt 1 on it; attempt 2 passed with no code change. | harness | Gate run 49061219610 attempts 1 and 2; `.llm/knowledge/gdscript-formatter.md` records 8/8 main and 7/8 probe crashes; issue #755. |
| 7 | The receipt `peers` array is ordered by browser peer index; `peer.slot` is the frozen game slot and can differ. A docs claim that says "seat" without qualification can attribute a close or recovery pair to the wrong game slot. | rule | The 4.7.2 close receipt closes peer index 0 with slot 2; the overlap pairs are peer indices [0,1] and [2,3] but game slots [1,3] and [0,2]. The docs now name peer indices and the audit section defines the distinction. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Record the 20 Firefox room rows and the audit prose. | `docs/native-browser-matrix.md` | ZIP digests, addon and module hashes, 20 room replays. |
| 2 | Remove Firefox from the remaining-profile list and point at the recorded section. | `docs/native-browser-matrix.md` | `make lint-llm` and `make lint-source`. |
| 3 | Record the witness false red and open a precise follow-up. | `.llm/knowledge/harness-tooling.md`, #753 | Failed artifact 16651519351, single-cell run 49058600023, full rerun 49059419526. |
| 4 | Verify the published table against both receipts with a separate parser. | Machine-local `progress/session-753` | 20 rows, one per cell and pin. |
| 5 | Record the nondeterministic 4.3 compile skip and open a follow-up. | #755 | Gate 49061219610 attempt 1 failure and attempt 2 pass. |

## Prune Ledger

- Fixed at source: the remaining-acceptance sentence listed Firefox among the
  five profiles that still need a full run. It now names the recorded Firefox
  profile and keeps WebKit, Chromium/Firefox, Chromium/WebKit and Firefox/WebKit.
- Added: one matrix section, one knowledge row and two follow-up issues
  (#753, #755). No new committed script; the table verifier and archive audit
  stay machine-local.
- Considered but out of scope: the retrospective store holds 321 artifacts,
  far above the ~15 guidance. Consolidating it is a separate store-wide task.
- Verify-on-touch: `make lint-source` (766 files, 0 violations) and
  `make lint-llm` (sizes, index, stubs and links valid).

## Review

- The archive audit is the independent review. It recomputes both ZIP digests,
  matches each addon and packaged Web module, checks the ten cells and every
  browser version per receipt, verifies each log hash, and replays every room
  through the checkout's comparator and shape assertions.
- A fresh-context adversarial review checked every new docs claim against the
  two receipts. It verified the 20 rows, hashes, frame counts, route behavior,
  close/recovery evidence and departures. It found that "seat" was ambiguous
  between browser peer index and frozen game slot, and that the relay-free
  sentence could be read to include the startup and close shapes. The docs now
  name peer indices, limit that sentence to the plain mesh rooms, and define
  the index/slot distinction in the archive-audit section.
- OpenAI review found the same direct-room scope and an absolute issue link.
  Both were fixed in 77946b3e and the threads were resolved. CodeRabbit found
  the wrapper-guard nuance; the knowledge row now requires the empty-buffer,
  non-local UUID and absent-peer guards, and its thread is resolved. Its
  additional comment confirmed the historical Firefox table scope needs no
  change.
- Gate 49061219610 attempt 1 failed only on the nondeterministic 4.3 compile
  skip; attempt 2 passed. #755 tracks that skip. The Gate on the final head and
  the grouped qualification run are recorded on PR #754.

## Outcome

- State: findings-acted
- Follow-ups: #39 owns the WebKit and three mixed profiles on the same
  candidate. #753 owns the witness diagnostic classification. #75 keeps live
  relay congestion, asymmetric routes and terminal SDK/incarnation cases.
