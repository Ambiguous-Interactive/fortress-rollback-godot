# Retrospective: 2026-12-15 native close diagnostic

## Work Under Review

- Scope: issue #753. Classify Godot's
  `ERROR: Method/function failed. Returning: ERR_UNAVAILABLE` line in the
  native browser witness only on the page that issued the injected
  `close_link` in a recovery room. Adds a pure classifier and Node test,
  records accepted lines in `close_diagnostics`, and updates the archive
  audit rule. Test harness only; no production behavior changed.
- Trigger: flaky hosted room failure in the same-candidate Firefox profile.
  The room aborted before its confirmed-history check.
- Evidence base: the red Node run at `363df1dd`, the green Node and Python
  wrapper runs, `make lint-source`, `make lint-llm`, `make test-llm` and
  `make test-reference` (session log
  `progress/session-768-native-close-diagnostic.md`).

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | `physicalClosers` keys are the warning *senders*: the WebKit send warning comes from the page whose channel is closed. The engine cursor line belongs to the page that issued `close_link`. Reusing the same map would have left the observed overlap line fatal. | fact | `scripts/reference/browser/native_online.cjs:2082` maps `[sender, closer]`; `scripts/reference/browser/native_recovery.cjs:136` sends `close_link` to `slots[0]`; the observed seat 2 is `slots[0]` of pair `[2,3]`. |
| 2 | A console line cannot be accepted at event time: the acceptance contract includes the room's close and recovery assertions, which finish much later. Defer the matching line and mark it accepted only in the room audit. | technique | `close diagnostic audit` runs before result assembly; the Node test asserts `closeDiagnosticAccepted(observed, false) === false`. |
| 3 | The reference harness had no Node test for `native_online.cjs` console classification, so the failure had no deterministic local witness. | harness | Red run at `363df1dd`: `TypeError: classifyConsoleText is not a function`; green run: 2 tests, 2 passed, registered in `scripts/reference/test_browser_cleanup.py`. |
| 4 | Runtime acceptance alone is not archive evidence. The room receipt must carry the classification, target and pre-close channel state so a later audit can join it to `direct` and `recoveryEvidence`. | technique | `close_diagnostics` in success and failure receipts; `docs/native-browser-matrix.md` replay checks `accepted`, `phase`, `initiator`, `closed_channel_state` and `target_uuid`. |
| 5 | The production wrapper already turns an unguarded `ERR_UNAVAILABLE` read into `SDK_FAILURE`. The room reaching the recovery audit is therefore the proof that its empty-buffer, non-local UUID and absent-peer guards held. | fact | `addons/fortress_rollback/transport/signalfish_webrtc.gd:252-263`; the accepted diagnostic is marked only after `assertRecoveredRoom` and the route/history checks. |
| 6 | A reference run that overlaps tracked edits fails `test_godot_runner` with `source_changed` even when the edited files are unrelated. The tree must stay frozen for the whole evidence run. | harness | `progress/session-768-test-reference.log`: `FAIL test_godot_runner.py`, `AssertionError: 1 != 0 : source_changed`; the failure appeared after retrospective and docs edits. |
| 7 | The frozen rerun hit the known parallel-timing flake in `test_owned_process.CancelHandleTests`; the standalone repeat passed and the next frozen run passed 56/56. | harness | `progress/session-768-test-reference-2.log`: `FAIL test_owned_process.py`; standalone `Ran 1 test in 0.014s / OK`; `progress/session-768-test-reference-3.log`: `Parallel unittest: 56 files, 0 failed; 773.1s summed process time. EXIT:0`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add the exact-line classifier and the deferred room audit. | `scripts/reference/browser/native_online.cjs` | Positive line plus phase, initiator, recovery and text controls; five targeted mutants killed. |
| 2 | Add the Node test and run it from the reference suite. | `scripts/reference/browser/native_online.test.cjs`, `scripts/reference/test_browser_cleanup.py` | `node --test` 2/2; Python wrapper `ok`; `make test-reference` 56 files, 0 failed. |
| 3 | Record the receipt fields in the archive audit rule and snippet. | `docs/native-browser-matrix.md` | Replay check rejects a missing or unaccepted diagnostic. |
| 4 | Update the stale #753 knowledge row with the initiator/target distinction and receipt shape. | `.llm/knowledge/harness-tooling.md` | `make lint-llm`, `make test-llm`. |

## Prune Ledger

- Fixed at source: the knowledge row said "#753 tracks classifying the line";
  it now records the accepted rule and the `physicalClosers` gotcha.
- Considered but out of scope: a new skill or a line in the browser-integration
  reference. The fact belongs in the existing harness-tooling table and the
  archive audit doc; the reference file is at its 300-line cap.
- Verify-on-touch: the Node test, its Python wrapper, `make lint-source`,
  `make lint-llm` and `make test-reference`.

## Review

- Structural pass: the change adds one pure classifier, one acceptance
  predicate and one evidence array. The deferred acceptance replaces no
  existing check and keeps every non-matching line fatal. Targeted mutants
  for phase, initiator, recovery, room-passed and exact text were killed.
  The fix round removed a dead post-audit sweep.
- Fresh-context adversarial review found two fixable gaps and four
  advisory/scope items. Fixed: the archive audit now checks the exact text,
  the planned closer and the plan-derived target; the room-passed gate is an
  explicit `roomPassed` value with a tested `auditCloseDiagnostics` helper.
  The wrapper-guard proof stays indirect because a direct counter would
  change production behavior, outside this issue's scope. The phase label
  keeps its existing short relay window inside `recoverPairs`.
- Re-review of the fix delta returned: `Recommendation: pass because the fix
  round closes both fixable audit gaps and introduces no new acceptance or
  failure-path defect.` It confirmed only the reviewed symbols and call sites
  exist: classifier `native_online.cjs:2052-2067`, handler `2266-2268`, audit
  call `2648-2658`.

## Outcome

- State: findings-acted
- Follow-ups: #755 (deterministic 4.3 compile skip) remains the next harness
  follow-up. Hosted browser evidence for the accepted line still belongs to
  #75.
