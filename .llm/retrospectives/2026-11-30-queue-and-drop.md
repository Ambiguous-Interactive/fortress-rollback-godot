# Retrospective for queue and drop qualification

The session started on `8d67eca5` with successful Gate and Devcontainer Verify
runs and no open PRs.

| Finding | Evidence | Action |
| --- | --- | --- |
| A hold on simulation can coexist with newly exposed confirmation. | Deleting the drop ceiling let a real surviving input move confirmation from 4 to 6 on both editors while the certificate was pending. | Read public confirmation and the exported row before and after the same original packet. Release the real certificate as the paired control. |
| A passing queue read can hide a neutral prediction after pruning. | The archived case expects byte `01` at frame 6. Both editors reported predicted byte `00` when the production prediction base was replaced with neutral. | Keep the minimized source case first and vary retained counts, byte values and ring position behind it. |
| A scratch copy lacks the Git index used to build a source receipt. | The native runner reported an empty source inventory from a plain scratch copy. The same test ran from a detached worktree. | Document the Git worktree path for source-bound runs in [workspace hygiene](../skills/workspace-hygiene/SKILL.md). |
| The scratch helper copied ignored local environment configuration. | The synthetic fixture failed the omission check for both configured names. | Exclude both names in the helper while retaining their example files. |

The paired drop controls and replayable command are in the
[peer lifecycle guide](../../docs/peer-lifecycle.md#the-coordinated-drop).
The [queue contract](../../docs/input-queue.md#pinned-repeat-last-regression)
records the minimized source input, archive and coverage identity.
The scratch guide now distinguishes two isolation paths. This replaces its
single recommendation for all isolated runs.

Outcome is `findings-acted`.
