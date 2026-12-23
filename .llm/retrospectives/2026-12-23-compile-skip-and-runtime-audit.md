# Retrospective: 2026-12-23 compile skip removal and runtime utility audit

## Work Under Review

- Scope: remove the Godot 4.3 `webrtc_physical.gd` compile skip (#769),
  fix the `DeterministicRng.next_unit_float()` range bug found by the audit,
  add three targeted cases, and record nine B2 audit scopes across eight
  pinned runtime utility source families (#13).
- Trigger: large change and incident/flake resolution; coordinator session
  addressing #13, #769 and #44.
- Delivery: PR #800, commits `b6621a81` (compile skip), `ed93b468`
  (RNG sample fix), `c75065af` (new cases) and `07c26a89` (audit ledger and
  inventory).

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Godot 4.3's signal-11 crash on `scripts/reference/browser/webrtc_physical.gd` happens only on the explicit `GDScript.reload()` pass; `ResourceLoader.load(..., CACHE_MODE_IGNORE)` compiles it cleanly and `can_instantiate()` reports the verdict. | fact | Old load-then-reload template: 1/10 complete, 8/10 signal-11 crashes; load-only template: 20/20 complete, 0 crashes. Both templates matched on failed and error sets across 295 main and 39 probe scripts on Godot 4.3 and 4.7.2. |
| 2 | The compile sweep could silently pass a skipped path because `COMPILE-DONE` was checked only against the failed list; the fresh-context review found this hole. | harness defect (fixed) | Adversarial advisory 1; `scripts/gdscript_compile.py` now requires `COMPILE-LOADING` to equal the requested list, with an omitted-path negative control in `scripts/tests/test_gdscript_compile.py`. |
| 3 | `DeterministicRng.next_unit_float()` returned `[0, 2)` because it divided a 63-bit value by `2^62`; the pinned Rust `RandomValue for f64` contract is `[0, 1)`. | production-sample bug (fixed) | Red `rng` case: 133/393 assertions failed on Godot 4.7.2, first expected `0.50390625`, actual `1.0078125`. Green after upper-53-bit / `2^53`: 394 assertions, 0 failures on both pins. |
| 4 | The rng, wire fixture, socket receive, buffer, protocol state, compression, ready transcript and terminal epoch families lacked reviewed applicability decisions; the audit found no further addon production defect, but recorded one stricter fail-closed drop conflict policy and the absent terminal epoch table as intentional divergences. | audit | `docs/reference/parity-ledger.json` nine scopes; pending `fortress:src/**` decisions without scopes dropped 19 to 11. |
| 5 | The relay/direct option minima and coordinated-drop operation sequence formula were unpinned; a zero receive budget could be accepted and an off-by-one sequence formula would pass existing tests. | test gap (fixed) | New `buffer_limits` case 28 assertions and `operation_sequence_derivation` case 2,574 assertions per fresh run on both pins, 0 failures. |
| 6 | Running harness tests with `TMPDIR=.cache/scratch` changes the hostile-journal fixture's expected path/permission behavior; the default `/tmp` run passes. | environment fact | `make gate` with `TMPDIR=.cache/scratch` failed `test_native_cli_install.py`; default `make gate` passed 25/25 harness files and 150/150 unit suites. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Replace reload-based compile check with one load plus `can_instantiate()`, require the exact loaded path list, delete the 4.3 skip and parse-only special case. | `scripts/gdscript_compile.py`, `scripts/tests/test_gdscript_compile.py` | `make compile-gd` both pins 0 unexpected; 5 further 4.3 sweeps; broken-copy negative control; unit tests 6/6. |
| 2 | Fix the deterministic RNG sample and add the `rng` case plus ownership relocation. | `.llm/code-samples/deterministic_rng.gd`, `tests/determinism/test_integer_encoding.gd`, `scripts/reference/ownership_probes.py` | Red 393 / green 394 assertions, full determinism suite both pins, 30 ownership tests. |
| 3 | Add `buffer_limits` and `operation_sequence_derivation` cases, update ownership inventory. | `tests/unit/test_signalfish_relay.gd`, `tests/unit/test_peer_drop_identity.gd`, `scripts/reference/ownership_probes.py` | 28 and 2,574 assertions per fresh run, both pins. |
| 4 | Record nine scoped audit decisions across eight families and document the audit. | `docs/reference/parity-ledger.json`, `docs/reference/INVENTORY.md` | `inventory.py` 741 files/401 families; 52 focused runs 102,136 assertions 0 failures. |
| 5 | Replace the stale 4.3 crash/skip knowledge row with the load-plus-`can_instantiate()` fact and current evidence; record the workspace `TMPDIR` harness trap. | `.llm/knowledge/gdscript-formatter.md`, `.llm/knowledge/devcontainer-tooling.md` | `make lint-llm`, file length caps, `make gate` default-TMPDIR pass. |

## Prune Ledger

- Retired/updated: `.llm/knowledge/gdscript-formatter.md` row claiming both 4.3 sweeps skip the file and use `--check-only`; replaced with the current single-load check and verified evidence.
- Considered but left: historical `.llm/retrospectives/2026-12-15-deterministic-compile-skip.md` remains accurate for its session; no new skill needed because the compile fact lives in knowledge and the runbook is unchanged.
- Verify-on-touch: `make compile-gd`, `make gate`, `make test-reference`, `make test-oracle`, focused scope receipts.

## Outcome

- State: findings-acted
- Follow-ups: #13 remains open for the remaining 11 `fortress:src/**` families (including `sync.rs`, `proof_vec.rs`, `sessions/session_trait.rs`, `metrics.rs`, `telemetry.rs`, `network/chaos_socket.rs` and UDP socket adapters); no new standalone issue needed.
