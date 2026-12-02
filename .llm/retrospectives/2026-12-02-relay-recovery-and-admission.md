# Retrospective for relay pressure, recovery and admission

Main began at `d8907d82` with no open PRs. Grouped Gate 46944786857 passed.
The x64 push job selected OpenCode 2.4.3 on npm 11.20.0 and logged
`CLI installation command timed out during native archive for @opencode/cli-linux-x64@2.4.3`
at 121.1 seconds. The unchanged second attempt passed on the same main SHA.
[Natural timeout](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46946043468/attempts/1) ·
[Unchanged retry](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46946043468/attempts/2)

This natural failure supplies the pending phase receipt for #249. It occurred
during archive acquisition, before npm entered wrapper installation. The
specific request that stalled and the cause of older hangs remain unknown.
The loopback probe independently reproduced a stalled archive response and
showed that npm could recover under the existing installer deadlines.

| Finding | Evidence | Action |
| --- | --- | --- |
| An eight-player relay-only room can overrun stock WebSocket receive storage during a real TCP backlog release. | The selected receiver reported 365 payload drops on Godot 4.3 and 320 on 4.7.2. After the receive reservation was raised, all six 2/4/8-player held and healthy cells passed on each pin. Both wide rooms proved original reciprocal relay traffic on healthy seats before release. | Bind the browser example and live witness to the same bounded socket factory. Keep the Web send ceiling and application poll limits. [Physical relay witness](../../docs/oracle-replay.md#physical-relay-socket-pressure) |
| npm's default request timeout can outlive the command that owns it. | A controlled archive timeout made one request and exited 1 in 34.17 seconds on npm 11.20.0. The repair retrieved the same archive on its second request and installed 2.4.3 in 27.33 seconds. | Preserve the outer bounds and give each fetch a smaller deadline plus bounded backoff. Record the mechanism in [devcontainer tooling](../knowledge/devcontainer-tooling.md#native-cli-publication). |
| A drop changes disconnected status even if the frozen bytes match. | The old zero-window cut succeeded, then failed on a rollback it could never perform. A raw queue also froze an obsolete physical slot after the logical discard floor moved. | Check the first affected frame before mutating the queue and use retained reads for uncertified cuts. Replace generic drop wording with the concrete gate in [rollback fundamentals](../skills/rollback-fundamentals/SKILL.md#implemented-local-engine). |
| Cancelling a request must keep the owning request's metadata and complete the started step. | Both pins lost the active SAVE, LOAD or ADVANCE metadata. A manual peer close also left an empty completion transcript. The repaired public tests verify expired views and guarded completion. | Read the internal request plan before clearing it. Extend the existing cancellation guidance in [rollback fundamentals](../skills/rollback-fundamentals/SKILL.md#implemented-local-engine). |
| Admission can decide from history metadata. | Before and after, the benchmark restored the exact 1 MiB snapshot and produced identical encoded 16,000-row replay digests per editor. Capture admission medians fell from 14 to 4 µs on 4.3 and from 12 to 4 µs on 4.7.2. | Use frame existence and finalized-prefix metadata before callbacks. Keep full data checks in the [benchmark](../../docs/experiments/session-hot-path-performance.md#admission-with-retained-snapshots-and-recordings). |
| A working editor import can hide an incomplete package inventory. | After the factory moved into the addon, the existing archive builder and native installation tests rejected it as an unsupported addon file. All four tests passed once the factory appeared in the production inventory. | Add the file to the required package inventory and name the affected control in [infrastructure checks](../skills/testing/references/infrastructure.md). |

The [plan](../../PLAN.md#open-work) now points to the physical reconnect
case. The broader release and parity prerequisites remain open in their
owning issues.

Outcome is `findings-acted`.
