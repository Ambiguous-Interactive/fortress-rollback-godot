# Retrospective for exported room failures

The session started at `bd055704`. Gate 46333677479 and
Devcontainer Verify 46333677449 succeeded on that head. GitHub returned
an empty open pull request list.

| Finding | Evidence | Action |
| --- | --- | --- |
| Gameplay can finish while browser shutdown fails. | The held Firefox run on the baseline stopped at `absolute native browser 1 close deadline`. Its failure receipt contained zero completed room observations. | Retain the verified history and Leaves with the failed process result. Keep NetLog conditional on Chromium shutdown and retain renderer cutoffs. |
| An output filename shared across invocations can associate a room with another export. | The first review traced an interleaving between startup deletion and an older writer's close failure. The focused re-review traced both orders through atomic publication. | Stage the intermediate room and final receipt under the invocation's private export parent. |
| A hardlink can invalidate evidence run elsewhere in the checkout. | The first 4.7.2 control printed `relay:8 passed` before the source recheck rejected Chromium's changed metadata. A parallel worktree had hardlinked that executable. | Verify stable inputs and copy or extract tools privately. [Infrastructure evidence](../skills/testing/references/infrastructure.md) records both staging and cache rules. |
| A post-departure audit can miss state that changed only while the replacement was connected. | The original replacement controller closed the fourth context before asking the original viewer and seat to check playback and confirmation. | Wait for their audit acknowledgments and observe the replacement socket open before releasing teardown. |
| The application can attempt completion before its HTTP response or a controller request event. | A control issues an invalid completion payload and leaves its response unresolved while asserting the attempt count. | Count the call synchronously in the browser bridge. Read the final count after the owned sockets drain. |
| A browser condition can cross the Web bridge as a number. | The first Godot 4.3 late-event runs recorded `"socket_live_at_rejection":1`. The strict validator rejected that type. | Convert to a Boolean at the receipt field. Record the [runtime fact](../knowledge/gdscript-runtime.md). |
| Combined controls need each control to observe its boundary. | A delayed ACCEPT paired with a late SDK rejection bypassed the wrapper's ordering check. The new controls reject missing holds and verdicts published before acknowledgment. | Audit the ordered response and frame boundary on both final verdicts. Read the completion-attempt count before waiting for socket drain. |
| Cold export startup can consume a survivor's SDK deadline. | The first merge group timed out in the Godot 4.3 viewer-replacement cell. A 16-second delay in the fourth scene reproduced the same survivor deadline on the old controller. | Boot the fourth scene first. Release its SDK join only after the departing original socket closes. |

The [native qualification guide](../../docs/native-backend-migration.md)
now documents the close hold, the failed receipt and the shutdown boundary
for Chromium TLS. It replaces the earlier implicit treatment of every
room failure as a gameplay or wire failure.

Outcome is `findings-acted`.
