# Retrospective: 2026-12-12 mixed-browser replacement

## Work Under Review

- Scope: issue #75 and the native browser matrix. The slice adds the
  Chromium/Firefox four-seat `mesh-recovery:4` and
  `mesh-recovery-overlap:4` receipts on both Godot pins, the replay checks
  for the archived replacement records, and the updated remaining-acceptance
  list. Files: `docs/native-browser-matrix.md`,
  `.llm/knowledge/harness-tooling.md`, this artifact.
- Trigger: external-knowledge and qualification work: four hosted browser
  rooms, an archive audit, and mutation controls.
- Evidence base: runs 48995578797 and 48995593347 at
  `faf41f60fd5f944cf3db0175b60d8d7c8b93f610`; four ZIP digest checks;
  `assertRecoveredRoom` and `compareHistory` replays at 103, 90, 220 and 210
  confirmed frames; six named mutation controls; `make lint-source` and
  `make lint-llm`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The Chromium/Firefox four-seat replacement and overlap cells were the last unqualified four-seat replacement cells in the published matrix. Both room shapes pass on both pins with the current fallback budgets. | fact | Runs 48995578797 and 48995593347; receipts 16625374228, 16626615150, 16625474442 and 16626630132. |
| 2 | `assertRecoveredRoom` verifies room stability and healthy-channel progress, but it does not re-check the recorded replacement records. A replay that calls only it accepts a reused ICE credential, an open old connection or a relay route left active. | technique | `scripts/reference/browser/native_recovery.cjs` `assertRecoveredRoom`; the first audit passed the `credential`, `closed-channel` and `force-relay` mutations. |
| 3 | Replay checks must assert the archived facts themselves: fresh local and remote ICE credentials, positive direct input both ways, a retired old connection, the expected pair list and an empty restored relay list. | technique | After adding those checks, the mutations fail with `replacement uses a fresh local ICE credential`, `old physical channel and connection retire`, `final room is fully direct` and `expected replacement pairs`. |
| 4 | A mixed-profile receipt must have its alternating browser names and pinned versions checked; a matching profile string alone does not prove the seat composition. | technique | `native_online_probe.py` `validate_cell` checks `browser_pair[index % len]`; the receipts show Chromium 156.0.8078.4 and Firefox 157.0 alternating. |
| 5 | The historical matrix table is frozen through run 46774423880. New receipts belong in profile sections and the remaining-acceptance list; changing a historical row would claim a receipt this run does not contain. | rule | The table header and the new [mixed section](../../docs/native-browser-matrix.md#four-seat-chromiumfirefox-replacement-and-overlap). |
| 6 | The four seat pages, the local STUN fixture and the pinned server fit the 70-minute job; each dispatch finished in about ten minutes. A branch dispatch is a practical candidate-bound qualification, not only a Nightly step. | fact | Run durations 10:02 and 10:13; both jobs and the room step `success`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Record the four Chromium/Firefox cells with archive, addon and frame counts. | `docs/native-browser-matrix.md` | ZIP digest checks and receipt audit. |
| 2 | Extend the replay snippet and the knowledge row with the archived replacement-record checks and mixed composition. | `docs/native-browser-matrix.md`, `.llm/knowledge/harness-tooling.md` | Six mutation controls fail for their named reasons; clean replays pass. |
| 3 | Replace the stale remaining-acceptance sentence with the remaining Chromium/WebKit and Firefox/WebKit gaps. | `docs/native-browser-matrix.md` | `make lint-source`; `make lint-llm`. |

## Prune Ledger

- Fixed at source: the claim that every mixed profile still has a
  replacement or overlap gap. Chromium/Firefox no longer does.
- Fixed at source: the audit snippet checked only route and old-channel
  closure at the pre-Offer sample, not the replacement records.
- Added: one knowledge-row sentence and one matrix section. No new script
  is committed.
- Verify-on-touch: `make lint-source` (766 files, 0 violations) and
  `make lint-llm` (index, stubs and instructions valid).

## Review

- The archive audit is the independent review of the four receipts. The
  replay compares original input rows and canonical snapshots at every
  confirmed frame, not only the final state.
- The mutation controls are the negative controls for the new checks. Each
  fails for the named defect.
- The matrix section reports the observed frame counts and the two overlap
  attempts; it does not claim a new candidate release.

## Outcome

- State: `findings-acted`
- Follow-ups: Chromium/WebKit and Firefox/WebKit overlap cells remain open
  under #75; the same-candidate release matrix remains under #39.
