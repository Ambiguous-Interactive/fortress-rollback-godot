# Retrospective: 2026-12-19 endpoint construction preflight

## Work Under Review

- Scope: pinned `UdpProtocol::new` construction order, v1 connection-id generation
  and validity, seeded/no-seed reproducibility, peer-address equality and
  construction-time input wire-size validation in
  `src/network/protocol/mod.rs` + `src/lib.rs`, versus local
  `FortressHandshake.configure` identity preflight and
  `FortressInputEndpoint.configure` geometry preflight. Adds
  `tests/unit/test_handshake.gd::identity_preflight` (108 assertions),
  `tests/unit/test_input_endpoint.gd::construction_geometry` (187 assertions),
  ledger scope `protocol-construction-preflight`, inventory documentation and one
  transport knowledge row. Test-only; no production change.
- Trigger: the #13 B2 semantic-audit series after #785; this is the first audit of
  endpoint construction/configure preflight.
- Evidence base: focused and mapped runs at seed 1701 on both pins, the mutation
  harness, `make gate`, `make test-reference`, `make suite-inventory`,
  `make lint-source`, `make lint-llm`, inventory verification, and the pinned
  source hashes (`mod.rs` `0e9f5303...`, `lib.rs` `4101b6c9...`, `rle.rs`
  `70a06589...`).
- Review status: fresh-context adversarial review found twelve findings; one fix
  round addressed them, and the fix-delta re-review verified the corrections.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Pinned construction validates config and timing, samples the clock, validates input wire sizes, maps the desync interval, narrows handshake fields, seeds the RNG and draws a v1 connection id before any storage is built. | fact | `mod.rs:882-1103`, `258-286`. |
| 2 | Pinned `is_valid_conn_id` requires a nonzero value and nonzero low 16 bits; `draw_valid_conn_id` loops until accepted, consuming rejected draws. | fact | `mod.rs:645-652`; `lib.rs:310-312`. |
| 3 | Pinned connection-id generation is reproducible from `protocol_rng_seed`, falls back to a thread-local RNG without a seed, and shape/determinism hold across 100 seeds and the proptest cases. | fact | `mod.rs:930-937,9332-9419,9857-9873,11405-11449`. |
| 4 | Pinned `UdpProtocol` equality compares only the peer address. | fact | `mod.rs:639-643,8380-8395`. |
| 5 | Pinned construction rejects a zero-byte default input and a frame above the 64 MiB RLE cap with overflow-safe arithmetic. | fact | `mod.rs:823-869,908,9779-9854`; `rle.rs:56`. |
| 6 | Local identity preflight requires a request kind, nonzero 16/8/8-byte session/sender/connection identities, distinct senders, compatibility version 1, known features, a valid config, a delay within budget, and nonzero roster identities containing both senders. | fact | `handshake.gd:312-335`. |
| 7 | Local geometry preflight requires a complete row to fit the handshake packet cap and retained geometry to fit the byte budget before the handshake identity gate; every refusal returns `INVALID_ARGUMENT` and the public API cannot distinguish which gate fired. | fact | `input_endpoint.gd:35-67`; `protocol_validation.gd:31-50`; `input_endpoint_types.gd:62-81`. |
| 8 | Local divergence: caller-owned identities instead of generated ids, no low-16 rule, no endpoint value equality, and a 448 KiB maximum row that makes the pinned 64 MiB frame rejection unreachable. | fact | `handshake.gd:321-335`; `input_endpoint.gd:57-63`; `protocol_validation.gd:34`. |
| 9 | Scope limits: hot-join `next_conn_id`/rearm is #50, runtime decoded-byte budgeting is the input-send scope, packet-cap geometry is the datagram scope, codec expected-identity validation is the bounded-wire scope, and builder defaults/feature guards are the session-configuration audit. | limit | `lib.rs:313-320`; `mod.rs:778-821`; ledger scopes. |
| 10 | A latent unchecked-result gap exists: both configure paths ignore the decoded `Result.code`, so a future validator regression can latch a null local message; current validators make it unreachable and it is filed as a follow-up. | fact | `handshake.gd:35`; `input_endpoint.gd:73`; `progress/session-786-decode-probe.log`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add the handshake identity preflight case. | `tests/unit/test_handshake.gd` | 108 assertions per fresh process on both pins. |
| 2 | Add the endpoint geometry preflight case. | `tests/unit/test_input_endpoint.gd` | 187 assertions per fresh process on both pins. |
| 3 | Register both cases. | `scripts/reference/ownership_probes.py` | `make suite-inventory`; `make gate`. |
| 4 | Record the pinned contract, local divergence and mapped cases. | `docs/reference/INVENTORY.md`, `docs/reference/parity-ledger.json` | JSON validation; inventory verification; `make gate`. |
| 5 | Add the durable construction fact. | `.llm/knowledge/transport-tooling.md` | `make lint-llm`. |
| 6 | Run targeted production mutants. | `progress/session-786-mutants.py`/`.log` | `TOTAL 30 SURVIVED/0`; seven equivalences and two validator-defense aborts recorded separately. |
| 7 | Run focused/mapped evidence, gate, reference tests, suite inventory, lint and diff checks. | Session report | Commands and outputs recorded there. |

## Prune Ledger

- Fixed at source: endpoint construction/configure preflight now has one ledger
  decision, one inventory section, two registered cases and one knowledge row.
- Added: two cases, one ownership registration, one ledger scope, one inventory
  section, one knowledge row, one mutant harness, one session report and this
  retrospective.
- Considered but out of scope: production changes; the hot-join rearm path
  (#50); runtime decoded-byte budgeting, packet-cap geometry, codec
  expected-identity validation, send-side cap selection, ownership copying,
  receive identity checks and builder configuration defaults.
- Verify-on-touch: focused `identity_preflight` and `construction_geometry`, the
  full `test_handshake.gd` and `test_input_endpoint.gd` suites on both pins,
  `make suite-inventory`, `make gate`, `make test-reference`, inventory
  verification, the mutation script and `git diff --check`.

## Review

- Fresh-context adversarial review found twelve findings in one round. The
  actionable set was fixed in the same round: removed the packet-cap rows that
  reclaimed `datagram_budget_accounting`/`input_send_retransmission` coverage;
  added endpoint-level handshake-refusal propagation; changed the near-miss
  sender row to differ only in an interior byte; added free-form identity and
  max-field preservation; added the three missing `valid_options` bounds and
  their configure wiring; added the missing domain and effective delay edges;
  removed unobservable packet-cap/buffer endpoint rows; corrected the `why_new`
  rationales, the 100-seed citation, the draw range, the "no value equality"
  wording and the unobservable order claim; and made the identity matrix
  data-driven. The fix-delta re-review verified the corrections. Two validator
  removals (`validation_roster_cardinality_removed` and
  `endpoint_config_validation_removed`) abort the public configure with an
  engine error before an assertion can run; they are recorded as abort-killed,
  not counted as named-assertion kills. External review and the complete
  feedback scan are recorded in the issue comments and session report.

## Outcome

- State: findings-acted.
- Focused result: `identity_preflight` 106 and `construction_geometry` 158
  assertions per fresh process, two fresh processes per invocation, twice per
  pin, 0 failures at seed 1701.
- Mapped result: 2432 (`test_handshake.gd`, 17 cases) and 2273
  (`test_input_endpoint.gd`, 19 cases) assertions per fresh process on both pins.
- Mutation result: every counted mutant fails a named assertion; true
  equivalences and abort-killed validator defenses are recorded separately.
- Limits: as in finding 9; the new scope is intentional-divergence/divergent,
  adds no supported identity and leaves coverage at 84/84.
