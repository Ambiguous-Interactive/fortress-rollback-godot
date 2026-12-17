# Retrospective: 2026-12-17 input send and retransmission

## Work Under Review

- Scope: the pinned `src/network/protocol/mod.rs` RLE decoded-byte budget and
  input send/retransmission/nudge surfaces. Adds
  `tests/unit/test_input_endpoint.gd::input_send_retransmission`, registers the
  case in the ownership inventory, adds the `input-send-retransmission` ledger
  scope, documents the pinned and local contracts in `docs/input-exchange.md`
  and `docs/reference/INVENTORY.md`, and records one transport knowledge row.
  This is a test-only audit with no production change.
- Trigger: the #13 B2 follow-up after #777 targeted the remaining RLE budget and
  input send/retransmission surfaces.
- Evidence base: pinned `src/network/protocol/mod.rs` SHA-256
  `0e9f53032736ac9823f2ce22b59b3056ac8cc0f8667aef68c3f2cc3cd14d9e49`,
  29 production mutants in `progress/session-778-mutants.log`, focused runs at
  180 assertions per repeat on both pins, `make gate`, `make test-reference`,
  and `python3 scripts/reference/inventory.py`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Pinned send and decode-budget contract: `input_batch_decoded_byte_limit_with_cap` returns `checked_mul(reference_len, pending_output_limit)` clamped to `decoded_byte_cap` or `None`; the default cap is `rle::DEFAULT_MAX_DECODED_LEN` (64 MiB), and public configuration validates `pending_output_limit` within `1..=4096` (`MAX_PENDING_OUTPUT_LIMIT = MAX_DELTA_DECODED_FRAMES`) and rejects out-of-range values instead of clamping them. `input_batch_len_for_limits` returns zero for zero reference else the minimum of pending length, pending limit and byte-limited frames. `send_pending_output` handles empty pending as a no-op, requires a non-NULL sequential front frame, rejects zero/overflow batches without queuing, XOR-delta+RLE encodes the bounded prefix, sets start/ACK/statuses, records pre/post metrics, queues one Input and refreshes `last_input_send_time`. `on_input` budgets `decode_with_max_len` by reference length times pending limit; checked-multiply overflow, malformed or over-budget RLE runs, an empty decode reference, non-multiple delta data or more than 4096 frames reject without staging or applying the piggyback ACK; a zero limit with an empty body (public configuration rejects zero) decodes to zero frames and still applies the ACK and sends an `InputAck` on the defensive path. Gossip already merged stays applied. | fact | Pinned `mod.rs` lines 778-821, 1927-1970, 2094-2215, 2929-3160; upstream tests 5362, 7286, 8678, 8724, 10027, 10077, 10133, 10187, 10211. |
| 2 | Retry pacing and nudge gates: running resend is due strictly after `running_retry_interval` and `poll` resets the pacer even with empty pending output; `on_input` resets only when a NEW frame stages, so decodable duplicates, nudges, gap drops, missing-reference packets, standalone ACKs and local sends do not. Liveness and disconnect use a separate `last_recv_time` refreshed by dispatched packets after state, connection and unbound-Goodbye filtering, not gated on new input staging. The nudge fires only while enabled, pending empty and `last_acked_input.frame` valid with both send and nudge clocks strictly older than keepalive; it queues one self-referencing last-acked frame with current statuses/ACK floor, sets `last_nudge_time` only when queued and replaces bare keepalive. | fact | Pinned `mod.rs` lines 1665-1810, 2317-2347, 2502-2547, 3099-3117; upstream poll/nudge tests 7596-8060, nudge-shaped receiver test 8029 and pacer test 8115. |
| 3 | Local raw-row divergence: `input_endpoint.gd` sends raw fixed-width rows with no XOR delta/RLE, reference width, decoded-byte budget, 64 MiB or 4096 cap, per-player serialized decode failure, pre/post metrics or violation observer. `protocol_codec.gd::_read_input` and `protocol_validation.gd::body_size` require exact aggregate `byte_count == frame_count * players.size() * input_width` before endpoint admission. Local `_send_pending` uses `overhead = 60 + local_slots + 7 * player_count`, `width = local_slots * input_width`, `min(local cap, remote advertised cap)` and `clampi(..., 1, max_input_frames)`; local `_ack` bounds future ACKs by `last_sent_frame`. | fact | `input_endpoint.gd:59,227,278,429-456,460`; `protocol_codec.gd:292-318`; `protocol_validation.gd:74-95`; ledger scope `input-send-retransmission`. |
| 4 | The initial 130/137-byte cap fixture was invalid because the 8-player `SYNC_REQUEST` itself is 175 bytes (`44 + 33 + 33 + 1 + 64`), while the input-frame check only needs 130 (`overhead 123 + width 7`). The corrected roster fixture pins 175 accepted and 174 rejected; cap 175 queues eight and sends seven (172 bytes, 49-byte data), local cap 200 with remote cap 181 truncates ten queued to eight (179 bytes, 56-byte data, `last_sent_frame=7`), and cap 200 with `max_input_frames=2` sends two (137 bytes). | correction | Coordinator correction to session-778 spec; `input_endpoint.gd:59-63`; `protocol_codec.gd:24,86-87`; `test_input_endpoint.gd::input_send_retransmission` geometry assertions. |
| 5 | Local retry/refusal contract: `last_input_progress_us` starts at `begin`'s `now_us` (not configure), strict `now - progress > retry_interval_us`, poll merges optional statuses, records `retry` with `sent`/`empty`, advances progress even when pending is empty and commits atomically. `_receive_frames` resets progress only for non-empty `staged`. Non-lifecycle outbox-capacity and transition-capacity refusals return `BACKPRESSURE` preserving every status field, clock, pending row, outbox, event and transition; same-clock retry after draining succeeds with new statuses. Lifecycle event-capacity exhaustion instead terminates the endpoint with `event_capacity_exceeded`, so the refusal fixtures cover standalone endpoints. | fact | `input_endpoint.gd:109-159,413-416,477-562,577-612`; `input_send_retransmission` pacer/refusal fixtures. |
| 6 | Raw budget divergence fixture: a four-frame raw inbound batch is accepted with `max_pending_frames=1` and `max_received_frames=2`, retaining keys `[2,3]` and cumulative ACK 3; raw byte `0x05` (an RLE zero-run header shape) stays literal `[5]`; a structurally consistent 77-byte two-player single-row packet (body length 33, data `[9,5]`, byte-count offset 71 patched from 1 to 2) returns `INVALID_PACKET` with unchanged state, sink, outbox, events and transitions. | technique | `test_input_endpoint.gd::input_send_retransmission` raw fixtures; `SINGLE_PLAYER_BYTE_COUNT_OFFSET=71`, `SINGLE_PLAYER_DATA_OFFSET=75`; `protocol_codec.gd:56-73,292-318`. |
| 7 | The mutation run's first pass hit one setup error because the `submit` wrong-width check substring also matched `submit_frames` at the second tab; anchoring the replacement with the submit frame-check context fixed it and all 29 targeted production mutants then failed named assertions with no equivalents or survivors. | harness | `progress/session-778-mutants.py`; `progress/session-778-mutants.log` header, 29 verdict lines and final `TOTAL 29 SURVIVED/0`. |
| 8 | Fresh-context adversarial review found eight fixable audit defects: lifecycle event-capacity refusal was overclaimed as preserving state; the pacer fixture labelled a missing-reference packet as a duplicate; the mutation log omitted the cited `TOTAL` line; pinned line ranges and the `pending_output_limit` clamp wording were stale; the zero-budget empty-body defensive path was overclaimed as rejecting; the receive liveness clock was described as refreshed on every packet rather than after dispatcher filtering; local "no caps" wording contradicted local packet/geometry caps; and four upstream test citations were missing or misnumbered. All eight were fixed in one round, plus three re-review advisories (stale 175 count in the knowledge row, machine-local draft claims, and the adjacent generic status-nudge capacity sentence). The case grew to 180 assertions and all 29 mutants stayed killed. | fix | Fresh adversarial review and fix delta re-review; `docs/input-exchange.md`, `docs/reference/INVENTORY.md`, `docs/reference/parity-ledger.json`, `.llm/knowledge/transport-tooling.md`, `.llm/retrospectives/2026-12-17-input-send-retransmission.md`, `tests/unit/test_input_endpoint.gd:1469-1513,1560-1695`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add `input_send_retransmission` covering multi-slot cap geometry, packet fields/idempotence, pacer resets/refusals, raw-versus-RLE budget divergence; add optional `begin_us` to the existing `_ready` helper with default 0 and a new status-frame test helper. | `tests/unit/test_input_endpoint.gd` | 180 assertions per repeat, two fresh processes per command, both pins at seed 1701. |
| 2 | Register the case in the ownership inventory expectation. | `scripts/reference/ownership_probes.py` | `make suite-inventory`; `make test-reference`. |
| 3 | Record the pinned and local send/retransmission contract and divergences as `intentional-divergence`/`divergent` with exact source hash, markers and review evidence. | `docs/reference/parity-ledger.json` | `python3 -m json.tool`; `python3 scripts/reference/inventory.py`. |
| 4 | Document the send retransmission contract, local raw-row/packet-cap divergence and exact fixture geometry. | `docs/input-exchange.md`, `docs/reference/INVENTORY.md` | `make lint-source`; `make lint-llm`; link check in `make lint-llm`. |
| 5 | Add the raw-row/RLE budget and retry-pacer audit technique fact. | `.llm/knowledge/transport-tooling.md` | `make lint-llm`; `make test-llm`. |
| 6 | Write and run the targeted mutation script; restore production file after each mutant. | `progress/session-778-mutants.py`, `progress/session-778-mutants.log` | 29/29 killed, `TOTAL 29 SURVIVED/0`. |
| 7 | Record the machine-local session draft and this retrospective. | `progress/session-778-input-send-retransmission.md`, `.llm/retrospectives/2026-12-17-input-send-retransmission.md` | `make lint-llm`. |
| 8 | Address all eight fresh adversarial review findings in one fix round and the three re-review advisories: qualify lifecycle capacity refusal; add a genuine decodable-duplicate pacer fixture; fix stale ranges, clamp wording, zero-budget defensive path, liveness filtering, local-cap wording, upstream test citations and mutation-log summary; update the knowledge row count and draft session log. | `tests/unit/test_input_endpoint.gd`, `docs/input-exchange.md`, `docs/reference/INVENTORY.md`, `docs/reference/parity-ledger.json`, `.llm/knowledge/transport-tooling.md`, `.llm/retrospectives/2026-12-17-input-send-retransmission.md` | 180 assertions per repeat on both pins; mapped suite 180; 29/29 mutants killed with `TOTAL` in log; both-pin coverage and final CI recorded below. |

## Prune Ledger

- Fixed at source: input send, retransmission, RLE decoded budget and packet-cap
  batch geometry now have one scoped parity decision, one contract section and
  one assertion inventory instead of being covered only incidentally by loss,
  retry and admission cases.
- Added: one test case, one ownership case entry, one ledger scope, one
  inventory section, one input exchange subsection, one knowledge row, one
  mutant script/log, one session log and this retrospective.
- Considered but out of scope: any production change; exercising a remote
  advertised packet cap below one complete input frame; implementing delta/RLE
  or per-player serialized decode; local status nudge policy already covered by
  `status_nudge` and `status_nudge_transitions`; disconnected/epoch freeze
  convergence and wider B2 surfaces under #13 remain pending.
- Verify-on-touch: focused `input_send_retransmission` plus mapped `retry`,
  `status_nudge`, `status_nudge_transitions` on both pins twice,
  `make suite-inventory`, `make gate`, `make test-reference`,
  `python3 scripts/reference/inventory.py`.

## Review

- Fresh-context adversarial review ran on the uncommitted diff and found eight
  actionable audit defects, listed in finding 8; all were fixed in one round.
  The case rose from 175 to 180 assertions, the mutant run was repeated with
  all 29 killed and `TOTAL 29 SURVIVED/0` written to the log, and the pinned
  source and test citations were corrected against the frozen archive.
- The fix-delta re-review verified all eight prior findings resolved and
  approved the delta, with three advisory documentation items (stale 175 count
  in the knowledge row, machine-local draft claims and the adjacent generic
  status-nudge capacity sentence); all three were applied before merge. Per the
  one-fix-round rule no further reviewer round was run.
- No production file changed and no production defect was found.

## Outcome

- State: findings-acted.
- Focused result: `input_send_retransmission` passes 180 assertions per repeat
  in two fresh processes, run twice per pin at seed 1701, on Godot 4.3 and
  4.7.2; mapped `retry`, `status_nudge` and `status_nudge_transitions` pass.
- Mutation result: 29 targeted production mutants across `input_endpoint.gd`
  send geometry/caps/clamps, start/ACK/status/player/data fields,
  `last_sent_frame`, send/progress clocks, wrong-width admission, retry pacer
  resets, strict retry, standalone ACK reset, outbox/transition capacity
  refusal, live-state sharing and retained-row pruning; all 29 fail named
  assertions, none survives and none is equivalent.
- Coverage at seed 1701 on clean head
  `af331835ede222248598b45b9ec70e2e63b9f0f4`: both pins printed
  `coverage verified: 84/84 supported identities` (4.3 bundle SHA-256
  `07853147d876906800e7ac37d3c3f78b0a2df173f45f44c01fddbbc1bebc8978`;
  4.7.2 bundle SHA-256
  `3b9f6fb574854da6cab7d56ed812b6f4960596d58237a0f07b06251e9619d2ad`).
  Each native receipt records `input_send_retransmission` at 180 assertions in
  both fresh-process repeats per pin; native P2P printed
  `6/6 cases in 2 fresh installations`; Python coverage `18/18 cases passed`;
  the spectator model verified; `coverage.py --release` exited 1 on both
  bundles with `incomplete semantic audit blocks release coverage certification`
  (expected).
- Delivery: PR #778; final grouped qualification, merge commit and local sync
  are recorded in the machine-local session log and issue comments. The
  supported identity count stays 84/84 because this scope is a reviewed
  intentional divergence.
- Limits: the scope claims input send/retransmission and the raw-row versus RLE
  decoded-byte budget divergence only. The wider B2 semantic audit remains open
  under #13, including disconnected/epoch connect-status convergence and
  per-player serialized decode; the next narrow candidate is the #13
  disconnected/epoch connect-status convergence slice (`merge_peer_connect_status`
  freeze-frame minimum/adoption rules versus local `UNSUPPORTED_KIND`).
