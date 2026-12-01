# Retrospective for snapshot applicability

Main started at `603bd75f`. Gate 46582457820 and Devcontainer Verify 46582457784
passed. No PRs were open.

| Finding | Evidence | Action |
| --- | --- | --- |
| Preflight could mask a broken frame check during request lookup. | Bypassing the frame check only in `begin_load` exposed a LOAD for the reused slot in both Godot 4.3 processes. | Replace the slot after opening the expert batch. Check the failure kind and frame, callback absence, and unpublished advance. Record the technique in the [rollback skill](../skills/rollback-fundamentals/SKILL.md#implemented-local-engine). |
| Rust's snapshot modes and cell representation are distinct from LOAD admission. | Pinned tests passed 13 sparse matches, 28 cell matches, and both exact sync-layer cases. The native binding uses upstream shared cells and the default dense mode. | Scope the cadence and representation separately from exact LOAD rejection in the [inventory](../../docs/reference/INVENTORY.md#scoped-snapshot-and-sync-test-audit). Replace the blanket unresolved wording for these scopes. |
| A Rust test filter can exit successfully without running a test. | The initial missing-payload filter reported `0 passed; 0 failed`. The exact `sync_layer::sync_layer_tests` path reported `1 passed; 0 failed`. | Record the exact module path and require the executed count when verifying the pinned command. |
| Browser timing acceptance changed with the workflow layout. | The two historical warm qualifications passed 33 jobs each. Two current groups spent 4127s and 4176s on Chromium SignalFish jobs alone. | Record both measured layouts in [qualification timings](../../docs/reference/jobs.md#hosted-warm-cache-qualification). Remove the superseded issue pointer from the plan. |
| The first review found a stale issue pointer and an overbroad room budget claim. | All three rooms need 14 pages, while the two smaller rooms need six. An older ownership timing paragraph still linked #164 as open work. | Describe the six-page option and route open work to #148 in both timing sections. |

Outcome is `findings-acted`.
