# Retrospective: 2026-12-16 handshake diagnostics

## Work Under Review

- Scope: issue #13 (B2), the raw handshake retry warning thresholds and
  trace recorder bounds after #772. Adds `warnings` and `trace_bounds` cases
  to `tests/unit/test_handshake.gd`, two reviewed intentional-divergence ledger
  scopes (`handshake-retry-warning-thresholds` under
  `src/network/protocol/mod.rs` and `handshake-trace-recorder-bounds` under
  `src/network/protocol/handshake_trace.rs`), matching
  `docs/reference/INVENTORY.md` sections, `docs/handshake.md` bounds and
  verification updates, `session-configuration.md` cross-links, the ownership
  declaration update, and one transport-tooling knowledge row.
- Trigger: the #44 queue named raw handshake retry warning thresholds and
  handshake trace recorder bounds as the next remaining B2 semantic scopes.
  This is a test/audit slice with no production change.
- Evidence base: twenty-seven production mutants in
  `progress/session-773-mutants.log`, both-pin focused runs at 155 assertions
  for `warnings` and 138 for `trace_bounds` per repeat, pinned source lines in
  `src/network/protocol/mod.rs`, `src/network/protocol/handshake_trace.rs` and
  `src/sessions/config.rs`, `make gate`, `make test-reference`, both-pin
  coverage at seed 1701, and PR delivery.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Pinned `send_sync_request` increments a saturating request count while the handshake has not failed and emits one-shot `report_violation!` warnings strictly after `sync_retry_warning_threshold` (default 10; presets 10/20/5) and when whole elapsed milliseconds from `synchronize` (floored microseconds) exceed `sync_duration_warning_ms` (default 3000; presets 2000/10000/1000), only when queuing a request; none change state, packets or events. | fact | Pinned `mod.rs` lines 2349-2386 and `config.rs` defaults/validation/tests; `warnings` crosses request 11 and polls at 7,999,999, 8,000,000, 8,000,001 and 8,001,000 us from a nonzero begin (only the last floors to 3001 ms) with only normal `send_request` records and packets. |
| 2 | The GDScript endpoint has no warning thresholds or violation observer, while its request counter saturates at `u32::MAX` and progress preserves the saturated total. | fact | `HandshakeTypes.Options`, `docs/reference/session-configuration.md`; `warnings` pins the nine option properties and thirteen status keys, records 155 assertions per repeat on both pins, and kills nine warning mutants including option/status field leaks, counter wrap, threshold-blocked retry and warning-event leaks. |
| 3 | Pinned `HandshakeTraceRecorder` reserves capacity at activation, records an activation event, accepts exactly `capacity` records, latches terminal overflow on the first subsequent attempt and returns explicit `HandshakeTraceOverflow { capacity, recorded }`; activation requires `Initializing`, rejects zero and is capped at 1..64 by the builder. | fact | Pinned `handshake_trace.rs` lines 140-187, `mod.rs` lines 1293-1353 and 4526-4583; `docs/handshake.md` and `docs/reference/INVENTORY.md` distinguish it from the local recorder. |
| 4 | The local recorder always records with `max_transitions` default 1024 and bounds 2..4096; `begin` needs two records, overflow returns atomic `BACKPRESSURE`, drain returns owned records, and a due timeout can commit alone when one slot remains after a refused retry. | fact | `trace_bounds` checks exact begin/send/final-reply/mismatch snapshot dictionaries and order, both mismatch deep-copy seams, exact fill, multi-record preservation of outbox/events/transitions, both timeout-pressure paths, pre-dispatch silence, and recoverability; 138 assertions per repeat on both pins. |
| 5 | A first mutant run left `trace_timeout_skips_pressured_diagnostic` alive because `trace_bounds` only exercised commit-capacity refusal (the outer timeout diagnostic call), not a retry refused inside `_send` by pending-token capacity (the inner call). | technique | `progress/session-773-mutants.log`; adding the pending-token pressure section killed the mutant at named timeout assertions. |
| 6 | Fresh adversarial review found three fixable gaps: the duration test stopped at 3,000,001 us, which still floors to 3000 ms and never crosses the default; status/option key absence was unasserted; and final reply token plus non-empty mismatch snapshots were untested. Four advisories covered overflow-latch wording, a dropped summary scope, imprecise links and option property absence. | technique | All fixable items and advisories were applied in one round: the 8,001,000 us poll, option/status key sets, exact reply/mismatch dictionaries and ownership mutation, precise overflow wording, restored configuration-agreement summary and exact source links; five new mutants plus the original twenty all fail named assertions. |
| 7 | The fix-delta re-review found no actionable defects. Its three advisories were applied: the ownership test now mutates live state before drain and compares the queued record with an owned copy after mutating the returned record; the trailing recorder link starts at the recorder struct; and the overflow wording now names the recorder as the implementation and the overflow as its result. | technique | Two additional deep-copy mutants (27 total) fail named mismatch assertions; `trace_bounds` rises to 138 assertions per repeat on both pins. |
| 8 | Both scopes are reviewed intentional divergences, so the supported coverage total stays 82/82 while both pins still execute the new cases twice. | fact | Ledger scopes; coverage receipts record `warnings` and `trace_bounds` but the verifier only counts supported claims. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add `warnings` for the pinned defaults, strict threshold crossings including the floored 3001 ms crossing, telemetry freedom, option/status shape, nonzero-begin duration and u32 saturation. | `tests/unit/test_handshake.gd` | 155 assertions per repeat on both pins; nine warning mutants killed at named assertions. |
| 2 | Add `trace_bounds` for capacity validation/copying, exact snapshot dictionaries and order, both mismatch deep-copy seams, atomic overflow for one and multiple transitions, queue preservation, drain/retry, timeout-only commit under both refusal paths, and ignored pre-dispatch traffic. | `tests/unit/test_handshake.gd` | 138 assertions per repeat on both pins; eighteen trace mutants killed at named assertions. |
| 3 | Record both intentional-divergence scopes with pinned source hashes, markers and review evidence; document contracts, divergences and cross-links. | `docs/reference/parity-ledger.json`, `docs/reference/INVENTORY.md`, `docs/handshake.md`, `docs/reference/session-configuration.md` | inventory verifier 741 files/401 families; coverage builder on both pins. |
| 4 | Register both case names in the ownership inventory and encode the inner/outer refusal-path lesson in transport-tooling knowledge. | `scripts/reference/ownership_probes.py`, `.llm/knowledge/transport-tooling.md` | `make suite-inventory`; `make lint-llm`; `make test-llm`. |
| 5 | Address all three fresh-context adversarial review findings, four advisories and the fix-delta re-review advisories in one round. | `tests/unit/test_handshake.gd`, `docs/handshake.md`, `docs/reference/INVENTORY.md`, `docs/reference/parity-ledger.json`, `.llm/knowledge/transport-tooling.md` | Seven additional production mutants (27 total) fail named assertions; inventory, formatting, lint-source and llm checks pass. |

## Prune Ledger

- Fixed at source: `docs/reference/INVENTORY.md` scope list now names retry/timeout diagnostics, configuration agreement and trace recorder bounds; `docs/handshake.md` states the telemetry-only warning divergence and the always-on bounded transition recorder policy with whole-millisecond and overflow-latch precision.
- Added: two test cases, two ledger scopes, two inventory sections, one knowledge row and this retrospective.
- Considered but not added: no production change because warning telemetry is intentionally absent and the bounded transition recorder already implements the local atomic-backpressure policy. No new skill; the refusal-path and duration-floor lessons fit the existing transport-tooling fact table. No `PLAN.md` change because its open-work map already points at #13 and the release milestone.
- Verify-on-touch: `make gate`, `make test-reference`, `make lint-source`, `make lint-llm`, `make test-llm`, inventory and both-pin coverage recipe.

## Review

- Fresh-context adversarial review of the first diff found three actionable items
  and four advisories. The actionable items were: the duration probe stopped at
  3,000,001 us, which floors to 3000 ms and never crosses the default; option
  and status key absence was unasserted; and final reply token plus non-empty
  mismatch snapshots were untested. The advisories covered overflow-latch
  wording, a dropped summary scope, imprecise source links and option-property
  absence. All were fixed in one round.
- The fix-delta re-review found no actionable defects and three advisory items:
  the ownership mutation did not isolate either deep-copy seam, one trailing
  recorder link still started at the overflow struct, and the overflow wording
  called the result struct an implementation. All three were applied before
  commit. No further reviewer round was run.
- Both pins pass the focused cases twice. The complete feedback and hosted
  review record is retained in the session issue comments and PR.

## Outcome

- State: findings-acted.
- Follow-ups: none beyond the pending PR delivery recorded in #13 and #44.
