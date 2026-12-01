# Retrospective for lifecycle boundaries

Main Gate 46593120261 passed at `b9b459a4`. There were no open PRs.

| Finding | Evidence | Action |
| --- | --- | --- |
| A driver with an attached, unconfigured session exercises a different path from an empty driver. | The preconfiguration test failed seven assertions in each in-process repeat on both Godot pins. It observed confirmation at frame zero and four completion signals before any request could complete. | The regression now crosses successful configuration on the same objects and verifies the first confirmed frame and the real stop reason. |
| Inspecting retained snapshots can miss a broken LOAD path. | The first review found that frames seven and eight were inspected after wrap but never loaded. A separate one-slot test never read its first published frame. The reviewed tests load the entire retained range and reject the aliased-slot and missing-publication controls. | Record the complete retained LOAD check in the [rollback skill](../skills/rollback-fundamentals/SKILL.md#implemented-local-engine). Keep archived packet fixture ownership with the pinned Rust tests. |
| Final authority can hide an incorrect intermediate revision. | The first browser review showed that a duplicate increment and an omitted intermediate increment can cancel out. The original authority and final authority have equal generation and roles in the round trip. | Observe every applied revision and role, capture the physical replacement channels, and exercise both the queued packet and the retired handler. Consolidate this with the existing guidance in the [browser integration reference](../skills/testing/references/browser-integration.md). |
| One wall clock can include multiple overlapping activities. | The spectator review found that a viewer can finish draining its socket before the seated peers report, and that the mixed-disabled control has no room phase samples. | Retain the socket observations separately from additive phases and render unmeasured values as absent. The [qualification timings](../../docs/reference/jobs.md#browser-phase-receipts) document the phase boundaries. |

Outcome is `findings-acted`.
