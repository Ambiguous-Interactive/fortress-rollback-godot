# Retrospective: 2026-12-18 quality, RTT and frame-advantage

## Work Under Review

- Scope: pinned `src/network/protocol/mod.rs` `QualityReport`/`QualityReply`
  contract, ping clock and poll cadence, Running-only receive admission,
  `on_quality_report`/`on_quality_reply`, stateless RTT subtraction and
  `update_local_frame_advantage` clamping, versus local
  `FortressEndpointLifecycle`, `FortressInputEndpoint`, FRGP v3 kinds 5/6
  codec/validation and observable timing status. Adds
  `tests/unit/test_endpoint_lifecycle.gd::quality_rtt_advantage` (517
  assertions) with real encoded packets, registers it in the ownership
  inventory, adds ledger scope `quality-rtt-advantage` under
  `fortress:src/network/protocol/mod.rs`, maps existing quality/pacing/codec
  cases, documents contract/divergence in `docs/input-exchange.md` and
  `docs/reference/INVENTORY.md`, and appends one transport knowledge row. This
  is a test-only audit with no production change and no production defect
  found.
- Trigger: the #13 B2 test-only `src/network/protocol/mod.rs` semantic-audit
  series after #783.
- Evidence base: focused and mapped runs at seed 1701 on both pins (two fresh
  processes per invocation, twice per pin), 36 targeted production mutants in
  `progress/session-784-mutants.log` (2 equivalences recorded separately),
  `make gate`, `make test-reference`, `make suite-inventory`,
  `make lint-source`, `make lint-llm`, inventory verification, and pinned
  `mod.rs` SHA-256
  `0e9f53032736ac9823f2ce22b59b3056ac8cc0f8667aef68c3f2cc3cd14d9e49`.
- Review status: fresh-context adversarial review found six fixable issues.
  One authorized fix round applied all of them: removed the private production
  write from the seam=none test, added same-length wrong-kind `quality_token`
  assertions plus the matching mutant, corrected golden-fixture and pinned
  test/Kani citations, corrected lifecycle status-key wording, separated
  all-case mapped-suite totals from the nine mapped-identity subset, and
  refreshed every count and evidence file. Fix-delta re-review accepted all prior findings with no new correctness,
  security or structural defect. External review on `6030b6fc`: OpenAI
  Review reported 0 findings; CodeRabbit reported two documentation findings
  (absolute pinned-source links; imprecise regressing-clock wording), both
  fixed in a docs-only follow-up with threads replied and resolved.
  Coordinator coverage evidence, PR and merge remain recorded in the session
  log and linked issues.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Pinned `QualityReport` is `frame_advantage: i16` plus `ping: u128` and `QualityReply` is `pong: u128` (`messages.rs:178-198`), body `encoded_len` 18/16 (789-790), kind mapping 1364-1371, codec variants 4/5 read `i16`/`u128` (`codec.rs:1748-1754`). `codec.rs:2433-2450` is the 30-byte `quality_report` golden fixture; the 28-byte `quality_reply` expected bytes are constants `QUALITY_REPLY` at `wire_golden_v6.rs:41-44` (constants at 37-44); `wire_golden_v6.rs:186-192` is a fixture enum/Vec list, not golden bytes. Round-trip fixtures are 2662-2669 and arbitrary property 3146-3155. The Kani comment at `mod.rs:13010` still says `i8`; struct/codec/property establish `i16`. | fact | `messages.rs:178-198,789-790,1364-1371`; `codec.rs:1748-1754,2433-2450,2662-2669,3146-3155`; `wire_golden_v6.rs:37-44`; `mod.rs:13005-13035`. |
| 2 | Pinned `ping_epoch_base` is construction `now` (1067); `ping_millis` (1114-1124) uses `saturating_duration_since` and floored `as_millis()`, so a clock reading at construction starts at 0; a reading at or before the construction baseline saturates to 0, while a backward step above the baseline still reports positive elapsed time. Tests 9237-9248 and 9250-9267 pin zero/exact values; 9270-9286 covers only real-clock monotonic ordering. `poll` checks strict quality (1764-1769) before strict keepalive (1771-1776), so a quality send refreshes send time and suppresses keepalive. `send_quality_report` (2417-2437) sets the quality timer, stamps `ping_millis()`, clamps advantage to i16 and queues one report; `queue_message` counters/send clock (2439-2496) stay with datagram accounting. No pinned direct unit test targets the send-quality poll cadence, so that path is source-observed. | fact | `mod.rs:1067,1114-1124,1764-1776,2417-2437,2439-2496,9237-9286`. |
| 3 | Pinned `handle_message` (2502-2607) dispatches quality bodies only after `message_allowed_in_current_state` (2609-2637), which admits them only in Running; test 5091-5167 includes report and reply with no synchronizing side effects. Admitted liveness refresh/resume-before-dispatch (2546-2554) stays with `receive-refresh-and-resume`; pre-filter receive accounting test 7243-7269 stays with datagram accounting. `on_quality_report` (3168-3172) sign-extends the i16 to i32 and queues one `QualityReply` using the report ping verbatim; test 6797-6827 pins `5` and `12345`. `on_quality_reply` (3175-3181) resolves RTT statelessly as `ping_millis().saturating_sub(body.pong)`; tests 9289-9307 and 9310-9325 pin `75` ms and `u128::MAX` zero. | fact | `mod.rs:2502-2607,2609-2637,3168-3181,5091-5167,6797-6827,7243-7269,9289-9325`. |
| 4 | Pinned `update_local_frame_advantage` (1126-1159) returns void: NULL local/remote guard (1127-1130) precedes the invalid-frame `report_violation!` path (1132-1139), so invalid local with NULL remote returns silently; `(round_trip_time / 2) * fps / 1000` uses checked arithmetic and `i32::try_from` defaulting to `i32::MAX` (1144-1150); `safe_frame_add!` clamps remote frame to `Frame` max (1151-1155); result is `saturating_sub` (1158). Tests 8258-8269 and property 11987-12018 cover the NULL guards (the latter with bounded RTT), and 8272-8288 covers `u128::MAX` RTT saturation at `i32::MAX`. `update_local_frame_advantage_reports_invalid_local_frame` (5319-5333) only calls `update_local_frame_advantage(Frame::new(-2))` with no observer or assertion; the `report_violation!` error path is source-observed. Kani 12990-13002 mirrors standalone `i32::saturating_sub`, 13005-13035 mirrors the stale `i8` cast and 13039-13073 mirrors the boolean NULL guard; they are standalone mirrors, not production-call evidence, and do not establish invalid-frame reporting or RTT saturation. `network_stats`/`peer_metrics` RTT/skew gauges (1191,1195,1225-1227) stay with `quality-rtt-observation`; `average_frame_advantage` (1649-1651) and TimeSync windows stay with `fixed-size-signed-window`/pacing scope. | fact | `mod.rs:1126-1159,1161-1229,1649-1651,5319-5333,8258-8288,11987-12018,12990-13002,13005-13035,13039-13073`. |
| 5 | Local FRGP v3 is a reviewed intentional divergence: kinds 5/6 (`protocol_types.gd:11-24`); the 44-byte header includes the LE `u32` body length at 40-44 (`protocol_codec.gd:9,36`), so report body 18 (`164-166,239-241`) makes a 62-byte packet and reply body 16 (`167-168,242-243`) makes a 60-byte packet; `quality_token` (111-115) accepts only exact length/kind, and the new case pins same-length wrong-kind rejection for both tags. `protocol_validation.gd:96-99` requires 16-byte tokens and -32768..32767 advantage, rejecting else with -1/`INVALID_MESSAGE`; decode rejects malformed body lengths/token widths/trailing bytes as `INVALID_PACKET`. Local `Lifecycle.poll` (`endpoint_lifecycle.gd:45-68`) uses begin-injected origin (`30-35`), strict `>` interval (47), floored ms (51), 16-byte signed64 token with zero high half (`38-42`), i16 report clamp (54), send-clock refresh before keepalive (56-60). `input_endpoint.gd:122-159` calls it only running and commits atomically (`590-612`). | fact | `protocol_types.gd:11-24,78,90`; `protocol_codec.gd:9,36,111-115,164-168,239-243`; `protocol_validation.gd:96-99`; `endpoint_lifecycle.gd:30-68`; `input_endpoint.gd:122-159,590-612`. |
| 6 | Local receive admission (`input_endpoint.gd:162-216`) gates BUSY/WRONG_STATE/TERMINATED/nondecreasing nonnegative integer clock (`390-399`), sender type/identity, decode, header session/sender, sync routing, zero/bound connection, lifecycle-disabled `UNSUPPORTED_KIND` (196) and handshake state (`198-203`); Running quality dispatch calls `received` first (`endpoint_lifecycle.gd:78-79`: refresh receive clock, clear interrupted, `network_resumed`). Report assigns signed remote advantage and queues one verbatim-token reply (`81-85`); reply resolves stateless RTT from floored elapsed ms and low/high u64 token halves, maps nonzero high or negative signed low to zero (matching pinned saturating u128 in the representable domain), and rejects any clock rewind (`INVALID_ARGUMENT`) instead of saturating a pre-baseline reading to zero. Outbox-pressure reply refusal returns atomic `BACKPRESSURE` and retries after draining. | fact | `input_endpoint.gd:162-216,390-399`; `endpoint_lifecycle.gd:71-96`; `progress/session-784-mutants.log`. |
| 7 | Local `update_local_frame_advantage` (`input_endpoint.gd:619-633`) returns BUSY during receive callback, WRONG_STATE when lifecycle disabled/unconfigured/terminated, `INVALID_FRAME` for non-integer or out-of-range frame, and OK preserving advantage for NULL local/remote. It validates local before the NULL-remote return, so invalid local with NULL remote returns `INVALID_FRAME` where pinned returns silently. It floors `rtt/2`, multiplies by local fps and divides by 1000 with a pre-multiplication threshold saturating delta at 2147483647, clamps remote frame to 2147483647 and stores `clampi(difference, -2147483648, 2147483647)`. The final clamp and removing `reply.token.duplicate()` are observationally equivalent on reachable inputs/public boundaries; both are recorded as equivalences, not kills. Method names `send_quality_report`/`on_quality_report`/`on_quality_reply`/`ping_millis`/`network_stats` are absent while `update_local_frame_advantage` exists. This scope drives timing/clock/lifecycle keys it reads (`last_quality_us`, `last_send_us`, `last_recv_us`, `clock_origin_us`, `interrupted`, timing gauges, etc.) and checks absent `network_stats`; `disconnect_shutdown` asserts absence of the 13 lifecycle keys on lifecycle-disabled endpoints, while the enabled 33-key shape is asserted by `test_input_endpoint.gd::datagram_budget_accounting` (3838-3846), outside this scope's mapped suites. | fact | `input_endpoint.gd:619-633`; `endpoint_lifecycle.gd:84`; `test_input_endpoint.gd:3838-3846`; `progress/session-784-mutants.log` `EQUIVALENT (not counted)`. |
| 8 | The new 517-assertion `quality_rtt_advantage` case pins exact 62/60-byte packets, signed i16 extremes and rejection outside range, 16-byte token preservation/echo including full-128 values, same-length wrong-kind `quality_token` rejection, malformed token widths/body lengths/trailing bytes and atomic refusal; nonzero begin origin, strict quality timer equality/+1 us, floored millis, quality-before-keepalive suppression, independent keepalive and both i16 clamps; signed remote advantage across -32768/-1/0/1/32767 and one verbatim reply; refusal matrix for initializing, synchronizing discard, mismatched synchronizing, lifecycle-disabled running, terminated, wrong source/header identity/connection, decode failure and regressed clock; resume-before-dispatch and atomic pressure retry; RTT equality/one-ms-old/one-ms-new/future/duplicate remeasure, full 128-bit/wide/signed-low/high-low tokens, representable saturation and clock rewind rejection; BUSY/WRONG_STATE/invalid-frame/NULL guards, fps-60 RTT 32/33/34/50/99/100, i32 delta saturation, remote clamp with nonzero local frame and upper advantage bound; absent pinned methods/status keys. Focused passes 517 assertions per repeat. The three mapped suites run 38 suite-case records (12 endpoint, 17 peer, 9 codec) with all cases including unmapped ones such as `malformed`, totaling 11959 assertions per repeat (endpoint 4128, peer 5790, codec 2041) with 0 failures on both pins twice at seed 1701; the nine ledger-mapped `port_test_ids` are a subset summing 1935 assertions per repeat (endpoint 517+7+9+23+80, peer 35+49, codec 78+1137). | fact | `tests/unit/test_endpoint_lifecycle.gd::quality_rtt_advantage`; `progress/session-784-focused-*.json`; `progress/session-784-mapped-*.json`. |
| 9 | Thirty-six targeted production mutants across `endpoint_lifecycle.gd`, `input_endpoint.gd`, `protocol_codec.gd` and `protocol_validation.gd` each fail named assertions (`TOTAL 36 SURVIVED/0`; restore clean), including removal of the `packet[6] != kind` check in `quality_token` (`protocol_codec.gd:113`); two aliases are recorded equivalent, not counted (lifecycle `reply.token.duplicate()` removal and final advantage `clampi` removal). Mapped cases are `test_endpoint_lifecycle.gd::{quality_rtt_advantage, quality, pacing, strict_timers, capacity}`, `test_peer_lifecycle.gd::{statistics, pacing_aggregate}` and `test_protocol_codec.gd::{golden, truncation}`; `malformed` does not patch kinds 5/6 and is not mapped. The new ledger scope is `intentional-divergence`/`divergent`, adding no supported identity; the ledger-derived coverage supported-identity count remains 84/84. | fact | `progress/session-784-mutants.py`; `progress/session-784-mutants.log`; `docs/reference/parity-ledger.json` scope `quality-rtt-advantage`. |
| 10 | Scope limits: strict timer boundary stays with `idle-control-timers`; public RTT observation with `quality-rtt-observation`; TimeSync windows with `fixed-size-signed-window`; datagram accounting with `datagram-budget-message-accounting`; receive liveness/resume with `receive-refresh-and-resume`; pinned send-quality poll cadence is source-observed; wider B2 surfaces remain pending under #13. No production file changed and no production defect was found. | limit | Existing ledger scopes; `docs/reference/INVENTORY.md#scoped-quality-rtt-and-frame-advantage-audit`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add `quality_rtt_advantage` with real encoded packets, wire tables, same-length wrong-kind token checks, timer/clamp, receive/refusal, RTT, advantage and method-surface assertions without private production state writes. | `tests/unit/test_endpoint_lifecycle.gd` | 517 assertions per repeat, two fresh processes, both pins twice at seed 1701. |
| 2 | Register the new case in ownership inventory. | `scripts/reference/ownership_probes.py` | `make suite-inventory`; `make gate`. |
| 3 | Record pinned contract, exact golden/test/Kani citations, local divergence, mapped cases and limits. | `docs/reference/parity-ledger.json` scope `quality-rtt-advantage` | `python3 -m json.tool`; inventory verification. |
| 4 | Document contract/divergence with cross-references to peer timing and existing scope anchors. | `docs/reference/INVENTORY.md`, `docs/input-exchange.md` | `make lint-source`; `make lint-llm`; `make gate`. |
| 5 | Add durable quality/RTT/advantage audit fact. | `.llm/knowledge/transport-tooling.md` | `make lint-llm`. |
| 6 | Run 36 non-equivalent mutants and record two true equivalences separately. | `progress/session-784-mutants.py`, `progress/session-784-mutants.log` | `TOTAL 36 SURVIVED/0`, restore clean. |
| 7 | Run focused/mapped evidence, gate, reference tests, suite inventory, source/harness lint, inventory verify and diff check; write session report. | `progress/session-784-quality-rtt-advantage.md` | Commands and outputs recorded there. |
| 8 | Apply all six adversarial-review fix-round findings and refresh counts/evidence. | Test, mutant script/log, docs, ledger, knowledge, retrospective, report | Focused 517; mapped 38 records/11959 and 9 identities/1935; mutants `TOTAL 36 SURVIVED/0`; gate, reference tests, inventory verify and lints clean. |

## Prune Ledger

- Fixed at source: pinned quality wire/clock/receive/advantage contract, exact
  golden fixture citations, stale `i8` proof-comment note, source-observed
  invalid-frame violation path, standalone Kani mirror limits, local FRGP v3
  62/60-byte wire divergence, begin-injected clock origin, stateless RTT
  wide-token mapping, regressing clock rejection, invalid-before-NULL advantage
  ordering and lifecycle status-key ownership now have one ledger scope, one
  inventory audit section, one contract divergence subsection, one assertion
  inventory and one knowledge checkpoint.
- Added: one registered test case and ownership entry, one ledger scope, one
  inventory section, one input-exchange subsection, one knowledge row, one
  mutant script/log, one session report and this retrospective.
- Considered but out of scope: production changes; re-claiming `network_stats`
  RTT observation, TimeSync windows, datagram accounting, strict idle timer
  boundaries, receive liveness/resume, or wider B2 audit under #13.
- Verify-on-touch: focused `quality_rtt_advantage` and mapped
  `test_endpoint_lifecycle.gd`, `test_peer_lifecycle.gd`,
  `test_protocol_codec.gd` on both pins twice; `make suite-inventory`,
  `make gate`, `make test-reference`, `python3 scripts/reference/inventory.py`,
  mutation script and `git diff --check`.

## Review

- Fresh-context adversarial review of the initial session diff found six
  fixable issues: (1) the BUSY seam=none test mutated private production state
  (`_accept_input`) and lacked same-length wrong-kind `quality_token` assertions
  plus the matching mutant; (2) golden-fixture citations misattributed the
  28-byte reply to `codec.rs:2433-2450` and cited `wire_golden_v6.rs:186-192`
  (an enum/Vec fixture list) as golden bytes; (3) pinned
  `update_local_frame_advantage` test/Kani evidence was overstated
  (`5319-5333` installs no observer/assertion; `12990-13002`, `13005-13035` and
  `13039-13073` are standalone mirrors, not production-call evidence); (4)
  lifecycle status-key wording claimed `disconnect_shutdown` asserted
  presence/only three keys, while it asserts absence of the 13 lifecycle keys
  and the enabled 33-key shape lives in
  `test_input_endpoint.gd::datagram_budget_accounting` (3838-3846), outside the
  mapped suites; (5) mapped totals conflated all-case suite totals with the
  nine ledger-mapped `port_test_ids`; and (6) all counts needed refresh after
  the fixes (517 focused, 4128 endpoint, 11959 all mapped-suite assertions,
  1935 mapped-identity assertions, 36 mutants, ledger-derived 84/84).
- One authorized fix round applied all six: reworked the BUSY callable with a
  `WeakRef` and no private production write, added both wrong-kind
  `quality_token` assertions and
  `codec_quality_token_kind_check_removed`, corrected citations and pinned
  evidence claims in docs/ledger/knowledge, separated all-case and
  mapped-identity totals, updated the retrospective/report, and reran full
  frozen evidence. Fix-delta re-review accepted all prior findings with no new
  correctness, security or structural defect. External review on `6030b6fc`:
  OpenAI Review reported 0 findings; CodeRabbit reported two documentation
  findings (absolute pinned-source links; imprecise regressing-clock wording),
  both fixed in a docs-only follow-up with threads replied and resolved; the
  coordinator records coverage evidence, PR and merge in the session log and
  linked issues.

## Outcome

- State: findings-acted (one authorized fix round applied all six adversarial
  findings; fix-delta re-review and coordinator delivery pending).
- Focused result: `quality_rtt_advantage` passes 517 assertions per repeat in
  two fresh processes, twice per pin at seed 1701 on Godot 4.3 and 4.7.2.
- Mapped result: the three mapped suites run 38 suite-case records (12
  endpoint, 17 peer, 9 codec) with all cases including unmapped ones such as
  `malformed`, totaling 11959 assertions per repeat with 0 failures on both
  pins (endpoint 4128, peer 5790, codec 2041). The nine ledger-mapped
  `port_test_ids` are a subset totaling 1935 assertions per repeat; relevant
  cases include `quality_rtt_advantage=517`, `quality=7`, `pacing=9`,
  `strict_timers=23`, `capacity=80`, `statistics=35`, `pacing_aggregate=49`,
  `golden=78` and `truncation=1137`.
- Mutation result: 36 non-equivalent production mutants across
  `endpoint_lifecycle.gd`, `input_endpoint.gd`, `protocol_codec.gd` and
  `protocol_validation.gd` fail named assertions; none survives; two true
  equivalent aliases are recorded separately.
- Limits: pinned quality/RTT/advantage contract and local endpoint/lifecycle
  divergence only; public RTT observation, TimeSync windows, datagram
  accounting, strict timer boundaries, receive liveness/resume and wider B2
  surfaces remain with their existing scopes or pending under #13. New ledger
  scope is intentional-divergence/divergent and adds no supported identity; the
  ledger-derived supported-identity count remains 84/84; coordinator coverage
  evidence and delivery are recorded in the session log and linked issues. No
  production file changed and no production defect was found.
