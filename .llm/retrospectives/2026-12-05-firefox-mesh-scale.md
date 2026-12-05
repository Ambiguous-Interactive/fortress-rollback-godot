# Firefox direct-room scale qualification

## Work under review

Main Gate run `47456279570` passed. The launch queue selected #678 for the
stock two- and eight-seat Firefox direct rooms on both Godot pins.
Hosted runs `47471581073` and `47471583465` completed successfully. The four
ZIP digests matched and each log replayed 40 confirmed frames with zero
close errors.

## Findings and actions

| Finding | Evidence | Action |
| --- | --- | --- |
| Gameplay agreement and teardown have different evidence. | The historical four-seat comparator passed 40 frames and rejected a changed first input row and a changed first canonical snapshot. The room log records a successful Leave per seat. The hosted room step checks every observed WebSocket and WebRTC channel closes. | Add the departure and hosted-step checks to the [archive audit](../../docs/native-browser-matrix.md#audit-a-room-archive) and update the existing [artifact fact](../knowledge/harness-tooling.md). |
| The original inventory and focused runs have different search scopes. | The original search ended at run `46774423880`. Both focused dispatches ran later. | Put the search cutoff on the historical table and keep the focused results with their checkout. |
| Harness link lint skips external URLs. | The OpenAI review on PR #679 found absolute issue links after `make lint-llm` passed. | Use plain issue numbers in this retrospective. |
| Browser identity needs an independent expected version. | The old audit accepted archive `15911948120` with an expected Firefox version of `0.0`. The repaired audit rejects that input and accepts `157.0` for the same ZIP. | Require exact peer versions in the archive audit. |

## Prune ledger

Replace the completed direct-room pointer with the remaining candidate
work. Preserve the historical table and its original counts.

## Outcome

Findings acted on. Forced relay and lifecycle qualification remain under
#39 and its linked tasks.
