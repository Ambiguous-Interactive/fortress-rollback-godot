# Native launch contract

## Work under review

Launch queue pilot session 1 selected #669 from #44. Main Gate
[47437099211](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47437099211)
passed, the open PR list was empty, and the issue's blocked-by list was empty.
The baseline migration guide had separate API and compatibility notes.
It lacked a single map from roadmap and package requirements to dispositions.

## Findings and actions

| Finding | Evidence | Action |
| --- | --- | --- |
| A package can contain more architectures than its executed witness covers. | The native exporter combines two macOS slices with `lipo`. `gh run view 46072793492 --json headSha,conclusion,jobs` reports `success` at `fc9d3f9eaf5ae6996023bd74612ae871e591209d`. The macOS jobs use Apple Silicon runners. | Record the distinction in [harness tooling facts](../knowledge/harness-tooling.md). The [contract](../../docs/native-launch-contract.md) names the Intel execution gate and target-specific reversal checks. |

## Prune ledger

The migration guide now links to the complete compatibility table.
The release policy and plan point to that same table. Existing API and
witness details stay in the migration guide.

## Outcome

Findings acted on. #671 and #670 retain their own acceptance gates.
