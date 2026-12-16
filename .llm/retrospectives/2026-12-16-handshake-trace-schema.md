# Retrospective: 2026-12-16 handshake trace event schema

## Work Under Review

- Scope: issue #13 (B2), the raw handshake trace event schema after #773. Adds
  the `trace_schema` case to `tests/unit/test_handshake.gd`, accounts for it in
  `scripts/reference/ownership_probes.py`, adds the reviewed
  intentional-divergence ledger scope `handshake-trace-event-schema`, documents
  the audit in
  `docs/reference/INVENTORY.md#raw-handshake-trace-event-schema`, updates the
  `docs/handshake.md` schema and verification contract, and adds one
  `transport-tooling` knowledge row. This is a test and source-audit slice with
  no production change.
- Trigger: the #44 queue named the remaining handshake trace event schema in
  `src/network/protocol/handshake_trace.rs` as the next B2 scope, starting with
  local/remote configuration snapshots and request/reply dispositions.
- Evidence base: twenty production mutants in
  `progress/session-774-mutants.log`, both-pin focused runs at 650 assertions
  per repeat, pinned source lines in
  `src/network/protocol/handshake_trace.rs` and
  `src/network/protocol/mod.rs`, `make gate`, `make test-reference`, both-pin
  coverage at seed 1701, and PR delivery.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Pinned `HandshakeTraceConfig` copies the complete compatibility block: minimum compatibility version, feature bits, player count, input width, FPS, prediction window, desync interval and configuration digest. Every `HandshakeTraceEvent` stores the action, post-transition protocol state, complete local configuration, optional remote configuration, remaining round trips, outstanding request count, bound connection id, timeout flag and sticky incompatibility. | fact | Pinned `handshake_trace.rs` lines 12-46 and 115-136; the GDScript record has ten accounting fields and no configuration snapshot keys. |
| 2 | Pinned handler events always carry a remote configuration snapshot: every handled request disposition and every handled reply disposition, including answered-only, already-incompatible, not-synchronizing, duplicate, unknown and ambiguous collision. Activation, begin, send and timeout events carry none. | fact | Pinned `mod.rs` lines 2640-2674 and 2699-2814; `trace_schema` asserts the local record never exposes `local_config` or `remote_config` and retains the oriented first mismatch instead. |
| 3 | The reply disposition matrix was only partly pinned before this slice: accepted replies had exact snapshots, but duplicate, unknown, not-synchronizing and already-incompatible transitions had no named trace assertions. | technique | `grep disposition` in `test_handshake.gd` before the case found no reply-disposition assertions beyond accepted; the new case covers all six local reply dispositions and all four request dispositions. |
| 4 | Pinned reply classification checks the phase, then the sticky failure, then live membership; a non-live id is ambiguous only when the retained trace recorded a collision, duplicate when the trace recorded an accepted reply, and unknown otherwise. The local exact consumed-token set makes duplicate versus unknown exhaustive, so there is no `ambiguous_request_id_collision` equivalent and a live collision never makes a later reply ambiguous. | fact | Pinned `HandshakeReplyDisposition` lines 70-87 and the classification block in `on_sync_reply`; the `collision_as_fresh` mutant fails `schema collision retry snapshot`, and the collision fixture pins the later echo as `duplicate`. |
| 5 | An accepted intermediate reply records its post-transition `HandleReply` snapshot before the follow-up `SendRequest` snapshot. The local endpoint does the same, and the record reflects post-transition accounting (the accepted record shows the consumed token and bound connection, then the send record shows the new live token). | fact | Pinned `mod.rs` lines 2795-2814; `trace_schema` pins the two-record order and exact fields; the `stale_outstanding_count` mutant fails `schema accepted reply snapshot`. |
| 6 | Exact-key dictionaries plus value-type and domain assertions catch whole classes of schema drift that value-only checks miss: injected fields, pre-transition state, stale post-state counters, wrong sentinel and uppercase token representations. | technique | Sixteen mutants are killed with named labels: disposition swaps, running defaults, request conversion, token drops, pre-state, zero sentinel, extra key, three stale counters, collision misclassification, microsecond timeout elapsed and uppercase request token. |
| 7 | The first test draft refused an intermediate accepted reply because `receive` needs the next token only when the reply advances an unfinished handshake; without it the whole plan is refused atomically and later assertions see untouched state. | technique | The first focused run failed `schema first accepted reply` and the following snapshots; passing `_id(2, 16)` as the follow-up token made the plan commit. |
| 8 | The complete key shape is asserted on every record, so a production change that omits a field, renames an action, or leaks a seventh status key fails even when the new transition happens on a path without an exact fixture. | technique | `_assert_transition` checks field names, types, action and disposition domains, token/connection representation, bounds, mismatch shape, elapsed sentinel and configuration-snapshot absence; it runs on every drained record across every fixture. |
| 9 | Fresh-context adversarial review found three advisory gaps, each with a surviving production mutant: the pressured-timeout elapsed value was untested, the timeout fixture's zero-origin send clock made the elapsed source interchangeable, and sticky-failure precedence was pinned only over non-live membership. | technique | Three named mutants survived the 531-assertion draft. The expanded case kills all three: pressured `elapsed_ms` versus the divisor, a 2001 us poll reporting 2 ms rather than the 1 ms last-send value, and a live-token reply kept as `already_incompatible` with the token still pending. |
| 10 | The fix-delta re-review found two advisory residuals: the pressured fixture still shared the start and send clocks, and two docs still described the old timeout, quiet poll and retry order. | technique | The 19-mutant run left `pressured_timeout_elapsed_last_send` alive. The fixture now commits a request at 1000 us and uses capacity 4 so the pressured timeout must report the 2 ms handshake-start elapsed; the twentieth mutant fails `schema pressured timeout snapshot`, and the docs sentence names the same-poll retry before the quiet poll. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add `trace_schema` covering begin, fresh and colliding sends, all four request dispositions, all six reply dispositions, a timeout with same-poll retry, a quiet poll and a pressured timeout, plus per-record field/type/domain/shape assertions. | `tests/unit/test_handshake.gd` | 650 assertions per repeat on both pins; twenty mutants killed at named assertions. |
| 2 | Register the case in the selected-suite ownership inventory. | `scripts/reference/ownership_probes.py` | `make suite-inventory`. |
| 3 | Record the reviewed intentional-divergence scope with pinned source markers and hashes. | `docs/reference/parity-ledger.json` | `python3 scripts/reference/inventory.py` prints 741 files and 401 families. |
| 4 | Document the pinned schema, dispositions, local snapshot absence and exhaustive duplicate classification. | `docs/reference/INVENTORY.md`, `docs/handshake.md` | Inventory verification, `make lint-llm`, `make test-llm`. |
| 5 | Record the schema-audit lesson in the transport fact table. | `.llm/knowledge/transport-tooling.md` | `make lint-llm`; `make test-llm`. |
| 6 | Add the pressured-timeout fixture, refresh the send clock before the deadline with a 2 ms crossing, and add a live-token reply after a request-induced mismatch. | `tests/unit/test_handshake.gd` | 650 assertions per repeat on both pins; the three advisory mutants and all sixteen prior mutants fail named assertions. |
| 7 | Give the pressured fixture a committed request at 1000 us and capacity 4, and correct the docs timeout/quiet/retry order. | `tests/unit/test_handshake.gd`, `docs/reference/INVENTORY.md`, `docs/reference/parity-ledger.json` | The twentieth mutant fails `schema pressured timeout snapshot`; inventory and ledger verify. |

## Prune Ledger

- Fixed at source: `docs/handshake.md` now states the deliberate absence of
  complete configuration snapshots and the exhaustive local duplicate
  classification; the verification list names the schema coverage instead of
  only recorder capacity.
- Added: one test case, one ownership inventory entry, one ledger scope, one
  inventory section, one knowledge row and this retrospective.
- Considered but out of scope: adding configuration snapshots to local records.
  Local configuration is immutable and recoverable from the caller; remote
  configuration is already represented by the oriented first mismatch and the
  bound connection, packet limit and delay. Copying a full block into every
  bounded transition would grow the record without adding a decision the
  remaining B2 scopes need. No production change because the local schema and
  dispositions already match the documented contract.
- Verify-on-touch: `make gate`, `make test-reference`, `make lint-source`,
  `make lint-llm`, `make test-llm`, `python3 scripts/reference/inventory.py`,
  and the both-pin coverage recipe.

## Review

- Fresh-context adversarial review of the first diff found no blockers and
  three advisories, each with a surviving production mutant. They were fixed in
  one round: a pressured-timeout fixture pins `elapsed_ms` 1; the timeout
  fixture answers a request at 1000 us and polls at 2001 us, so the record must
  use the handshake start (2 ms) rather than the send clock (1 ms); and a reply
  for the still-live begin token after a request-induced mismatch must classify
  `already_incompatible` without consuming or decrementing.
- The fix-delta re-review found no blockers and two advisory residuals: the
  pressured fixture still shared the start and send clocks, and two docs still
  described the old timeout/quiet/retry order. Both were applied before the
  final commit (committed request at 1000 us, capacity 4, 2 ms pressured
  snapshot, corrected wording). Per the one-fix-round rule, no further reviewer
  round was run; the twentieth mutant fails a named assertion and inventory,
  lint and gate checks pass on the final head.

## Outcome

- State: findings-acted.
- Follow-ups: none beyond the pending PR delivery recorded in #13 and #44.
