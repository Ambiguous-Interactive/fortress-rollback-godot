# Retrospective for server-issued mesh promotion

[Main Gate 47171981936](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47171981936)
passed at `3ed75494`. GitHub returned zero open pull requests.

| Observation | Evidence and action |
| --- | --- |
| The SDK archive changed independently of the server. | The old Godot SDK decoded `SessionPromoted` as an unknown result on both engines. The SDK's promotion PR exposes the correlated result. Its archive check required an explicit manifest entry for the new script. |
| An older relay carrier can arrive after a fresh plan. | Promotion validation binds warm-up relay bytes to the sender's original input frontier at plan application. The control rejects relay input contained within that frontier. |
| Canonical samples can omit the repaired boundary. | The earlier validator accepted 625 comparisons from disjoint warm-up histories and 680 after deleting one seat's corrected frame. The witness now records the wrong pre-repair state and requires both seats' corrected bytes at that frame. |
| Internal driver acknowledgements crossed a public override boundary. | The custom-session parity control received zero acknowledgements where it expected two. Both pinned engines now pass that control. Instrumentation in a scratch copy counted 72 built-in public acknowledgements before the change and zero afterward. |
| A scalar failure path bypassed a nested override. | The spectator regressions lost one terminal event per failed callback. Keeping virtual failure dispatch preserves the event while the normal acknowledgement still returns a scalar. The GDScript skill now calls for checking nested overrides on failure. |
| A trusted direct carrier could coexist with relay-fed simulation. | The receipt accepted an earlier packet and a rewritten input prefix with 528 comparisons. The revised witness fences newer relay inputs at each receiver and requires shared canonical state past both effective fences. |
| Lint and review verification both own archive output. | A generated URL was 199 columns. The archive writer compacts an overlong report while ordinary drift output keeps its links. The exact verifier rebuilt the server report and all 243 decisions. |
| The SDK squash merge changes the archive identity. | The merged Git tree and all 33 exported addon files match the reviewed PR head. The [archive report](../../docs/reference/pin-reviews/sdk-d285d38407e7858172cc1f0e63b785c618af5ff9.json) binds the same six decisions to the merged revision and its digest. |
| Two launchers shared a cache entry for different SDK pins. | Both promotion and sync-test stopped at the same digest mismatch. The exact draft head passed promotion using the isolated checkout's verified cache. The [workspace hygiene skill](../skills/workspace-hygiene/SKILL.md) records how to keep the pin sets separate. |

The [networking skill](../skills/networking-transport/SKILL.md) records the
plan-application frontier and common correction requirement. The
[GDScript skill](../skills/gdscript-style/SKILL.md) adds an override check for a
private fast path. The [plan](../../PLAN.md) leaves in-place ICE restart,
suspension, expiry and sustained browser qualification open.

Outcome is `findings-acted`.
