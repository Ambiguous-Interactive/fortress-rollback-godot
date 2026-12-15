# Retrospective: 2026-12-15 handshake representation

## Work Under Review

- Scope: issue #13 (B2), the remaining handshake representation decisions
  after #766. Adds `wire_layout` and `tokens` cases to
  `tests/unit/test_handshake.gd`, two reviewed intentional-divergence scopes
  in `docs/reference/parity-ledger.json`, the corresponding
  `docs/reference/INVENTORY.md` sections, the ownership-receipt declaration
  update, and one `harness-tooling` knowledge row.
- Trigger: the #44 queue named wire layout and random-ID representation as
  the remaining B2 handshake scopes. The work is a test/audit slice with no
  production change.
- Evidence base: sixteen production mutants in
  `progress/session-767-mutants.log`, both-pin focused runs, coverage
  bundles at seed 1701 on 4.3 and 4.7.2, `make gate`, `make test-reference`
  rerun, and exact-fixture comparison against pinned
  `src/network/wire_golden_v6.rs`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | An endpoint configure roundtrip can hide a codec field-order swap: configure encodes and decodes local fields, so a symmetric writer swap re-normalizes and the endpoint packet still looks unchanged. | technique | `wire_layout_config_swap` survived the endpoint-only draft; after adding direct `Codec.encode` assertions, `wire_layout` failed `prediction offset`, `delay offset`, `endpoint request matches direct layout` (`progress/session-767-mutants.log`). |
| 2 | The exact pinned v6 handshake fixtures are 43 bytes, shorter than the 44-byte Godot header. Their refusal proves non-interoperability, while the 54-byte pinned Input fixture crosses the header gate and the Godot layout offsets and direct encode carry the wire-layout proof. | fact | Pinned `wire_golden_v6.rs` `SYNC_REQUEST` and `SYNC_REPLY` are 43 bytes and `INPUT` is 54 bytes; `docs/reference/INVENTORY.md#raw-handshake-wire-layout` states both facts; mutant `wire_layout_accept_foreign` fails all three fixture refusal assertions. |
| 3 | The pinned handshake token domain is 32-bit random state with a 64-entry lowest-id-pruning `BTreeSet`; the Godot endpoint deliberately uses caller-supplied 128-bit opaque tokens with explicit consumed-token and capacity fences. | fact | Pinned `src/network/protocol/mod.rs:100-108,2349-2415`; ledger scope `handshake-request-id-representation`; `tokens` covers shared low-32-bit tokens, zero and high-bit tokens, exact 16-byte placement, live-cap collision disposition, receive callback-token refusals, and malformed widths. |
| 4 | A first parallel `make test-reference` run hit an unrelated timing failure in `test_owned_process.CancelHandleTests.test_an_interrupt_survives_a_sweep_anomaly_and_still_reaps`; standalone and full rerun passed. | harness | `progress/session-767-test-reference.log` failed one test; `PYTHONPATH=scripts/reference python3 -m unittest test_owned_process.CancelHandleTests.test_an_interrupt_survives_a_sweep_anomaly_and_still_reaps -v` passed; `progress/session-767-test-reference-2.log` passed 56/56 files. |
| 5 | The new scopes are reviewed intentional divergences, not supported coverage, so coverage totals stay 79/79 supported identities while both pins still execute the new cases twice. | fact | Both final coverage runs printed `coverage verified: 79/79 supported identities`; each pinned native receipt records `wire_layout` 71 assertions and `tokens` 91 assertions per fresh process repeat. |
| 6 | Fresh adversarial review found the draft missed high-bit tokens, receive callback-token atomicity, collision at the live-token cap, full-size pinned v6 refusal, exact source links, stale public bounds wording, and full decoded-field roundtrip checks. | harness | `wire_layout` and `tokens` now pass 71 and 91 assertions per repeat on both pins; mutants `tokens_reject_high_bit`, `tokens_receive_commit`, `tokens_cap_before_collision`, and `wire_layout_decode_swap` fail their named assertions. |
| 7 | Re-review found the ledger rationale stale after the new checks, refusal tests asserting only empty queues, the documented `collision` disposition unasserted, stale retrospective counts, and an unreachable consumed-capacity `BACKPRESSURE` claim. | harness | Queue-preservation mutants `wire_layout_clear_queues` and `tokens_clear_queues_on_receive_failure` fail their named assertions; `tokens_collision_disposition` fails `collision disposition recorded`; `docs/handshake.md` now narrows consumed capacity to its reserved minimum and live capacity to `BACKPRESSURE`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add exact Godot v3 layout offsets, direct encode comparison, pinned v6 fixture refusal, and kind-only reply assertion. | `tests/unit/test_handshake.gd` | `wire_layout` 71 assertions per repeat on both pins; layout and queue-preservation mutants killed at named assertions. |
| 2 | Add opaque 16-byte token identity, zero/high-bit tokens, reuse-fence, collision-disposition, callback and wrong-width checks. | `tests/unit/test_handshake.gd` | `tokens` 91 assertions per repeat on both pins; token mutants killed at named assertions. |
| 3 | Record wire layout and request-id representation as divergent scopes with source hashes, markers, and review evidence. | `docs/reference/parity-ledger.json`, `docs/reference/INVENTORY.md` | `python3 scripts/reference/inventory.py` verifies 741 files/401 families; coverage builder accepts both scopes. |
| 4 | Register the new cases in the ownership declaration inventory. | `scripts/reference/ownership_probes.py` | `make suite-inventory` passed; 149 selected suites passed in `make gate`. |
| 5 | Record the roundtrip-masking lesson and retire the stale ledger-scope summary wording. | `.llm/knowledge/harness-tooling.md`, `docs/reference/INVENTORY.md` | `make lint-llm`, `make test-llm` 25 files/0 failed. |
| 6 | Address all seven adversarial review findings in one fix round. | `tests/unit/test_handshake.gd`, `docs/reference/INVENTORY.md`, `docs/handshake.md`, ledger rationale | Both pins pass `wire_layout` and `tokens`; 16 mutants killed across layout, queue preservation, collision and token checks. |
| 7 | Address the re-review items without another sub-agent round: prepopulate and preserve queues across refusals, assert `collision`, update ledger rationale, narrow consumed-capacity docs and correct retrospective counts. | `tests/unit/test_handshake.gd`, `docs/handshake.md`, `docs/reference/INVENTORY.md`, ledger rationale | Both pins `wire_layout` 71 assertions and `tokens` 91 assertions; `tokens_collision_disposition` fails `collision disposition recorded`. |

## Prune Ledger

- Fixed at source: `docs/reference/INVENTORY.md` now says "handshake
  wire/token representation and request admission" instead of omitting the
  token representation.
- Added: one knowledge row, two test cases, two ledger scopes, two inventory
  sections and one retrospective.
- Considered but out of scope: a new skill; the lesson fits the existing
  harness-tooling fact table. A production change is unnecessary because
  both behaviors were intentional and already implemented.
- Verify-on-touch: `make gate`, `make test-reference`, `make lint-llm`,
  `make test-llm`, and both-pin coverage recipe.

## Review

- Fresh-context adversarial review on `3bf5fe94` found seven FIXABLE gaps:
  no high-bit token byte, untested `receive` callback-token atomicity,
  untested collision at the live-token cap, pinned v6 refusal only through
  the 43-byte length check, imprecise INVENTORY source links, stale
  `docs/handshake.md` "unbounded" wording, and part of the decoded roundtrip.
  All seven are fixed in one round: high-bit token and live-cap/receive
  controls, pinned 54-byte v6 Input fixture, exact source links, corrected
  bounds text, and full decoded-field assertions.
- Re-review of `3bf5fe94..5545782f` found five items: stale ledger
  rationale, refusal tests draining queues before assertions, unasserted
  `collision` disposition, stale retrospective counts, and unreachable
  consumed-capacity `BACKPRESSURE` wording. All are addressed in a follow-up
  commit: the ledger rationale includes the new checks, tests prepopulate and
  preserve reply/event/transition queues, capped collision asserts its trace
  disposition, retrospective counts match the 16-mutant log, and
  `docs/handshake.md` narrows consumed capacity to its reserved minimum and
  live capacity to `BACKPRESSURE`. No further sub-agent round was run.
- OpenAI Review found `u8 sender` on `145664d0` (fixed in `3bf5fe94`),
  reported 0 findings on `3bf5fe94`, claimed the Input literal was 52 bytes
  on `5545782f` (the 108-hex-character literal is 54 bytes and matches pinned
  `wire_golden_v6.rs::INPUT` byte for byte, so the thread was answered with
  that evidence and resolved), and reported 0 findings on `2f1e1df5`.
- CodeRabbit approved `145664d0` with no actionable comments and was `NEUTRAL`
  on later heads; Cursor Bugbot remains unavailable (on-demand usage
  disabled). Later heads are unavailable CodeRabbit coverage under #307.
- Hosted Gate run 49435464237 and Devcontainer Verify run 49435464132 passed
  on final code head `2f1e1df5`; the complete feedback scan found no open
  threads, unaddressed findings or check annotations beyond a workflow
  deprecation warning.

## Outcome

- State: findings-acted
- Follow-ups: none beyond the pending PR delivery in #13/#44.
