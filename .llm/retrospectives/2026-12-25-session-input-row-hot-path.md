# Retrospective: 2026-12-25 session input-row hot path

## Work Under Review

- Scope: measured steady, rollback, driver and codec profiling for #43; session input-row and driver hot-path optimization; product scorecard refresh; ownership-boundary fixes after adversarial review.
- Trigger: large runtime change (> 300 changed lines before review trims; 9 files with tests and docs) and measured performance capability.
- Evidence base: `progress/session-811-hot-path.md`, baseline/candidate benchmark runs on Godot 4.3 and 4.7.2, `make gate`, determinism/integration suites, adversarial review and delta re-review.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | In this GDScript runtime, per-frame cost was dominated by small script-object allocations and repeated queue/array scans, not sample-byte copies: `Queue.Result.new` measured 0.58 us, `Types.Result.new` 0.47 us, `FrameInputs.read` 0.82 us, and `session.status()` 2.17 us in the profile. Eliminating intermediate owned results and driver status snapshots produced 9–24% lower steady/rollback p50 and 20–31% lower driver p50 with unchanged checksums. | technique / fact | `docs/experiments/session-hot-path-performance.md#session-input-row-and-driver-overhead`; `progress/session-811-measure/*`; both-pin benchmark receipts |
| 2 | Sharing immutable-looking queue or snapshot slot `PackedByteArray` storage through an internal view violates the ownership contract because GDScript underscore members remain reachable from callbacks; the fresh-context adversary found this in `FrameInputs._from_owned` and `Reader._adopt_owned`. Internal hot paths must copy once at the user-visible row/view boundary even when the source is library-owned. | rule | Adversarial review of `289e5840` findings 1, 2, 4; fixed in `014c0210` with regression assertions in `tests/unit/test_frame_inputs.gd`, `tests/unit/test_session.gd`, `tests/unit/test_snapshot_history.gd`; delta re-review accepted |
| 3 | Caching validation of a mutable script-side status row is not equivalent to revalidating it; direct tests and hostile internal mutation can invalidate the cache. Keep validation at the check or make the storage impossible to mutate; here reverting the cache retained most of the measured gain. | technique | Adversarial finding 3; `session_types.gd:211-215`; `test_frame_inputs.gd` status-mutation control; opt2 measurements |
| 4 | Shared-host benchmark noise around 30% made a single before/after run unreliable; three pinned-core process medians of 15 samples separated real gains from noise and kept codec/snapshot non-changes visible. | technique | Baseline and candidate logs under `progress/session-811-measure/`; `taskset -c 4`; median-of-3 tables |
| 5 | `make gate` on 4.7.2 selected 145 of 150 unit suites for core changes and caught target tests immediately when a local-slot bitmask polarity replacement inverted validation; targeted suites first shortened the debug loop. | procedure reinforcement | `progress/session-811-measure/gate2.log`; targeted six-suite run before full gate |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Recorded the allocation/scans-over-copies finding and its measured evidence. | `.llm/knowledge/gdscript-runtime.md` | `make lint-llm`, `make test-llm` |
| 2 | Recorded the ownership-boundary and validation-cache lessons in the session retrospective and pinned them with regression assertions. | `.llm/retrospectives/2026-12-25-session-input-row-hot-path.md`, `tests/unit/test_frame_inputs.gd`, `tests/unit/test_session.gd`, `tests/unit/test_snapshot_history.gd` | `make gate`, delta adversarial re-review |
| 3 | Refreshed both-pin product scorecard numbers and onboarding durations; updated the regression budget lower bound after the optimization. | `docs/user-journeys.md`, `docs/experiments/session-hot-path-performance.md` | `make product-scorecard GODOT=<4.3>` and `GODOT=<4.7.2>`, `make check-journeys` |

## Prune Ledger

- Retired: stale 8-player steady-frame budget lower bound (68 us) replaced with the measured 61–80 us range; old published scorecard numbers refreshed with executed both-pin evidence.
- Fixed at source: ownership copies retained at public view boundaries; no cached mutable status validation; no long-lived queue scratch storage.
- Kept: `determinism` skill's packed-array aliasing rule remains the canonical ownership rule; no duplicate skill was added.
- Verify on touch: `make lint-source`, `make lint-gd`, `make compile-gd`, `make lint-llm`, `make test-llm`, `make check-journeys`, `make product-scorecard`, `make gate`, determinism and integration categories.

## Outcome

- State: findings-acted
- Follow-ups: #43 retains residual allocation-count, long-running memory-control and broader browser performance evidence; codec decode allocation profiling is the next measured candidate recorded there.
