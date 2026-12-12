# Retrospective: 2026-12-12 mixed-browser replacement

## Work Under Review

- Scope: issue #75 and the native browser matrix. The slice adds the
  Chromium/Firefox four-seat `mesh-recovery:4` and
  `mesh-recovery-overlap:4` receipts on both Godot pins, the replay checks
  for the archived replacement records, the updated remaining-acceptance
  list, and the four-seat suspension route-sample fix that the grouped
  qualification exposed. Files: `docs/native-browser-matrix.md`,
  `.llm/knowledge/harness-tooling.md`,
  `scripts/reference/browser/online_mesh_suspension.cjs`,
  `scripts/reference/browser/online_mesh_suspension.test.cjs`, this artifact.
- Trigger: external-knowledge and qualification work: four hosted browser
  rooms, an archive audit, mutation controls, and two grouped matrix
  failures on the same four-seat room.
- Evidence base: runs 48995578797 and 48995593347 at
  `faf41f60fd5f944cf3db0175b60d8d7c8b93f610`; four ZIP digest checks;
  `assertRecoveredRoom` and `compareHistory` replays at 103, 90, 220 and 210
  confirmed frames; ten named mutation controls; grouped candidates
  c8da1eb4, a42ab4d2 and c96d43f7; `make lint-source` and `make lint-llm`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The Chromium/Firefox four-seat rooms close the last missing replacement entry in the historical table and one of its three missing overlap entries. Both room shapes pass on both pins with the current fallback budgets. | fact | Runs 48995578797 and 48995593347; receipts 16625374228, 16626615150, 16625474442 and 16626630132. |
| 2 | `assertRecoveredRoom` verifies room stability and healthy-channel progress, but it does not re-check freshness, retired old connections or the final relay route. A replay that calls only it accepts a consistently reused ICE credential, an open old connection and a final relay route. The first credential control wrote `.local` on the replacement array, so it was a no-op; the corrected control updates the evidence and both channel snapshots consistently. | technique | `scripts/reference/browser/native_recovery.cjs` `assertRecoveredRoom`; the `connection-closed` and `final-relay` mutations passed the first replay. The corrected `credential` control passes `assertRecoveredRoom` and fails the freshness check with `replacement uses a fresh local ICE credential`. |
| 3 | Replay checks must assert the archived facts themselves: fresh and reciprocal ICE credentials, positive direct input both ways, retired old channels and connections, the expected pair list, empty restored and final relay lists, and the Leave and close-error outcomes. | technique | After adding those checks, the controls fail with `replacement uses a fresh local ICE credential`, `reciprocal credentials`, `old physical channel and connection retire`, `restored room is fully direct`, `final room is fully direct`, `expected replacement pairs`, `one Leave per seat` and the close-error diff. |
| 4 | A mixed-profile receipt must have its alternating browser names and pinned versions checked; a matching profile string alone does not prove the seat composition. | technique | `native_online_probe.py` `validate_cell` checks `browser_pair[index % len]`; the receipts show Chromium 156.0.8078.4 and Firefox 157.0 alternating. |
| 5 | The historical matrix table is frozen through run 46774423880. New receipts belong in profile sections and the remaining-acceptance list; changing a historical row would claim a receipt this run does not contain. | rule | The table header and the new [mixed section](../../docs/native-browser-matrix.md#four-seat-chromiumfirefox-replacement-and-overlap). |
| 6 | The four seat pages, the local STUN fixture and the pinned server fit the 70-minute job; each dispatch finished in under ten minutes. A branch dispatch is a practical candidate-bound qualification, not only a Nightly step. | fact | `run_duration_ms` 524000 (8:44) and 581000 (9:41); both jobs and the room step `success`. |
| 7 | The four-seat silent room sampled its restored route in a second read after the wait that accepted the room. A new direct-silence watch could re-arm relay between the accepted wait and the sample, so the verifier rejected a route the accepted snapshot never had. | technique | Grouped candidate c96d43f7 failed `SignalFish relay and Chromium WebRTC 4.3 online` with `after slot 2: relay_peers=[1] expected=[]`; the same job passed in c8da1eb4 and in main's merge group 48959262410. Candidate a42ab4d2 failed the job earlier with a before-sample warmup history, which is a separate timing failure. The accepting predicate now returns the route itself; the wait helper returns the page handle and the witness reads it once. The test runs the predicate, changes the later live route and asserts the accepted route is returned. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Record the four Chromium/Firefox cells with archive, addon and frame counts. | `docs/native-browser-matrix.md` | ZIP digest checks and receipt audit. |
| 2 | Extend the replay snippet and the knowledge row with the archived replacement-record checks and mixed composition. | `docs/native-browser-matrix.md`, `.llm/knowledge/harness-tooling.md` | Ten mutation controls fail for their named reasons; clean replays pass. |
| 3 | Replace the stale remaining-acceptance sentence with the remaining Chromium/WebKit and Firefox/WebKit gaps. | `docs/native-browser-matrix.md` | `make lint-source`; `make lint-llm`. |
| 4 | Return the restored route from the accepting predicate and test it against a later live change. | `scripts/reference/browser/online_mesh_suspension.cjs`, `online_mesh_suspension.test.cjs` | The predicate test fails on a later live route and passes now; the hosted room remains the qualifier. |

## Prune Ledger

- Fixed at source: the claim that every mixed profile still has a
  replacement or overlap gap. Chromium/Firefox no longer does.
- Fixed at source: the audit snippet checked only route and old-channel
  closure at the pre-Offer sample, not the replacement records or the
  Leave and close-error outcomes.
- Added: one knowledge-row sentence and one matrix section. No new script
  is committed.
- Verify-on-touch: `make lint-source` (766 files, 0 violations) and
  `make lint-llm` (index, stubs and instructions valid).

## Review

- The archive audit is the independent review of the four receipts. The
  replay compares original input rows and canonical snapshots at every
  confirmed frame, not only the final state.
- A fresh-context adversarial review of the first candidate found that the
  committed replay snippet still accepted a missing Leave, an open old
  connection, a non-reciprocal pair and a final relay route. The fix round
  added those checks to the committed snippet and expanded the controls to
  ten. A focused re-review of the new diff found no new correctness issue.
- The mutation controls are the negative controls for the new checks. Each
  fails for the named defect.
- The matrix section reports the observed frame counts and the two overlap
  attempts; it does not claim a new candidate release.

## Outcome

- State: `findings-acted`
- Follow-ups: Chromium/WebKit and Firefox/WebKit overlap cells remain open
  under #75; the same-candidate release matrix remains under #39.
