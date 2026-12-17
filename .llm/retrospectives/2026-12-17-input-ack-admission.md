# Retrospective: 2026-12-17 input and ACK admission

## Work Under Review

- Scope: the pinned `src/network/protocol/mod.rs` input-packet admission and
  ACK classification/application surfaces. Adds
  `tests/unit/test_input_endpoint.gd::input_ack_admission`, registers the case
  in the ownership inventory, adds the `input-ack-admission` ledger scope,
  documents the pinned and local contracts in `docs/input-exchange.md` and
  `docs/reference/INVENTORY.md`, and records one transport knowledge row.
  This is a test-only audit with no production change.
- Trigger: the #44 queue named the pending input and ACK admission surfaces
  after #776.
- Evidence base: pinned `src/network/protocol/mod.rs` SHA-256
  `0e9f53032736ac9823f2ce22b59b3056ac8cc0f8667aef68c3f2cc3cd14d9e49`,
  26 production mutants in `progress/session-777-mutants.log`, focused runs at
  236 assertions per repeat on both pins, `make gate`, `make test-reference`,
  and both-pin coverage at seed 1701.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Pinned `classify_ack_frame` ignores NULL (-1), invalid negative, stale ACKs at or below a valid `last_acked_input` floor, ACKs with no pending output, and ACKs above `pending_output.back()`. `apply_classified_ack_frame` removes every pending frame through the ACK and stores the last removed row. `on_input` classifies its piggybacked ACK once, validates status count and start frame before state changes, merges gossip before the gap check, rejects too-large gaps without staging or applying the ACK, still applies ACKs and re-ACKs high-water for a missing decode reference, and applies the ACK only after successful whole-batch decode and staging. | fact | Pinned `mod.rs` lines 1812-1902 and 2929-3166; tests at 5225, 5290, 5385, 5409, 5460, 6592, 8586, 8771 and 8805. |
| 2 | Local `_receive_frames` rejects conflicting retained rows before gossip or ACK, stages consecutive new frames, merges connected gossip using maximum `last_frame`, re-ACKs high-water on a too-large gap, clears staging on a missing mid-stream reference while applying its piggyback ACK, and records one `receive_input` transition with `gap`, `reference`, `duplicate` or `progress`. | fact | `addons/fortress_rollback/protocol/input_endpoint.gd:477-562`; `input_ack_admission` exact transition assertions. |
| 3 | Local future ACK admission is stricter than pinned: `_ack` rejects any frame above `last_sent_frame` while pinned compares against the newest queued pending output. With `max_input_frames=1`, an ACK for frame 1 is ignored until a retry transmits the unsent row, then applies. | fact | `input_endpoint.gd:459-470`; pinned `mod.rs:1846-1864`; `input_ack_admission` batch-capped fixture. |
| 4 | The local endpoint queues a cumulative re-ACK on a too-large gap; the pinned handler returns without queuing one. The local wire decoder rejects invalid ACK and status frames with `INVALID_PACKET`, while pinned `classify_ack_frame` handles any `Frame` and logs a warning. Local raw rows omit the pinned RLE decoded-byte budget and per-player serialization decode failure, and frame overflow is rejected by `protocol_validation.gd::body_size` before endpoint admission. | fact | `input_endpoint.gd:162-217,477-562`; `protocol_codec.gd:292-318`; `protocol_validation.gd:74-95`; ledger scope `input-ack-admission`. |
| 5 | Local status handling accepts only connected, zero-epoch statuses and rejects disconnected or nonzero-epoch statuses with `UNSUPPORTED_KIND`; pinned gossip also converges disconnected freeze frames downward with minimum and adoption rules. Connected gossip is monotone maximum in both. Local gameplay processing runs only while running; a synchronizing endpoint without a mismatch validates and discards an unordered gameplay packet with `OK`, and other non-running states return `WRONG_STATE`. | fact | `input_endpoint.gd:162-217,402-410`; pinned `mod.rs:2855-2913`; malformed admission table rows. |
| 6 | The malformed wire packet table must patch canonical packets because the encoder rejects invalid status counts, starts, overflow and ACK/status frames before serialization; each row carries a valid piggyback ACK 0 so a broken admission gate would consume the pending local row. Two-player packets place the statuses-count byte at offset 56 and the first status `last_frame` at offset 58, distinct from the canonical four-player offsets. | technique | `input_ack_admission` `invalid_packets` and `SINGLE_PLAYER_*` offsets; `protocol_validation.gd`; `decode` behavior in `protocol_codec.gd:44-77`. |
| 7 | Fresh-context adversarial review found seven actionable defects: the malformed table patched four-player offsets into one-player packets; missing-reference gossip used a lower value that could not kill a skipped merge; the new case omitted conflict, capacity and sink refusal atomicity and the maximum valid start boundary; retrospective citations were stale; and the docs overclaimed the running-handshake gate. All seven were fixed in one round and the case rose from 196 to 236 assertions with four new mutants. | fix | `progress/session-777-mutants.py`; `tests/unit/test_input_endpoint.gd`; compared `input_endpoint.gd` line numbers. |
| 8 | CodeRabbit found three documentation gaps on `f6bdba41`: the knowledge row did not label the local future-ACK bound versus the pinned newest-queued bound; two new links in `docs/input-exchange.md` climbed above the repository root; and the capacity-refusal wording did not distinguish recoverable non-lifecycle `BACKPRESSURE` from terminal lifecycle event-capacity exhaustion. All three were fixed. | fix | CodeRabbit review on `f6bdba41`; `docs/input-exchange.md`, `docs/reference/INVENTORY.md`, `docs/reference/parity-ledger.json`, `.llm/knowledge/transport-tooling.md`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add `input_ack_admission`: standalone NULL, malformed -2 wire, future, inclusive, stale and no-pending ACKs; piggyback ACKs on valid, duplicate, conflicting, too-large-gap and missing-reference inputs with fresh, lower and higher gossip; capacity refusal, sink refusal and unsent-frame retry fixtures; maximum valid start frame admission; seven malformed admissions preserving state, pending output, ACK floor, sink and queues. | `tests/unit/test_input_endpoint.gd` | 236 assertions per repeat, two fresh processes per command, two commands per pin; 26 named production mutants fail. |
| 2 | Register the case in the ownership inventory expectation. | `scripts/reference/ownership_probes.py` | `make suite-inventory`; `make test-reference`; coverage recipe. |
| 3 | Record the pinned and local admission mapping as a covered, supported scope with exact markers and review evidence. | `docs/reference/parity-ledger.json` | `python3 scripts/reference/inventory.py`; coverage verification. |
| 4 | Document the admission ordering, ACK bounds, exact transition dispositions, synchronizing-discard exception and reviewed divergences. | `docs/input-exchange.md`, `docs/reference/INVENTORY.md` | `make lint-source`; `make gate`. |
| 5 | Record the ACK-admission audit technique. | `.llm/knowledge/transport-tooling.md` | `make lint-llm`; `make test-llm`. |
| 6 | Correct the two-player wire offsets, fresh-gossip value and coverage gaps found by review. | `tests/unit/test_input_endpoint.gd`, `docs/reference/parity-ledger.json`, `docs/input-exchange.md`, `docs/reference/INVENTORY.md` | focused run at 236 assertions; 26 mutants killed; `make gate`. |
| 7 | Record this retrospective with corrected line citations. | `.llm/retrospectives/2026-12-17-input-ack-admission.md` | `make lint-llm`. |

## Prune Ledger

- Fixed at source: input and ACK admission now has one scoped parity decision,
  one canonical contract section and one exact assertion inventory instead of
  being covered only incidentally by loss and byte-shape cases.
- Added: one test case, one ledger scope, one inventory section, one input
  exchange subsection, one knowledge row and this retrospective.
- Considered but out of scope: the RLE decoded-byte budget, per-player
  serialized decode, disconnected freeze convergence and input send scheduling.
  These remain pending B2 work and are not claimed by this scope.
- Verify-on-touch: focused `input_ack_admission` on both pins, `make gate`,
  `make test-reference`, `make lint-source`, `python3
  scripts/reference/inventory.py`, and the both-pin coverage recipe.

## Review

- Fresh-context adversarial review ran on the uncommitted diff. Findings and
  fixes are recorded as finding 7 above. No fix-delta re-review round was run
  after the one fix round.
- OpenAI Review on `f6bdba41` reported 0 findings.
- CodeRabbit review on `f6bdba41` requested changes for three minor
  documentation findings, recorded as finding 8 above. All three are fixed in
  the follow-up commit; the threads are resolved and the stale review is
  dispositioned on the final head.
- Complete paginated feedback scan and delivery evidence are recorded in the
  session log and issue comments.

## Outcome

- State: findings-acted.
- Focused result: `input_ack_admission` passes 236 assertions per repeat in
  two fresh processes, run twice per pin at seed 1701.
- Mutation result: 26 targeted production mutants across `_ack`,
  `_receive_frames`, `receive`, `_status_code`, `_capacity` and
  `protocol_validation.gd`; all 26 fail named assertions and none survives.
- Coverage at seed 1701 on clean head `f6bdba415ec63002fe7f011ef9edb5bb93f5b18f`:
  4.3 bundle SHA-256 `73499ce2ad1cd139c1a4dcc9ce056fb9da45a42a312240436f4424ab17765d3c`;
  4.7.2 bundle SHA-256 `f6d5512136ae1f869c42f4d0b248ebc38cdb99de8d797730facc2f3bbf30a677`.
  Both printed `coverage verified: 84/84 supported identities`. Each native
  receipt records `input_ack_admission` at 236 assertions in both fresh-process
  repeats per pin; native P2P printed `6/6 cases in 2 fresh installations`,
  Python coverage `18/18 cases passed`, and the spectator model passed.
  `coverage.py --release` exited 1 with
  `incomplete semantic audit blocks release coverage certification`.
- Limits: the scope covers input packet and ACK admission only. The RLE
  decoded-byte budget and input send scheduling remain pending. #13 remains
  open for the wider B2 semantic audit.
- Next narrow candidate: the remaining B2 semantic audit under #13, starting
  with the RLE decoded-byte budget and input send/retransmission surfaces.
