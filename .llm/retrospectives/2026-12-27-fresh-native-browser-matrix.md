# Retrospective: 2026-12-27 fresh native browser profile matrix

## Work Under Review

- Scope: refresh all six configured native browser profiles on both pinned Godot
  editors at one fixed candidate, repair the reciprocal close-diagnostic false
  red that blocked the first chromium-firefox 4.7.2 run, and record the 120-room
  matrix evidence. Files: `scripts/reference/browser/native_online.cjs`,
  `scripts/reference/browser/native_online.test.cjs`,
  `docs/native-browser-matrix.md`, `docs/native-launch-contract.md`,
  `.llm/knowledge/harness-tooling.md`, and this artifact.
- Trigger: launch queue #44 item 2 named the full fresh browser-profile matrix
  as the next native release gate; the previous six-profile matrix was at the
  older `7d3cd367` candidate.
- Evidence base: first full dispatch at `a2d677dc` (runs `52040552494` through
  `52040564795`, with chromium-firefox 4.7.2 failed on artifact `17949000212`),
  witness fix commit `21dc6109`, fresh dispatches `52042370777`, `52042373091`,
  `52042375761`, `52042378219`, `52042380410`, `52042383334`,
  `progress/session-819-*`, and the 12 audited Web artifacts.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Godot's guarded removed-peer receive-cursor `ERR_UNAVAILABLE` line can print on either endpoint of the injected `close_link` channel, not only the initiating page. | fact / harness bug | Run `52040559813` artifact `17949000212`: 4.7.2 `mesh-recovery-overlap:4` failed with `index: 1`, `phase: physical channel close`, `recovery: true`, `initiator: false`; page 1's old channel index 2 closed and retired. The pre-fix classifier rejected it as a fatal error. |
| 2 | Recording both endpoint roles and accepting exactly one role only after the room passes preserves the guard proof while covering the reciprocal page. | technique | `closeDiagnosticApplies` now accepts one role only (`initiator: true, recipient: false` or the reverse) and rejects both-true, both-false, phase, recovery and text controls for both fixtures; success receipts resolve `target_index`/`target_uuid` to the other endpoint and sample `closed_channel_state` from the initiating page. `native_online.test.cjs` failed on the recipient observation before the change and passed 2/2 after; `test_browser_cleanup.py` passed 50 tests. |
| 3 | All six profiles pass on both pins at one candidate, and all 12 Web artifacts share one addon digest. | fact | 120 room receipts at candidate `21dc6109`; every `addon.zip` SHA-256 is `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f`, equal to the target qualification Web digest. `verify-rows.py` verified 120 rows against 12 receipts. |
| 4 | A harness-only fix still requires a new candidate head and full re-dispatch because receipts bind the runner/client hashes. | rule | First batch at `a2d677dc` had five passing profiles; after `21dc6109` the six fresh runs all bound the fixed harness hash and succeeded. |
| 5 | WebKit-family send-during-close warnings remain timing-dependent and valid only with a `stream-close` proof. | fact | Final matrix had 19 warnings across 8 rooms: WebKit 4.3 recovery 2; WebKit 4.7.2 close 2, recovery 1, overlap 2; Chromium/WebKit 4.3 overlap 3; Firefox/WebKit 4.3 overlap 1, 4.7.2 close 5, recovery 3. All passed the proof audit; final receipts had no `close_diagnostics`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Classify the exact engine line on either injected-pair endpoint with explicit `initiator`/`recipient` roles, reciprocal target fields and closer channel state, still gated on room pass. | `scripts/reference/browser/native_online.cjs`, `scripts/reference/browser/native_online.test.cjs` | Red recipient test before fix; green `node --test` 2/2; `test_browser_cleanup.py` 50 OK. |
| 2 | Record the engine diagnostic rule and archive-audit checks for both endpoint roles. | `docs/native-browser-matrix.md`, `.llm/knowledge/harness-tooling.md` | `make lint-llm`; archive audit replay passed all 120 rooms. |
| 3 | Re-dispatch all six profiles concurrently on fixed candidate `21dc6109` and record the refreshed same-candidate sections, remaining acceptance and launch-contract archive binding. | `docs/native-browser-matrix.md`, `docs/native-launch-contract.md` | Six runs success on both pins; 12 ZIP digests and addon hashes audited; `verify-rows.py` printed `verified 120 rows across 6 profiles against 12 receipts`. |
| 4 | Replace the stale one-profile-per-session candidate-ref fact with concurrent full-matrix dispatch and archive-digest binding facts. | `.llm/knowledge/harness-tooling.md` | `make lint-llm`, `make test-llm`. |

## Review and Limits

- The pre-fix test change was red for the exact recipient classification and acceptance assertions; the fix made both green without broadening the rule to unrelated pages, phases or text.
- Recorded limits: accepted `ERR_UNAVAILABLE` lines still rely on the production wrapper's guards indirectly through a passed room; final receipts contained no accepted diagnostics, so the recipient path is covered by unit tests and the red hosted artifact rather than a displayed accepted line. Physical Safari (#457), physical devices/signing (#452), the native default switch (#444), and live mixed-path/ICE cases (#38/#75/#612/#638) remain separate gates.
- Docs-only evidence rows were generated from the audited receipts; the machine-local row verifier was not committed because it needs downloaded artifacts.
- Fresh-context adversarial review found five findings; all were fixed before merge: the warning total is 19 warnings across 8 rooms; addon and packaged Web module digests are separate claims; the classifier requires exactly one boolean role and tests missing roles; the audit snippet checks `recovery: true` and compares `closed_channel_state` with the initiating page's `atClose` snapshot; and the matrix guidance no longer says other profiles remain or repeats the candidate sentence.
- Review feedback from OpenAI and CodeRabbit on the first push found the conflicting-role predicate, the unescaped table predicate and missing recipient-path controls; all were fixed in `7bb0a90a` and rechecked on the new head.

## Prune Ledger

- Retired: "initiating page only" close-diagnostic classification and the "one full profile per session" candidate-ref rule.
- Fixed at source: the classifier and receipt fields now model both injected-pair endpoint roles.
- Kept: historical candidate sections outside the six current same-candidate sections; per-profile archive digests are now identical but still recorded for each artifact; candidate matrix audit remains machine-local.
- Verify on touch: `node --test scripts/reference/browser/native_online.test.cjs`; `test_browser_cleanup.py`; `make gate`; hosted browser profile dispatch with `cell=all`.

## Outcome

- State: findings-acted
- Follow-ups: #444 remains open for the default switch after replacement gates and physical devices/signing (#452); #39/#75 retain live mixed-path and ICE gates; #44 retains the release queue.
