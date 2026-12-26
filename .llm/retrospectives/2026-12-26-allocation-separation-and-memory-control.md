# Retrospective: 2026-12-26 allocation separation and memory control

## Work Under Review

- Scope: #43 residual allocation separation, path-specific memory claims and long-run memory control; built-in session/driver/peer wrapper allocation reductions; refreshed both-pin performance scorecard; `scripts/benchmark_session_memory.gd` path and long-run probes.
- Trigger: large change (>300 changed lines across 11 files) and a measured performance/evidence capability.
- Evidence base: `progress/session-813-*` receipts, both-pin `make product-scorecard`, `scripts/benchmark_session_memory.gd` default and `--all-profiles` runs, `make gate`, targeted suites on both pins, and positive/negative controls.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | `Types.Result.new` and queue `Result.new` cost about 0.43 and 0.55 us per call; a built-in `submit_local_input()` call measured 1,555 ns versus 991 ns for its code-only core, so internal code-only helpers remove wrapper allocations without changing public result ownership. | technique | `progress/session-813-micro3.gd`, `progress/session-813-micro4.gd`; `addons/fortress_rollback/core/session.gd` code-only poll/submit/receive helpers; `addons/fortress_rollback/core/driver.gd` and `peer_session.gd` built-in dispatch |
| 2 | Fast paths that bypass a public virtual method must stay gated on the exact built-in script (`get_script() == Session`) and the dispatch test must exercise a subclass override on both paths; `Driver.step` now dispatches public `poll`/`submit_local_input` on custom sessions. | rule | `tests/unit/test_driver.gd::DispatchCountingSession`; `make gate` passed 144 unit suites on 4.7.2; targeted suite passed on 4.3 |
| 3 | Live allocation separation cannot use cumulative counters in this Godot runtime; `OS.get_static_memory_usage()` and `Performance.get_monitor(Performance.OBJECT_COUNT)` at frame and callback boundaries separate process baseline, retained library storage, library live objects and client callback objects, while a 1 MiB buffer and 256-object control prove both counters detect growth and release. Reuse callbacks had zero client objects on both pins; owned `FrameInputs.read()` added one object per player and 2,168–9,512 bytes. | fact | `scripts/benchmark_session_memory.gd`; `docs/experiments/session-hot-path-performance.md#allocation-separation-and-long-run-memory-control`; controls and negative controls in `progress/session-813-*` |
| 4 | A long-run workload must exercise wrap, rollback and real backpressure together: withholding remote delivery for twelve attempts every 256 frames produced 155 `PREDICTION_STALL` results and 1,024 rollbacks across 64 queue wraps over 8,192 frames; all 12 runs kept first/last live bytes and objects equal with identical checksums on both pins. | technique | `scripts/benchmark_session_memory.gd::_long_run`; checksums `7234891169802284745` / `7108489827279775362` / `7812114716214249382`; `progress/session-813-memory-final-*` |
| 5 | The old `read_into` documentation described interpreted GDScript byte copying after the reader moved to native slice appends; the stale sentence is fixed to match the supported API. | fact | `docs/integration.md` reusable path paragraph; `addons/fortress_rollback/core/snapshot_reader.gd::read_into` uses `append_array(_slice(...))` |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Removed built-in transient result/request wrapper allocations while keeping public owned results, snapshot view lifetimes and custom Session overrides. | `addons/fortress_rollback/core/session.gd`, `driver.gd`, `peer_session.gd`, `snapshot_history.gd`, `tests/unit/test_driver.gd` | targeted suites on both pins; `make gate` |
| 2 | Added allocation-separation probes, positive controls, long-run backpressure/rollback/wrap assertions and published both-pin numbers. | `scripts/benchmark_session_memory.gd`, `docs/experiments/session-hot-path-performance.md`, `docs/user-journeys.md`, `docs/session.md`, `CHANGELOG.md` | `make product-scorecard` on both pins; memory script default/`--all-profiles` on both pins; negative controls exit 1 |
| 3 | Recorded the live-counter measurement method and limits as a reusable runtime fact. | `.llm/knowledge/gdscript-runtime.md` | `make lint-llm`, `make test-llm` |
| 4 | Fixed the stale reusable snapshot copy statement. | `docs/integration.md` | `make lint-source`, `make check-journeys` |

## Adversarial review round 1 and fix round

- The confirmed-prefix mutation anchor moved with the direct `FrameInputs` builder; `p2p_mutation_controls.py` now mutates `inputs._bytes`/`inputs._statuses`, and `p2p_launch.py --offline --case mesh_2_delays_2_0_raise` passed the exact `submitted confirmed prefix frame 0 slot 0` control.
- Long-run checks now require exact 8,347 steps, 155 prediction stalls, 1,024 rollbacks and seven-frame maximum rollback depth, in addition to frame count and checksums.
- `AllocationMeter` has an in-band library/client 256-object control and `SAVE`/`LOAD` measure the whole callback while nested writer/reader calls are classified as library work.
- Retained memory excludes the benchmark's own `AllocationMeter`, lowering the published retained counts by one object and the meter's bytes.
- Delta re-review found the nested library classification needed its own positive control; `_allocation_control` now drives `library_begin`/`library_end` around 256 library objects plus 8 client objects and requires 256/8 objects with positive bytes, failing closed when the meter classification is broken.

## Prune Ledger

- Retired: the stale `docs/integration.md` claim that `read_into` loops in GDScript; replaced with the native buffer-copy behavior.
- Fixed at source: built-in fast paths own their private copies and only bypass public wrappers for the exact built-in `Session`; long-run absolute byte claims are separated from the deterministic first/last equality check because process baselines vary between launches.
- Kept: `docs/experiments/session-hot-path-performance.md` remains the canonical home for measurement numbers and limits; `docs/session.md` links to it instead of duplicating tables.
- Verify on touch: `make product-scorecard GODOT=...`, `scripts/benchmark_session_memory.gd` on both pins, `make gate`.

## Outcome

- State: findings-acted
- Follow-ups: none; #43 closed with this evidence and the #44 queue reconciled.
