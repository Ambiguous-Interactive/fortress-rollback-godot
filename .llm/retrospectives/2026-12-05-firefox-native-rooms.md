# Firefox native room qualification

## Work under review

Main Gate run `47451009175` passed. The launch queue selected the two
stock Firefox room shapes in [#39](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/39).
The original hosted attempt exposed a lobby error on Godot 4.7.2 forced
relay. Both direct rooms and the Godot 4.3 relay room passed.

## Findings and actions

| Finding | Evidence | Action |
| --- | --- | --- |
| Looking up an absent JavaScript interface can emit a fatal engine error. | In [the failed Web archive](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47451353634/artifacts/15901884221), Firefox stops in the lobby with `No interface 'fortressPhysical' registered.`. The local exported relay test reproduced it and passed 40 confirmed frames after the presence check. An actual Chromium diagnostic room collected all four observers and compared 53 frames. | Record the [bridge behavior](../knowledge/gdscript-runtime.md) and keep console errors fatal. |
| A package-bound receipt can preserve gameplay observations for an offline recheck. | The room log hashes match the receipt. Replaying the recorded histories rejects a changed first input row and a changed first canonical snapshot. | Document [room-log verification](../../docs/native-browser-matrix.md#audit-a-room-archive) and update the existing [artifact fact](../knowledge/harness-tooling.md). |
| A new Git commit during local reference tests can invalidate source capture. | The version-probe fixture returned `source_changed_during_capture` during the first `make test-reference`. | Freeze both the files and Git index during subsequent runs. The [testing skill](../skills/testing/SKILL.md) already records this rule. |

## Prune ledger

The browser matrix now records the first Firefox results. The earlier
instruction to run those two room shapes gives way to the remaining scales
and profiles. The gameplay test and evidence checks continue to serve both
stock and diagnostic runs.

## Outcome

Findings acted on. The full release matrix remains under #39. Lifecycle
qualification remains under #38 and #75.
