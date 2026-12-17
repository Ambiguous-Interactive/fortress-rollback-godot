# Retrospective: 2026-12-17 floor-round admission and freshness audit

## Work Under Review

- Scope: pinned floor-round `FloorRequest`/`FloorReply` serial ordering,
  admission guards, post-prune freshness and prune detection in
  `src/network/protocol/mod.rs` versus the local GDScript wire kinds and
  endpoint refusal. Adds
  `tests/unit/test_input_endpoint.gd::floor_round_admission` (172 assertions per
  repeat), registers the case, adds the `floor-round-admission-freshness`
  ledger scope, documents the contract in `docs/input-exchange.md` and
  `docs/reference/INVENTORY.md`, and adds one transport knowledge row. This is
  a test-only audit with no production change.
- Trigger: the #13 B2 follow-up after #779 named the remaining
  `src/network/protocol/mod.rs` floor-round request/reply admission and
  freshness surfaces as the next narrow candidate.
- Evidence base: pinned `src/network/protocol/mod.rs` SHA-256
  `0e9f53032736ac9823f2ce22b59b3056ac8cc0f8667aef68c3f2cc3cd14d9e49`,
  focused runs at 172 assertions per repeat on both pins, mapped endpoint and
  codec suites (25 suite-case records, `golden=78`, `malformed=23`), 26
  production mutants, `make gate`, and both-pin coverage at seed 1701.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Pinned serial space reserves zero: `FLOOR_ROUND_SERIAL_HALF_RANGE = 1 << 31` at line 61; `floor_round_seq_is_newer` returns false for candidate 0, true for a nonzero candidate against baseline 0, and otherwise true only when the wrapping distance is nonzero and below half-range; an exact half-range distance is unordered both ways. `next_floor_round_seq` wraps `u32::MAX` to 1. Construction seeds per-slot `round_floor` to `Frame::NULL` and zeros request/reply/prune sequences; `floor_request_needed` starts false, `last_floor_request_time = now`, `pending_floor_request = None`, `floor_round_was_running = false`. | fact | Pinned `mod.rs` 61-85, 943-1031; tests 6026, 6300, 6336. |
| 2 | Pinned `handle_message` counts every delivered packet before filters, ignores all messages during Shutdown, drops a bound connection-id mismatch, and admits `FloorRequest`/`FloorReply` only in Running (other states admit only sync/goodbye or the hot-join TargetAck); admitted packets refresh `last_recv_time`, and a running endpoint after a warning emits `NetworkResumed` before dispatch. In Running `poll`, `floor_request_needed` with a strict keepalive-interval elapsed sends a sequence-numbered `FloorRequest` and refreshes its dedicated timer; issuance continues after freshness. | fact | Pinned `mod.rs` 2502-2607, 2609-2637, 1756-1762; test 7677. |
| 3 | Pinned `on_floor_request` drops zero and stores newest-serial-wins across wrap, leaving equal/older pending untouched; drain clears it. `send_floor_reply` echoes the sequence with copied floors and checks no completeness at send. `on_floor_reply` drops the whole reply with all fields untouched unless three guards pass in order: serial-newer echo than `floor_reply_seq`; solicitation (reject bootstrap seq above `floor_request_seq`; otherwise reject serial-newer than `floor_request_seq`); completeness `floors.len() >= round_floor.len()` accepting and ignoring excess entries. Accepted replies overwrite every slot and advance `floor_reply_seq`. `reset_floor_freshness` snapshots `floor_prune_seq = floor_request_seq`; `floor_round_is_fresh` is serial-newer(reply, prune); `detect_prune_transition` fires once on a running-to-pruned edge; debug/paranoid invariants report reply/prune-above-request and floor/status length drift without panicking. | fact | Pinned `mod.rs` 3189-3416; tests 5985, 6046, 6090, 6140, 6190, 6219, 6262, 6300, 6336, 6408, 6490, 5337/6463 (debug/paranoid). |
| 4 | Pinned wire `FloorRequest`/`FloorReply` bodies use 4-byte sequence and length-prefixed `Vec<Frame>`; `LEN_PREFIX = 8`, floor payload 4 for a request and `4 + 8 + len*4` for a reply, plus the 4-byte discriminant, so body lengths are 8 and `16 + 4*len`. The codec accepts any floor-vector length bounded by packet bytes, allows `Frame::NULL`, and rejects frames below -1. | fact | Pinned `messages.rs` 253-288, 766-862; `codec.rs` 823-844, 1765/1768, 3583/3609/3647, fixtures 2687-2693. |
| 5 | Local FRGP v3 preserves kinds 10/11 with u32 sequence, one-byte count and signed nullable i32 floors; validation requires exact `floors.size() == bounds.player_count` and frames in `-1..2147483647`, so short/empty/excess vectors reject as `INVALID_MESSAGE` at encode and `INVALID_PACKET` on raw decode. Local endpoint has no floor-round state, timers, freshness, prune or send/reply APIs, and exposes no floor status keys or methods. | fact | `protocol_codec.gd` 174-179, 249-257; `protocol_validation.gd` 106-116; new case assertions; `test_protocol_codec.gd::golden`/`malformed`. |
| 6 | Local endpoint admission order is gate, attributed sender, codec decode, header session/sender, sync routing, connection zero/bound check, INPUT roster/status, then kind refusal before handshake-state branching. Lifecycle-disabled floor kinds return `UNSUPPORTED_KIND` in initializing, synchronizing and running states and `TERMINATED` once terminated; wrong source/connection and malformed wire packets retain `WRONG_SOURCE`/`WRONG_CONNECTION`/`INVALID_PACKET` precedence. Lifecycle-enabled initializing returns `WRONG_STATE`; synchronizing without mismatch discards valid floor kinds with `OK` while malformed remains `INVALID_PACKET`; synchronizing with sticky mismatch returns `WRONG_STATE`; running reaches lifecycle default `UNSUPPORTED_KIND` after only uncommitted plan mutation, preserving liveness/interrupted/clock/queues/sink, then a later keepalive commits liveness and one `network_resumed`; closed endpoints return `TERMINATED`; poll never emits floor kinds. | fact | New `floor_round_admission` case; `input_endpoint.gd` 162-216, 390; `endpoint_lifecycle.gd` 127-128; mapped suites. |
| 7 | Reviewed divergence: pinned implements wrapping serial-ordered floor-round plumbing with bootstrap solicitation guard, complete-vector rewrite, excess tolerance, post-prune freshness and prune-edge detection; local preserves wire kinds 10/11 but rejects valid floor packets and has no runtime floor state. Fixed-membership support excludes N≥4 relay-floor round machinery. | fact | `docs/input-exchange.md` floor-round subsection; `docs/reference/INVENTORY.md` scoped audit; `parity-ledger.json` scope. |
| 8 | Fresh-context adversarial review found three actionable documentation defects and six advisories. The docs inverted the bootstrap solicitation guard (reject above issued request), omitted the 8-byte LEN_PREFIX and 4-byte discriminant from the pinned encoded length, and cited `FLOOR_ROUND_SERIAL_HALF_RANGE` at lines 64-86 when it is at line 61; trailing-line ranges also ran past `handle_message` and the FloorReply fixture. Advisories: the follow-up INPUT_ACK assertion did not apply an ACK to a sent frame; lifecycle synchronizing floor receipts used the same timestamp as prior state; the mutation script could count unlabelled runtime failures and one test indexed an empty mutated packet; `poll` wording overstated packets as only quality/keepalive; and repeated preservation assertions could collapse. | fix | First review; all addressed in one round (`progress/review-780-fix.diff`). |
| 9 | Fix round applied in one pass: corrected solicitation, `encoded_len` and constant/function/fixture line ranges in all three contract surfaces and wording for lifecycle poll emission; strengthened the follow-up ACK to submit frame 0, drain its packet/transition, apply the ACK and assert `last_acked_frame=0`, `pending_frames=0`; moved lifecycle-initializing, synchronizing and sticky-mismatch floor receipts to later clocks 1/2; guarded the empty floor-reply fixture with a named 57-byte assertion; mutation script requires at least one named assertion label and no runner errors; added `_assert_preserved` helper to collapse repeated snapshot checks. | fix | `progress/session-780-fix.md`; `tests/unit/test_input_endpoint.gd`; `progress/session-780-mutants.py`; focused rerun 169 assertions. |
| 10 | External review on head `4e122208` found non-monotonic supplied timestamps in the floor-refusal/precedence sequence (OpenAI major), a wrong relative `../docs/peer-session.md` link in inventory docs (CodeRabbit minor), and malformed-framing-only wrong-length decoder vectors (CodeRabbit trivial). Fixed in one push: earlier-clock checks run before monotonic 2..19 refusal/precedence/malformed/ACK calls; link is `../peer-session.md`; added framing-consistent zero-, one- and three-entry FLOOR_REPLY packets under exact roster validation; case rose 169 to 172 assertions. | fix | External review threads; `tests/unit/test_input_endpoint.gd`; `docs/reference/INVENTORY.md`; focused rerun 172 assertions. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add `floor_round_admission`: wire round-trips at sequences 0/1/4294967295 with exact 48-byte request and 57/65-byte reply packets and raw byte checks; sequence/frame/vector/truncation/trailing/negative rejects; lifecycle-disabled running/initializing/synchronizing/terminated refusals with precedence and real ACK follow-up; lifecycle-enabled state routing, atomic interrupted refusal and keepalive resume; floor-free poll cadence and absent floor status keys/methods. | `tests/unit/test_input_endpoint.gd` | 169 assertions per repeat, two fresh processes per invocation, twice per pin at seed 1701. |
| 2 | Register the case in the ownership inventory expectation. | `scripts/reference/ownership_probes.py` | `make suite-inventory`; both-pin coverage recipe. |
| 3 | Record the reviewed intentional divergence with pinned markers, exact rationale and review evidence. | `docs/reference/parity-ledger.json` | `python3 scripts/reference/inventory.py`; both-pin coverage verification. |
| 4 | Document pinned serial/admission/freshness/guard order and encoded lengths, local wire/refusal divergence, test details and counts. | `docs/input-exchange.md`, `docs/reference/INVENTORY.md` | `make lint-source`; `make gate`. |
| 5 | Record the floor-round audit lesson. | `.llm/knowledge/transport-tooling.md` | `make lint-llm`; `make test-llm`. |
| 6 | Address all review findings in one round and re-review the fix delta. | tests, docs, ledger, mutation script | Fix-delta review; 169 assertions; `TOTAL 26 SURVIVED/0`. |
| 8 | Address external review findings in one push. | tests, docs | Monotonic timestamps, corrected peer-session link, framing-consistent wrong-length decode vectors; 172 assertions. |
| 7 | Record this retrospective and link it from the knowledge row. | `.llm/retrospectives/2026-12-17-floor-round-admission.md` | `make lint-llm`; PR review. |

## Prune Ledger

- Fixed at source: floor-round request/reply admission, serial ordering,
  freshness/prune state, wire layout and local refusal now have one scoped
  parity decision, one input-exchange subsection, one inventory section and one
  assertion case instead of being implicitly absent from the protocol audit.
- Added: one test case, one ledger scope, one inventory section, one
  input-exchange subsection, one transport knowledge row, one mutation run and
  this retrospective.
- Considered but out of scope: any production change; implementing relay-floor
  topology, serial floor-round state or freshness; hot-join reactivation
  floors (#50); native backend behavior (#444).
- Verify-on-touch: focused `floor_round_admission` and mapped
  `test_input_endpoint.gd` plus `test_protocol_codec.gd` on both pins,
  `make gate`, `make lint-source`, `python3 scripts/reference/inventory.py`, and
  both-pin coverage.

## Review

- Fresh-context adversarial review found three FIXABLE documentation defects and
  six advisories, recorded as finding 8; all were addressed in one fix round
  (finding 9). Per the one-fix-round rule no further full review round was run;
  the fix-delta review verified findings 1-9 resolved and flagged one stale
  knowledge-row assertion count, corrected in follow-up commit `4e122208`.
- External review on `4e122208` found the monotonic-clock test sequence and two
  documentation/decoder-vector items, recorded as finding 10; all were fixed in
  one push and the prior threads resolved. Final-head external coverage is
  recorded in the session log and issue comments.

## Outcome

- State: findings-acted.
- Focused result: `floor_round_admission` passes 172 assertions per repeat in
  two fresh processes, twice per pin at seed 1701 on Godot 4.3 and 4.7.2;
  mapped 25 suite-case records (16 endpoint + 9 codec) pass both pins.
- Mutation result: 26 targeted production mutants across
  `input_endpoint.gd`, `endpoint_lifecycle.gd`, `protocol_codec.gd` and
  `protocol_validation.gd` fail named assertions;
  `TOTAL 26 SURVIVED/0`.
- Coverage at seed 1701 on clean head `20b3d27d`: both pins verified
  `84/84 supported identities` (4.3 bundle
  `d02ee66748517211616ebf75d808d31f1457ab382d57bf1f709dd56c43a5faf3`;
  4.7.2 bundle
  `263795bce76f121a5822332aef7bca03c6e8f2a16347fdfd4c074c6febb3dbbf`),
  with native P2P `6/6`, Python coverage `18/18`, spectator model verified and
  release mode exiting 1 for the expected incomplete semantic audit. Delivery
  results are recorded in the machine-local session log, issue #13 comment and
  launch-queue #44 session record.
- Limits: the scope claims floor-round wire preservation and local endpoint
  refusal only; relay-floor runtime machinery, freshness/prune state and
  hot-join activation remain outside fixed-membership support.
