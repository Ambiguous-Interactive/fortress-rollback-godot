# Native browser matrix inventory

## Work under review

Launch queue pilot session 3 selected #670 after main Gate run `47445723864`
passed at `fe1e3367`. There were no open PRs, critical issues or GitHub
blocked-by entries for the task. The
[receipt inventory](../../docs/native-browser-matrix.md) records 102 of 120
historical stock cells. Twenty use the current Fortress pin.

## Findings and actions

| Finding | Evidence | Action |
| --- | --- | --- |
| Workflow-level state can misclassify a room on one engine pin. | The audit read 55 receipts in 47 GitHub-digest-verified ZIPs. In run `45251673430`, the 4.3 archive `14856818512` carries a complete passing Firefox receipt. The 4.7.2 archive contains isolated passing cell logs and no final package-bound receipt. | Match the exact archive and receipt to the engine pin. Preserve the isolated logs as diagnostic evidence. |
| Traced relay and stock relay evidence have different execution inputs. | At the same checkout, artifact `15338062370` labels `relay:8` but reports `passed: false` with zero completed results. The passing traced rerun uses an instrumented server and receive hooks. Its upload omits the trace request marker. | Audit the actual room results and record traced receipts separately. Capture the procedure in [harness tooling facts](../knowledge/harness-tooling.md). |

| A receipt can agree with its own incomplete expectations. | A cold review passed an empty result through the draft audit. The revised audit uses a separately supplied checkout, exact engine, profile and room list. The genuine failed artifact passes the ZIP and addon checks and the room check exits 4. | Compare actual results to the selected cells and check field types before crediting them. |

## Prune ledger

The launch contract and plan now point to the executed inventory in place
of the open investigation. The existing witness documentation keeps the
commands and behavior contract.

## Outcome

Findings acted on. #39 owns the candidate matrix and the next Firefox
direct and forced-relay slice. #38 and #75 retain the lifecycle gates.
