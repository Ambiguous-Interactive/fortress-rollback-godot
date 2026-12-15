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
- Evidence base: nine production mutants in
  `progress/session-767-mutants.log`, both-pin focused runs, coverage
  bundles at seed 1701 on 4.3 and 4.7.2, `make gate`, `make test-reference`
  rerun, and exact-fixture comparison against pinned
  `src/network/wire_golden_v6.rs`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | An endpoint configure roundtrip can hide a codec field-order swap: configure encodes and decodes local fields, so a symmetric writer swap re-normalizes and the endpoint packet still looks unchanged. | technique | `wire_layout_config_swap` survived the endpoint-only draft; after adding direct `Codec.encode` assertions, `wire_layout` failed `prediction offset`, `delay offset`, `endpoint request matches direct layout` (`progress/session-767-mutants.log`). |
| 2 | The exact pinned v6 handshake fixtures are 43 bytes, shorter than the 44-byte Godot header. Their refusal proves non-interoperability, while the Godot layout offsets and direct encode carry the wire-layout proof. | fact | Pinned `wire_golden_v6.rs` `SYNC_REQUEST` and `SYNC_REPLY` are 43 bytes; `docs/reference/INVENTORY.md#raw-handshake-wire-layout` states both facts; mutant `wire_layout_accept_foreign` fails both refusal assertions. |
| 3 | The pinned handshake token domain is 32-bit random state with a 64-entry lowest-id-pruning `BTreeSet`; the Godot endpoint deliberately uses caller-supplied 128-bit opaque tokens with explicit consumed-token and capacity fences. | fact | Pinned `src/network/protocol/mod.rs:100-108,2349-2415`; ledger scope `handshake-request-id-representation`; `tokens` covers shared low-32-bit tokens, zero token, exact 16-byte placement, and malformed widths. |
| 4 | A first parallel `make test-reference` run hit an unrelated timing failure in `test_owned_process.CancelHandleTests.test_an_interrupt_survives_a_sweep_anomaly_and_still_reaps`; standalone and full rerun passed. | harness | `progress/session-767-test-reference.log` failed one test; `PYTHONPATH=scripts/reference python3 -m unittest test_owned_process.CancelHandleTests.test_an_interrupt_survives_a_sweep_anomaly_and_still_reaps -v` passed; `progress/session-767-test-reference-2.log` passed 56/56 files. |
| 5 | The new scopes are reviewed intentional divergences, not supported coverage, so coverage totals stay 79/79 supported identities while both pins still execute the new cases twice. | fact | Both coverage runs printed `coverage verified: 79/79 supported identities`; each native receipt records `wire_layout` and `tokens` at 44 assertions per repeat. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add exact Godot v3 layout offsets, direct encode comparison, pinned v6 fixture refusal, and kind-only reply assertion. | `tests/unit/test_handshake.gd` | `wire_layout` 44 assertions per repeat on both pins; layout mutants killed at named assertions. |
| 2 | Add opaque 16-byte token identity, zero-token, reuse-fence, and wrong-width checks. | `tests/unit/test_handshake.gd` | `tokens` 44 assertions per repeat on both pins; token mutants killed at named assertions. |
| 3 | Record wire layout and request-id representation as divergent scopes with source hashes, markers, and review evidence. | `docs/reference/parity-ledger.json`, `docs/reference/INVENTORY.md` | `python3 scripts/reference/inventory.py` verifies 741 files/401 families; coverage builder accepts both scopes. |
| 4 | Register the new cases in the ownership declaration inventory. | `scripts/reference/ownership_probes.py` | `make suite-inventory` passed; 149 selected suites passed in `make gate`. |
| 5 | Record the roundtrip-masking lesson and retire the stale ledger-scope summary wording. | `.llm/knowledge/harness-tooling.md`, `docs/reference/INVENTORY.md` | `make lint-llm`, `make test-llm` 25 files/0 failed. |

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

- Fresh-context adversarial review: pending.
- OpenAI Review on `145664d0` found the ledger wire-layout rationale said `u8 sender`; corrected to `8-byte sender` (matching the 8-byte header field and the inventory prose). CodeRabbit approved `145664d0` with no actionable comments.

## Outcome

- State: findings-acted
- Follow-ups: none beyond the pending PR delivery in #13/#44.
