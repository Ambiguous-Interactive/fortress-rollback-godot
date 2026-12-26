# Retrospective: 2026-12-26 native offline sync-test example

## Work Under Review

- Scope: opt-in native sync-test backend in `examples/offline/offline.gd`; `FortressNativeDriver.sync_test_available()` capability check; clean-project native qualification script and `platform_test.py` wiring; docs, changelog and unit control coverage.
- Trigger: user-facing example behavior change across runtime, qualification and documentation files (12 files, 256 added lines).
- Evidence base: `progress/session-814-native-qualification-{4.3,4.7.2}.json`, `progress/session-814-native-old-fallback.log`, `progress/session-814-onboarding-{4.3,4.7.2}.json`, `progress/session-814-native-offline-example.md`, `make gate`, focused suites and both-pin onboarding smoke.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The offline example constructed only a GDScript `Session`, so a developer with the optional native archive could not try upstream sync-test from the shipped local example. Adding an explicit Backend control keeps GDScript as the default, uses four-byte native rows with check distance two, and restores simulation, presentation and positions on restart. | feature | `examples/offline/offline.gd`; `scripts/qualify_native_offline.gd`; native qualification 64 frames, 61 rollbacks, depth 2, 122 resimulated frames, 8 pulses and identical canonical state on Godot 4.3 and 4.7.2 |
| 2 | `Driver.Native.available()` only checks the installed wire profile; the older `d124c890` addon has a supported profile but lacks the sync-test mismatch entry point. The new `sync_test_available()` checks the profile and all three sync-test methods, so the offline control stays hidden and disabled on that addon and the match stays GDScript. | rule | `addons/fortress_rollback/core/native_driver.gd::sync_test_available`; old-addon clean project: `Native offline fallback: backend=GDScript frames=1 control=hidden` |
| 3 | Offline busy checks previously read only `_session._mutation_code()`. Native sync-test has no GDScript session and exposes callback ownership through `_driver._is_stepping`, so a shared `_is_busy()` helper is required to reject Backend/Pause/Step/Restart during callbacks. | rule | `examples/offline/offline.gd::_is_busy`; native qualification `GDScript control frames=1` and `pass` |
| 4 | Backend switching must retire the prior lifetime in both directions. `_restart()` configures the candidate first, then terminates the old driver and session; `_exit_tree()` retires the active pair. The qualification asserts both the old GDScript session and the native driver reach `TERMINATED`, including on scene exit. | invariant | `examples/offline/offline.gd::_restart`, `_exit_tree`; `scripts/qualify_native_offline.gd` native/GDScript control lines; `tests/unit/test_example_scene_exit.gd` |
| 5 | The native platform qualification already installs a prebuilt addon into a clean project and checks 9 driver layouts, 12 sync controls and 6 P2P cases. Wiring `scripts/qualify_native_offline.gd` into `qualify_driver()` makes the shipped offline scene part of that same clean-project gate on both pins without changing existing evidence. Each of the 64 native steps is compared against independent four-byte and one-byte reference simulations and pulse ledgers, not only the final boundary. | coverage | `experiments/gdextension/platform_test.py::qualify_driver`; qualification receipts for 4.3 and 4.7.2 |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add opt-in native backend toggle, four-byte button sample encoding, shared busy check and retirement on switch/exit; keep GDScript default and hide unavailable control. | `examples/offline/offline.gd` | focused offline suites on both pins; onboarding smoke; native qualification |
| 2 | Expose compatible sync-test availability and reuse the method check in `configure()`. | `addons/fortress_rollback/core/native_driver.gd` | old-addon fallback check; native qualification sync controls |
| 3 | Add the clean-project native offline qualification and registered ownership case. | `scripts/qualify_native_offline.gd`, `experiments/gdextension/platform_test.py`, `tests/unit/test_offline_scene_controls.gd`, `scripts/reference/ownership_probes.py` | `make gate`; qualification receipts both pins |
| 4 | Document the option, its compatibility fallback and acceptance evidence; update journey evidence paths and changelog. | `docs/offline-example.md`, `docs/native-backend-migration.md`, `docs/user-journeys.md`, `experiments/gdextension/README.md`, `CHANGELOG.md` | `make lint-source` (782/0), `make check-journeys` |

## Review

- Self-review: conditional `B` help text was fixed so projects without a native addon do not see an unavailable shortcut. Backend capability is checked before showing the control. Backend switches configure before terminating the prior match.
- Fresh adversarial review of the feature diff reported no actionable findings.
- Fresh-context re-review of the follow-up delta (`f3041dfc..e66e07ac`) reported no actionable findings; the help text and test assertion match backend availability.
- CodeRabbit review `6511909999` on head `79b67799` had two valid inline findings: compare canonical state after every completed frame, and correct the cross-width comparison claim. Qualification now advances independent four-byte and one-byte references and compares canonical bytes and pulse counts after every native step, and `docs/offline-example.md` describes that exact check. Marked as addressed in the follow-up commit.

## Prune Ledger

- Kept: GDScript remains the default offline backend; native requires explicit opt-in so the launch contract's opt-in rule is preserved.
- Fixed at source: old addon detection now uses explicit sync-test method availability instead of assuming profile support.
- Kept: qualification evidence paths in `docs/user-journeys.md` point at the executable script that produced the receipts.
- Verify on touch: `scripts/qualify_native_offline.gd` on both pinned editors with a compatible native archive, old-addon fallback, `make onboarding-smoke` both pins, `make gate`.

## Outcome

- State: findings-acted
- Follow-ups: #444 continues to own full native launch/default switch and hosted/package matrix; #44 owns the release queue. No new issue is needed for this scoped slice.
