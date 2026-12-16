# Retrospective: 2026-12-16 protocol event variants

## Work Under Review

- Scope: issue #13 (B2), the protocol event family in
  `src/network/protocol/event.rs`. Adds `tests/unit/test_protocol_events.gd`
  case `event_surface`, registers the suite in the ownership inventory and
  web host copy, documents the local event surface in `docs/protocol.md`, adds
  the `protocol-event-variant-surface` ledger scope and the
  `protocol-event-variants` inventory section, and records one transport
  knowledge row. This is an audit and test slice with no production change.
- Trigger: the #44 queue named the pending protocol event family after #774.
- Evidence base: 23 production mutants in
  `progress/session-775-mutants.log`, focused runs at 252 assertions per
  repeat on both pins, `make gate`, `make test-reference`, both-pin coverage
  at seed 1701, and PR delivery.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Pinned `Event<T>` has nine variants with typed fields: progress, completion, per-player input plus peer status, disconnected, goodbye, interruption margin, resume, sync timeout and incompatible reason. It derives `Debug`, `Clone`, `PartialEq` and `Eq`; `Display` fixes human text for every variant. | fact | `src/network/protocol/event.rs` lines 20-62 and 64-96. |
| 2 | The Kani module declares `EVENT_VARIANT_COUNT = 7` and its all-variant distinctness proof omits `Goodbye` and `Incompatible`. Inline tests also omit `Incompatible` construction and Display coverage and some Debug formats, so neither stream proves the whole enum. | fact | Pinned `event.rs` line 630 and the 15 Kani proofs; `grep event_display_incompatible` finds no test. |
| 3 | The local protocol surface spans three emitters. Handshake events use the four pinned progress fields, `synchronized`, floored `sync_timeout` and an oriented `incompatible` reason dictionary. Lifecycle adds `network_interrupted`, `network_resumed`, `disconnected` and `checksum_received`. Input adds a per-flight `inputs_received` summary and `input_failed`. | fact | `handshake.gd:92,113,216,220,238`; `endpoint_lifecycle.gd:64,67,75,98,101`; `input_endpoint.gd:528,542,698`. |
| 4 | The local surface is a reviewed representation divergence: no per-player input event or `peer_connect_status` snapshot, no distinct `Goodbye` kind, string timeout versus integer close/goodbye reasons, no `Display`/`Debug` renderer, and extra diagnostics. | fact | Local dictionaries above and `peer_session.gd:1048-1109`; documented in `docs/protocol.md#events` and the inventory section. |
| 5 | Exact-key equality alone does not catch numeric type drift: GDScript compares `1` and `1.0` equal. The case checks `typeof` for every field before dictionary equality, which killed the float `sync_timeout` mutant. | technique | `progress/session-775-mutants.log` mutant `sync_timeout_float_elapsed`, failures `floored timeout type elapsed_ms` and `zero timeout type elapsed_ms`. |
| 6 | A shallow `drain_events` mutant survived and is equivalent for this contract: `_observe` inserts a deep-copied mismatch reason, no live state references the event, and the queue clears on drain. A claimed ownership defect needs a mutation that changes a value a live consumer still holds. | technique | `progress/session-775-mutants.log` mutant `drain_events_shallow_copy`; `handshake.gd:238,173-178`. |
| 7 | The first case version documented `event_capacity_exceeded` and `drop_barrier` but did not construct them. OpenAI Review found the gap, and the fresh adversarial review added that the public Events section also omitted the fatal capacity behavior and peer-session pacing/close diagnostics. The fixed case now pins the fatal capacity event and terminal cause, the complete barrier payload, stale-era event suppression and partial/duplicate-only input summaries. | technique | OpenAI review on `cf7c0cfc`; `test_protocol_events.gd` extension/input cases; `docs/protocol.md#events`. |
| 8 | The first ownership assertions compared aliased dictionaries and local literals, which exercised GDScript rather than the endpoint. A second attempt mutated caller checksum/barrier buffers after encoding, but receive decodes a fresh message, so those mutations could not reach the event; the final case keeps only the load-bearing handshake status-detachment assertion, adds one-shot drain checks, and leaves checksum/barrier copies as code-inspected behavior instead of a false test claim. | technique | `test_protocol_events.gd` checksum/barrier/ownership sections; `input_endpoint.gd:170`; `endpoint_lifecycle.gd:98,121-122`. |
| 9 | The pinned Kani proof is not an all-variant proof: `EVENT_VARIANT_COUNT` is dead and the proof compares only `Synchronizing` against six variants. The contract and ledger now record the narrower proof obligation instead of claiming the enum is covered. | fact | `event.rs:630,829-853`; `docs/reference/INVENTORY.md#protocol-event-variants`. |
| 10 | The pinned `Input` event is explicitly not forwarded to users; the local port adds a user-visible high-rate `inputs_received` summary. The first wording implied per-frame upstream users, so the contract now states the visibility difference and the bounded-queue termination behavior. | fact | `event.rs:37`; `input_endpoint.gd:528`; `peer_session.gd:1106-1113`; `docs/protocol.md#events`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add `event_surface` covering every raw endpoint event kind in scope, exact keys, types and values, zero/floored boundaries, partial and duplicate-only input summaries, failure frame, fatal capacity, drop barrier, stale-era suppression, one-shot drains and detached mismatch values. | `tests/unit/test_protocol_events.gd` | 252 assertions per repeat on both pins; 26 named production mutants fail; one shallow-drain mutant is equivalent with a recorded argument. |
| 2 | Register the new suite in the ownership inventory and web host copy. | `scripts/reference/ownership_probes.py` | `make suite-inventory`; `test_ownership_probes.py` 30 tests pass. |
| 3 | Document the local event dictionary contract, fatal capacity behavior and peer-session diagnostics. | `docs/protocol.md`, `docs/reference/INVENTORY.md` | `make lint-source`; inventory verification. |
| 4 | Record the reviewed intentional divergence with pinned markers and hashes. | `docs/reference/parity-ledger.json` | `python3 scripts/reference/inventory.py` prints 741 files and 401 families. |
| 5 | Add the suite to the both-pin coverage recipe. | `docs/reference/README.md` | Coverage bundle on both pins. |
| 6 | Record the event-schema audit lesson. | `.llm/knowledge/transport-tooling.md` | `make lint-llm`; `make test-llm`. |

## Prune Ledger

- Fixed at source: `docs/protocol.md` now states the complete local event
  dictionary surface, summary input behavior, reason forms and ownership.
- Added: one test suite, one ledger scope, one inventory section, one protocol
  doc section, one knowledge row and this retrospective.
- Considered but out of scope: changing production events to per-player rows or
  adding a local formatter. The local dictionaries serve the driver and expert
  facades; the pinned enum's trait formatting and per-frame `Input` payloads are
  Rust API details, not local runtime obligations.
- Verify-on-touch: `make gate`, `make test-reference`, `make lint-source`,
  `make lint-llm`, `make test-llm`, `python3 scripts/reference/inventory.py`,
  and the both-pin coverage recipe.

## Review

- OpenAI Review on `cf7c0cfc` found one actionable gap: the case did not construct the documented fatal-capacity and drop-barrier events. The fix adds both payloads and records the exact terminal cause and barrier fields.
- Fresh-context adversarial review on `cf7c0cfc` found the same gap plus documentation/scoping issues: the Events section omitted fatal capacity and peer-session diagnostics, the Input visibility wording implied upstream per-frame user events, the Kani proof description was too broad, and ownership assertions were partly tautological. The fix added partial and duplicate-only input summaries, stale-era event suppression, the fatal capacity and barrier payloads, and narrowed the protocol, inventory and Kani wording.
- The fix-delta re-review found that caller-buffer mutations could not prove checksum/barrier ownership and that the capacity sentence overstated lifecycle-disabled endpoints. The final case removes those unsupported ownership claims, keeps the load-bearing handshake status-detachment assertion, checks one-shot drains, and scopes the capacity contract to lifecycle-enabled endpoints and peer-session retention. The peer-session terminal-cause retention question is recorded as a limit rather than changed in this test-only slice.
- Complete feedback scan: recorded on the session record for the final head.

## Outcome

- State: findings-acted.
- Follow-ups: the remaining B2 semantic audit under #13. The next narrow
  candidate is the remaining `src/network/protocol/mod.rs` input, ACK and
  running admission surfaces; the whole family stays pending beyond its scoped
  decisions. The peer-session fatal-cause retention order in
  `peer_session.gd:1116-1123` needs an intent decision before it is changed;
  this event-payload slice records the current behavior and does not fix it.
  #75 retains the live transport and lifecycle cases, and #444, #452, #498,
  #542, #561, #612 and #457 still need hosted or physical evidence.
