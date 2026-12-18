# Retrospective: 2026-12-18 checksum report admission and retention

## Work Under Review

- Scope: the pinned `src/network/messages.rs` `ChecksumReport` and
  `src/network/protocol/mod.rs` wire/admission/retention and basis-token
  surfaces versus the local GDScript codec, input endpoint,
  `FortressPeerChecksums` tracker and fixed-membership session termination
  path. Adds `tests/unit/test_input_endpoint.gd::checksum_report_retention`
  (220 assertions) and `tests/unit/test_peer_lifecycle.gd::checksum_invalid`
  (72 assertions), maps existing codec `golden`/`malformed`/`truncation` and
  peer-lifecycle checksum cases, registers both new cases in the ownership
  inventory, records scope `checksum-report-retention-basis` in the parity
  ledger, documents the contract/divergences in `docs/input-exchange.md`,
  `docs/reference/INVENTORY.md` and `docs/peer-lifecycle.md`, and appends one
  transport knowledge row. This is a test-only audit with no production change.
- Trigger: the #13 B2 follow-up after #780 targeted the remaining
  `src/network/protocol/mod.rs` semantic surfaces.
- Evidence base: focused and mapped runs at seed 1701 on both pins (two fresh
  processes per invocation, twice per pin), 41 targeted production mutants in
  `progress/session-781-mutants.log`, `make gate`, `make test-reference`,
  `python3 scripts/reference/inventory.py`, and pinned source SHA-256
  `0e9f53032736ac9823f2ce22b59b3056ac8cc0f8667aef68c3f2cc3cd14d9e49`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Pinned `ChecksumReport { checksum: u128, frame: Frame, basis_token: u64 }` has a 28-byte body (`16 + FRAME + 8`), variant 6 in the v6 codec, and the decoder rejects `Frame::NULL`/negative frames while accepting `0..=i32::MAX`. `basis_token` is the additive token of each frozen slot's converged boundary at or below `frame` (`0` with no frozen slot) and is required for comparable local history. | fact | `messages.rs:200-227,791`; `codec.rs:1755-1759,3630-3637,3664-3681`; `wire_golden_v6.rs:193-198`. |
| 2 | Pinned `send_checksum_report` queues through `queue_message` with no state or schedule guard, and `on_checksum_report` stores every report in parallel `pending_checksums`/`pending_checksum_basis_tokens` maps. Desync-off uses interval 1 and reports one warning (source-observed; untested at `mod.rs:6845`); saturation computes `frames_to_subtract = (max_history - 1) * interval` with saturating conversion and retains entries `>= safe_frame_sub!(body.frame, ...)`, inserts both maps, then unconditionally pops lowest frames while over the cap. `pending_checksum_basis_token` defaults to 0 for direct fixtures. Dispatch admits `ChecksumReport` only in Running; admitted Running packets refresh liveness and emit `NetworkResumed` after an interruption warning before dispatch. | fact | `mod.rs:521-529,1071-1074,1211-1228,2502-2564,2609-2636,3423-3427,3419-3464,3470-3474,3562-3574,6834,6858,6916,6975,7325,8360,11638-11733`. |
| 3 | Local FRGP v3 `CHECKSUM_REPORT` is kind 7, with a 20-byte body (`frame` non-null i32 then 16-byte checksum; 64-byte packet) and no basis-token field. `send_checksum` gates clock/lifecycle/running/frame/checksum before queueing one packet, with no event/transition/retention; `receive` checks source/session/connection/malformed before lifecycle-disabled `UNSUPPORTED_KIND` or lifecycle-enabled state gates and emits an owned `checksum_received` event in Running after liveness/resume. The endpoint has no pending-checksum or basis-token maps/status keys/methods and no desync-off warning or interval/future/conflict validation. Combined interruption and event-capacity overflow commits only terminal flags/clock and the fatal cause `[network_resumed, checksum_received]` while leaving prior committed liveness/interruption/clock and queued events unchanged. | fact | `protocol_types.gd:11-24,72-116`; `protocol_validation.gd:100-101`; `protocol_codec.gd:169-171,244-246`; `input_endpoint.gd:162-216,390-399,590-649`; `endpoint_lifecycle.gd:71-98`; `golden.json` key 7; `checksum_report_retention`. |
| 4 | Local retention/verification is `FortressPeerChecksums`: `receive` order is interval-0 OK, abandoned OK, invalid report (`frame<0`, `>2147483647`, wrong checksum width, off-grid or frame 0) failure, future above `min(2147483647, current+max_ahead)` failure, stale `frame<_floor()` OK, idempotent duplicate/conflict, capacity failure, else owned store. `scheduled` uses strict confirmed/ceiling/current bounds, capacity eviction, owned returned/local storage, and late `HISTORY_UNAVAILABLE`/`checksum_history_unavailable` with pending-rollback exemption; `sent` advances `_next` only after every peer sent `>=frame` then prunes `< _floor()`; `compare` uses strict `< min(confirmed_frame, confirmation_ceiling)`, erases/increments matches, returns owned `desync_detected` diagnostics with report retention and unchanged `verified_reports`. Every non-OK tracker result terminates the fixed-membership session through `peer_session.gd:1048-1055`, and scheduled history-unavailable terminates through `1153-1155`/`1203-1208`; `checksum_invalid` proves valid wire frame 0 and off-grid reports halt while pinned stores frame 0. | fact | `peer_checksums.gd:18-150`; `peer_session.gd:1048-1055,1153-1155,1203-1208`; `lifecycle_types.gd:21,38-40`; `peer_session.gd:176-183`; `checksum_invalid`; mapped `healthy_exchange`, `real_desync`, `checksum_conflict`, `checksum_future`, `stale_checksum`, `checksum_capacity`. |
| 5 | Default/upper-bound difference (`max_checksum_history` pinned 32, local `max_checksum_frames` 128 with options cap 4096) stays owned by the existing config-scope decision `checksum-history-default-and-upper-bound`; lifecycle event-capacity behavior stays shared with the reviewed event-surface scope. | fact | `sessions/config.rs:716,918-927`; existing ledger scopes `checksum-history-default-and-upper-bound` and `protocol-event-variant-surface`. |
| 6 | Unobservable aliases are recorded rather than claimed as killed mutants: removing `.duplicate()` in `input_endpoint.gd:647` or `endpoint_lifecycle.gd:98`, and `put_32`/`put_u32` or signed/unsigned codec frame aliases are equivalent on the validated public domain because encoding completes before return, decoding produces a fresh message and drain copies events, and validation accepts only `0..2147483647` while rejecting high-bit decode as `INVALID_PACKET`. | correction | `progress/session-781-mutants.py` `EQUIVALENT` list; `progress/session-781-mutants.log` `EQUIVALENT (not counted)`; `TOTAL 41 SURVIVED/0` counts only non-equivalent mutants. |
| 7 | First adversarial review found six findings, all addressed in one fix round: `checksum_invalid` end-to-end frame-0/off-grid terminal proof, equivalence record, corrected pinned test/range coverage (`11638-11733`, `3630-3637`, `3664-3681`, desync warning untested at comment `6845`), raised-floor precedence tests, combined interruption/overflow pin with plan-commit mutant, and direct `scheduled`/`compare` stub assertions plus six mutants. Re-review verified all six resolved and left four advisory items (tautological assertion, scheduled terminal-path docs, compare diagnostic ownership mutation, warning-test citation), all applied before commit. | fix | `tests/unit/test_input_endpoint.gd` 220 assertions; `tests/unit/test_peer_lifecycle.gd::checksum_invalid` 72; `docs/input-exchange.md`, `docs/reference/INVENTORY.md`, `docs/reference/parity-ledger.json`, `.llm/knowledge/transport-tooling.md`; mutation log. |
| 8 | CodeRabbit review found three trivial test-quality findings after the first push: split the 800-line audit into explicit codec/endpoint/tracker helpers while keeping the registered case, add valid-envelope 63/65-byte packets declaring 19/21-byte bodies, and add a drained one-slot interruption receipt proving the capacity check counts both planned events. All three were fixed in one push with `_checksum_wire_checks`/`_checksum_endpoint_checks`/`_checksum_tracker_checks` and explicit `short_checksum`; two new mutants (`codec_checksum_surplus_body_accepted`, `capacity_counts_one_planned_event`) prove the new cases; counts rose to 220 assertions and 41 mutants. | fix | `tests/unit/test_input_endpoint.gd`; `docs/input-exchange.md`; `docs/reference/INVENTORY.md`; `progress/session-781-mutants.log`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add `checksum_report_retention` covering local wire shape/ownership, send gates/queue/clocks, receive lifecycle/precedence/events/overflow, and tracker retention/scheduled/compare boundaries. | `tests/unit/test_input_endpoint.gd` | 220 assertions per repeat, two fresh processes, both pins twice at seed 1701. |
| 2 | Add `checksum_invalid` real-mesh frame-zero and off-grid termination witness. | `tests/unit/test_peer_lifecycle.gd` | 72 assertions per repeat on both pins twice; endpoint `OK`, session `TERMINATED`/`PROTOCOL_FAILED`, `invalid_checksum_report` events. |
| 3 | Register both cases in the ownership inventory. | `scripts/reference/ownership_probes.py` | `make suite-inventory`; `make gate`. |
| 4 | Record pinned/local wire, admission, retention, basis-token, terminal and equivalence contract with review evidence. | `docs/reference/parity-ledger.json` scope `checksum-report-retention-basis` | `python3 -m json.tool`; `python3 scripts/reference/inventory.py`. |
| 5 | Document the contract, precedence, overflow, scheduled/compare, counts and links. | `docs/input-exchange.md`, `docs/reference/INVENTORY.md`, `docs/peer-lifecycle.md` | `make lint-source`; `make lint-llm`; `make gate`. |
| 6 | Add the durable checksum audit technique fact. | `.llm/knowledge/transport-tooling.md` | `make lint-llm`; `make test-llm`. |
| 7 | Run 41 non-equivalent mutants plus 3 recorded equivalents. | `progress/session-781-mutants.py`, `progress/session-781-mutants.log` | 41/41 named kills, `TOTAL 41 SURVIVED/0`, restore clean. |
| 8 | Run local gate, reference tests, focused/mapped evidence and coverage recipe; record session log. | `progress/session-781-report.md`, `progress/session-781-checksum-report-retention.md` | `make gate` exit 0; `make test-reference` exit 0; coverage evidence recorded below. |

## Prune Ledger

- Fixed at source: checksum-report wire layout, endpoint send/receive
  lifecycle refusal, event-capacity combined overflow, tracker retention
  precedence, scheduled/compare boundaries and session terminal rejection now
  have one reviewed scope, one contract section, one assertion inventory and
  one checkpoint in the knowledge row instead of scattered incidental coverage.
- Added: two test cases, two ownership entries, one ledger scope, one inventory
  section, one input-exchange subsection, one peer-lifecycle cross-reference,
  one knowledge row, one mutant script/log, one session log and this
  retrospective.
- Considered but out of scope: production change; the existing config-scope
  default/upper-bound decision; event-surface queue contract; native/P2P oracle
  replay; wider B2 semantic audit under #13.
- Verify-on-touch: focused `checksum_report_retention` and mapped
  `test_protocol_codec.gd`/`test_peer_lifecycle.gd` cases on both pins twice,
  `make suite-inventory`, `make gate`, `make test-reference`,
  `python3 scripts/reference/inventory.py`.

## Review

- Fresh-context adversarial review ran on the full diff and found six findings;
  all six were resolved in one fix round with updated assertions/mutants/docs.
- Fix-delta re-review verified all six prior findings resolved and found only
  four advisory items, all applied before commit. CodeRabbit then found three
  trivial test-quality items (helper split, valid-envelope width packets,
  drained one-slot receipt) and one grammar nit; all were fixed, two mutants
  added, and counts updated to 220/41. No production file changed and no
  production defect was found.

## Outcome

- State: findings-acted.
- Focused result: `checksum_report_retention` passes 220 assertions per repeat
  and `checksum_invalid` passes 72 assertions per repeat in two fresh processes,
  run twice per pin at seed 1701 on Godot 4.3 and 4.7.2; 43 mapped suite-case
  records pass on both pins with 0 failures.
- Mutation result: 41 non-equivalent production mutants across
  `input_endpoint.gd`, `endpoint_lifecycle.gd`, `protocol_codec.gd`,
  `protocol_validation.gd` and `peer_checksums.gd` fail named assertions, none
  survives; 3 equivalent aliases are recorded separately.
- Coverage at seed 1701 on clean head `1e95bbe4`: both pins verified
  `84/84 supported identities` (4.3 bundle
  `ed01be4d40a5d04ba27211c5e62c3d69bab91fd461896cd0177b269a6c1e79bd`;
  4.7.2 bundle
  `609043c3cac341cb4b30948198ad2d14ba11efdc7840b4103d860a0873cd3181`),
  with native P2P `6/6`, Python coverage `18/18`, spectator model verified and
  release mode exiting 1 for the expected incomplete semantic audit. Delivery
  results are recorded in the machine-local session log, issue #13 comment and
  launch-queue #44 session record.
- Limits: the scope claims checksum-report wire/admission/event/tracker/session
  termination divergence only; native/P2P oracle replay and wider B2 surfaces
  remain pending under #13. The next narrow candidate is the next remaining
  `src/network/protocol/mod.rs` semantic surface. #75 retains live transport and
  lifecycle cases; #444, #452, #498, #542, #561, #612, #457 and browser/device
  items still need hosted or physical evidence.
