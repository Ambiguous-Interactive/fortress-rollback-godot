# Retrospective: 2026-12-18 disconnect, Goodbye and Shutdown lifecycle

## Work Under Review

- Scope: the pinned `src/network/protocol/mod.rs` disconnect, Goodbye and
  Shutdown lifecycle (`ProtocolState`/`synchronize`, `disconnect_remote`,
  `disconnect`, `queue_goodbye`, `send_goodbye_now`, `on_goodbye`,
  `handle_message`/`message_allowed_in_current_state`, and `poll` shutdown
  delay) versus local `FortressInputEndpoint`, `FortressEndpointLifecycle`,
  FRGP v3 GOODBYE codec/validation and `FortressPeerSession.close` behavior.
  Adds
  `tests/unit/test_endpoint_lifecycle.gd::disconnect_shutdown` (382 assertions)
  with real endpoint fixtures and encoded GOODBYE packets, registers it in the
  ownership inventory, adds ledger scope `disconnect-goodbye-shutdown`, maps
  existing local cases, documents contract/divergence in
  `docs/input-exchange.md` and `docs/reference/INVENTORY.md`, and appends one
  transport knowledge row. This is a test-only audit with no production
  change and no production defect found; best-effort peer-session close matches
  existing `_close_pressure`, where `BACKPRESSURE` still terminates the core.
- Trigger: the #13 B2 test-only `src/network/protocol/mod.rs` semantic-audit
  series after #782.
- Evidence base: focused and mapped runs at seed 1701 on both pins (two fresh
  processes per invocation, twice per pin), 34 targeted production mutants in
  `progress/session-783-mutants.log`, `make gate`, `make test-reference`,
  `make suite-inventory`, `make lint-source`, `make lint-llm`, inventory
  verification, and pinned `mod.rs` SHA-256
  `0e9f53032736ac9823f2ce22b59b3056ac8cc0f8667aef68c3f2cc3cd14d9e49`.
- Review status: fresh-context adversarial review found five issues; one
  authorized fix round applied all of them. Fix-delta re-review verified all
  five resolved and flagged two wording slips (INVENTORY said one microsecond
  instead of one millisecond for test 7420-7472; the knowledge row said close
  returned `TERMINATED` instead of the refusal code); both were corrected
  before commit.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Pinned `ProtocolState` (`state.rs:92-146`) has five states. `synchronize()` (`mod.rs:1538-1553`) moves only `Initializing` to `Synchronizing` and returns `InvalidRequestKind::WrongProtocolState` otherwise. Pinned tests 4217-4231 and 11202-11228 cover the transition and second-call error. | fact | `state.rs:92-146`; `mod.rs:1538-1553,4217-4231,11202-11228`. |
| 2 | `disconnect_remote()` (1480-1491) is a silent local verdict: no-op in `Disconnected`/`Shutdown`, otherwise sets `Disconnected` and `shutdown_started_at = now()`, never queues Goodbye. `disconnect()` (1493-1497) calls `queue_goodbye(0)` then `disconnect_remote()`. `queue_goodbye(reason)` (1499-1514) changes no state, returns in `Disconnected`/`Shutdown`, and queues three `MessageBody::Goodbye(Goodbye { reason })` through `queue_message`; its counters and send clock (2439-2496) are owned by the datagram scope. `send_goodbye_now` (1516-1530) snapshots `send_queue.len()`, queues, then pops and sends only newly queued messages directly on the socket, bypassing normal drain; no pinned direct unit test covers it. Tests 4845-4864, 4867-4880, 5571-5584 and 5587-5599 cover states, double-disconnect idempotence, three reason-0 packets and silence. | fact | `mod.rs:1480-1514,1516-1530,2439-2496,4845-4864,4867-4880,5571-5584,5587-5599`. |
| 3 | Pinned `poll` (1665-1810) leaves `Initializing`/`Shutdown` as no-ops, drains and clears events (1809), emits one `Event::Disconnected` from Running strictly after timeout through `disconnect_event_sent` (1792-1798), and moves `Disconnected -> Shutdown` strictly after `shutdown_delay` (1800-1806; default 5 s at `config.rs:711-724`, non-zero validation 907-916). Tests 7345-7370, 7372-7385 and 7388-7417 cover clearing, transition and equality/six-second boundaries. `on_goodbye` (2674-2679) discards the reason, emits one `Event::Goodbye` through the source-observed shared `disconnect_event_sent` latch, and changes no state or shutdown timing; test 5502-5515 covers duplicate Goodbye suppression only and 5518-5568 covers connection binding. Test 7420-7472 covers only the strict timeout threshold (polls at equality and one millisecond later for warning and disconnect, filtering one event) and stays with timeout thresholds under the running-liveness scope; the cross-event timeout/Goodbye latch is source-observed. | fact | `mod.rs:1665-1810,1792-1806,1809,2674-2679,4217,5502-5515,5518-5568,7345-7417,7420-7472`; `config.rs:715,907-916`. |
| 4 | Pinned `handle_message` (2502-2607) counts every delivered packet before Shutdown, bound connection-id, state and unbound-Goodbye filters (2512-2514; datagram scope). Shutdown ignores every body (2516-2520); nonzero bound connection-id mismatch filters (2522-2526); `message_allowed_in_current_state` (2528-2535, helper 2609-2637) admits SyncRequest/SyncReply/Goodbye and hot-join TargetAck in Initializing/Synchronizing, all bodies in Running, only SyncRequest/TargetAck in Disconnected and none in Shutdown; DropReport TargetAck stays under coordinated drop #48. Unbound Goodbye with `remote_conn_id == 0` (2537-2544) is ignored until accepted SyncReply binds (2761-2767). Admitted packets refresh `last_recv_time` and emit NetworkResumed before dispatch after interruption (2546-2554; body Goodbye 2568); receive-refresh-and-resume and protocol-event-variant-surface own liveness/resume and event representation. Tests 4883-4926, 5006-5022, 5502-5515 and 5518-5568 cover those filters. | fact | `mod.rs:2502-2607,2609-2637,4883-4926,5006-5022,5502-5515,5518-5568`. |
| 5 | Pinned Goodbye wire is `Goodbye { reason: u8 }` (`messages.rs:514-517`), body `encoded_len` 1 (823), variant mapping 1386-1387, codec discriminant 17 with one reason byte (`codec.rs:1805-1807`), round-trip fixtures 2452-2462 and 2696, property any-u8 stream 3176, and 13-byte v6 golden packet 8 header + 4 tag + 1 reason (`wire_golden_v6.rs:94-96,242`). Local FRGP v3 kind 9 (`protocol_types.gd:11-24,93`) is 44 header + 1 reason = 45 bytes (`protocol_codec.gd:172-173,247-248`), validated reason 0..255 at `protocol_validation.gd:104-105`; `test_protocol_codec.gd::golden` and `truncation` cover kind 9, while `malformed` does not patch it. | fact | `messages.rs:514-517,823,1386-1387`; `codec.rs:1805-1807,2452-2462,2696,3176`; `wire_golden_v6.rs:94-96,242`; `protocol_types.gd:11-24,93`; `protocol_codec.gd:172-173,247-248`; `protocol_validation.gd:104-105`. |
| 6 | Local endpoint is an intentional divergence: no `Disconnected`/`Shutdown` states or shutdown delay, and no protocol-level `queue_goodbye`/`send_goodbye_now`/`disconnect_remote` methods (the inherited `Object.disconnect(signal, callable)` method is unrelated). `close(now,reason=0)` requires the lifecycle to be enabled and the handshake to be running, else `WRONG_STATE`; integer reason 0..255 else `INVALID_ARGUMENT`; it queues exactly three 45-byte FRGP GOODBYEs with local identity, sets `terminated`, publishes `disconnected { reason:int }`, advances clock, refreshes send clock on commit, and returns real outbox `BACKPRESSURE` while committing terminal state/event. Null or `enabled=false` lifecycle options store no lifecycle with 20-key standalone status lacking all 13 lifecycle keys. Receive order is gate (BUSY/WRONG_STATE/TERMINATED/clock), sender type/identity, decode, header session/sender, sync routing, zero/bound connection, input shape, lifecycle-disabled `UNSUPPORTED_KIND`, then state branch (initializing `WRONG_STATE`, synchronizing discard OK, mismatch `WRONG_STATE`, terminated `TERMINATED` from gate). Running `endpoint_lifecycle.gd:78-129` calls `received` first, then Goodbye sets terminated and integer reason with no reply; timeout (`45-68`) sets terminated and string `"timeout"` immediately with no delay/Goodbye. | fact | `input_endpoint.gd:35-106,162-216,312-323,390-399,577-587,590-612,684-699`; `endpoint_lifecycle.gd:45-75,78-129`. |
| 7 | `FortressPeerSession.close` (`peer_session.gd:757-784`) validates gate and integer reason 0..255 before iterating open links: lifecycle-enabled running links queue three caller-reason Goodbyes and return actual pressure/refusal codes, while lifecycle-disabled/non-running links return `WRONG_STATE` with no Goodbye; the session records the last non-OK code, collects local events with `local_close=true` (`peer_session.gd:1042-1071`, local-close branch 1056-1061), still terminates the core with `Types.Code.TERMINATED` as a best-effort halt, and returns the last non-OK endpoint refusal code (`OK` only when every open link accepted); it finishes a pending manual batch or calls `_terminate_links`. `_terminate_links` (`peer_session.gd:1244-1259`) runs once, sends reason 255 to still-running endpoints and records `goodbye_backpressure`. Mapped `test_peer_lifecycle.gd::close` (174-187), `_close_pressure` (233-308) and `_disconnect_during_rollback` (`tests/unit/test_peer_lifecycle.gd:864-889`) cover explicit close/pressure/rollback. The new case pins lifecycle-enabled running close invalid-clock/reason preservation, successful close with three reason-7 Goodbyes and repeated `TERMINATED`; lifecycle-disabled 2-peer close returning `WRONG_STATE` while still terminating with no Goodbyes; and three-peer HALT timeout reason 255. | fact | `peer_session.gd:757-784,1042-1071,1244-1259`; `tests/unit/test_peer_lifecycle.gd:864-889`; `tests/unit/test_endpoint_lifecycle.gd::disconnect_shutdown`; mapped suites `test_endpoint_lifecycle.gd`, `test_protocol_events.gd`, `test_peer_lifecycle.gd`, `test_protocol_codec.gd`. |
| 8 | Thirty-four targeted production mutants across `input_endpoint.gd`, `endpoint_lifecycle.gd`, `protocol_codec.gd`, `protocol_validation.gd` and `peer_session.gd` each fail named assertions (`TOTAL 34 SURVIVED/0`), restore clean, and cover close guard/order/reason/count/event/clock/kind, receive sender/identity/kind/mismatch/commit/gate, explicit `enabled=false` lifecycle configuration, Goodbye/timeout lifecycle branches, codec width/value, validation bounds, session reason 255/guard and peer close invalid-clock/reason preservation checks. Two aliases are recorded equivalent, not counted: unreachable inner lifecycle-disabled dispatch guard at `input_endpoint.gd:205-207` (line 196 already rejects Goodbye before state branch) and signed 1-byte reader flag at `protocol_codec.gd:248` (same `get_u8` path). No production file changed and no production defect was found; best-effort close matches existing `_close_pressure`, where `BACKPRESSURE` still terminates the core. The 382-assertion `disconnect_shutdown` case pins wire, close, method set, explicit disabled options/status keys, receive, state gates, timeout/no-shutdown-window, peer-session close validation/best-effort refusal and session termination; focused passes 382 assertions and mapped 38 suite-case records total 11694 assertions per repeat across both pins twice at seed 1701. | fact | `progress/session-783-mutants.py`; `progress/session-783-mutants.log` `EQUIVALENT (not counted)` and `TOTAL 34 SURVIVED/0`. |
| 9 | Adversarial review fix round: (1) corrected `FortressPeerSession.close` to document and pin best-effort behavior: enabled running links queue three Goodbyes with caller reason and actual codes; disabled/non-running links return `WRONG_STATE` with no Goodbye while the core still terminates and returns the refusal code; (2) corrected inherited `Object.disconnect(signal, callable)` wording from signal to method and pinned `has_method("disconnect")` true vs pinned-specific methods false; (3) narrowed test 7420-7472 to strict timeout threshold only and marked shared timeout/Goodbye latch source-observed; (4) corrected `_terminate_links` to 1244-1259, `_collect_events` to 1042-1071/1056-1061, and `_disconnect_during_rollback` to 864-889; (5) added explicit `enabled=false` coverage/status keys and lifecycle-enabled peer close invalid-clock/reason preservation plus success/repeated-close assertions, with new mutants for line 80 and peer reason type/range checks. Counts updated everywhere to 382 assertions, 11694 mapped assertions, 34 mutants. | fix | Test 382 assertions; `progress/session-783-mutants.log` `TOTAL 34 SURVIVED/0`; updated INVENTORY/input-exchange/ledger/knowledge/report. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add `disconnect_shutdown` with real endpoint fixtures, exact 45-byte FRGP v3 GOODBYE packets, state/lifecycle/clock/reason precedence, method set, explicit `enabled=false` coverage/status keys, receive admission, resume ordering, timeout/no-shutdown-delay, peer-session close validation/best-effort refusal and three-peer reason-255 session termination. | `tests/unit/test_endpoint_lifecycle.gd` | 382 assertions per repeat, two fresh processes, both pins twice at seed 1701. |
| 2 | Register the new case in ownership inventory. | `scripts/reference/ownership_probes.py` | `make suite-inventory`; `make gate`. |
| 3 | Record pinned five-state, disconnect/Goodbye/Shutdown, receive admission and 13-byte wire contract plus local divergence in ledger. | `docs/reference/parity-ledger.json` scope `disconnect-goodbye-shutdown` | `python3 -m json.tool`; inventory verification. |
| 4 | Document contract, divergences, mapped cases and exact counts with cross-references. | `docs/reference/INVENTORY.md`, `docs/input-exchange.md` | `make lint-source`; `make lint-llm`; `make gate`. |
| 5 | Add durable disconnect/Goodbye audit fact. | `.llm/knowledge/transport-tooling.md` | `make lint-llm`. |
| 6 | Run 34 non-equivalent mutants and record two true equivalences separately. | `progress/session-783-mutants.py`, `progress/session-783-mutants.log` | `TOTAL 34 SURVIVED/0`, restore clean. |
| 7 | Run focused/mapped evidence, gate, reference tests, suite inventory, source/harness lint, inventory verify and diff check; write session report. | `progress/session-783-disconnect-shutdown.md` | Commands and outputs recorded there. |
| 8 | Apply all five adversarial review fixes and citation corrections in one round. | Test, docs, ledger, knowledge, retrospective, report | Focused/mapped 382 assertions and 38 records both pins twice; mutation `TOTAL 34 SURVIVED/0`; gate, reference tests, inventory verify, lints clean. |

## Prune Ledger

- Fixed at source: pinned five-state synchronize, silent remote verdict,
  split queue/send Goodbye ops, strict 5 s shutdown delay, receive state
  admission, best-effort peer-session close and source-observed shared latch
  now have one ledger scope, one inventory audit section, one contract
  divergence subsection, one assertion inventory and one knowledge checkpoint.
- Added: one registered test case and ownership entry, one ledger scope, one
  inventory section, one input-exchange subsection, one knowledge row, one
  mutant script/log, one session report and this retrospective.
- Considered but out of scope: production changes; re-claiming datagram
  counters, running timeout thresholds, receive refresh/resume ordering,
  checksum retention, protocol event representation or coordinated drop/drop
  report admission; wider B2 audit under #13.
- Verify-on-touch: focused `disconnect_shutdown` and mapped
  `test_endpoint_lifecycle.gd`, `test_protocol_events.gd`,
  `test_peer_lifecycle.gd`, `test_protocol_codec.gd` on both pins twice;
  `make suite-inventory`, `make gate`, `make test-reference`,
  `python3 scripts/reference/inventory.py`, mutation script and
  `git diff --check`.

## Review

- Fresh-context adversarial review of the initial session diff found five
  issues: (1) `FortressPeerSession.close` wording overclaimed unconditional
  Goodbye closure (best-effort close returns endpoint refusal codes such as
  `WRONG_STATE` for lifecycle-disabled/non-running links while still
  terminating the core); (2) inherited `Object.disconnect(signal, callable)`
  was called a signal instead of a method; (3) test 7420-7472 was claimed to
  exercise the shared timeout/Goodbye latch though it covers only strict
  timeout thresholds; (4) line citations for `_terminate_links`,
  `_collect_events` and `_disconnect_during_rollback` were off by one/end
  boundaries; and (5) documented `enabled=false` lifecycle validation and
  peer-session close invalid-clock/reason paths lacked assertions and mutants.
- One fix round applied all five: docs/ledger/knowledge/retrospective were
  corrected, new assertions pin lifecycle-disabled close `WRONG_STATE` with
  core termination/no Goodbyes, explicit `enabled=false` status keys, method
  set, and running peer close invalid-clock/reason preservation/success/
  repeated close; four new mutants cover line 80 and peer close reason
  type/range checks. Subagent self-check: changed lines <= 180, JSON valid,
  ledger/docs/knowledge/retrospective/report counts agree (382 focused
  assertions, 34 mutants, 2 equivalences, 38 mapped suite-case records, 11694
  mapped assertions per repeat), `git diff -- addons/` empty.
- Fix-delta re-review approved all five fixes and noted two documentation
  wording slips (INVENTORY microsecond vs millisecond; knowledge row return
  code phrasing); both corrected before commit. External review on `db34a88d`
  found only documentation wording: OpenAI flagged the retrospective's absolute
  `state.rs` link; CodeRabbit flagged unqualified resume-before-Goodbye wording
  and ambiguous return-code wording; LanguageTool flagged the "requires
  enabled" double modal in the retrospective and `input-exchange`. All were
  fixed in the follow-up docs-only commit; coordinator delivery evidence and
  merge are recorded in the session log and linked issues.

## Outcome

- State: findings-acted (fix-delta re-review approved all five fixes and two
  documentation wording slips were corrected before commit).
- Focused result: `disconnect_shutdown` passes 382 assertions per repeat in two
  fresh processes, twice per pin at seed 1701 on Godot 4.3 and 4.7.2.
- Mapped result: 38 suite-case records (11 `test_endpoint_lifecycle.gd`, 1
  `test_protocol_events.gd`, 17 `test_peer_lifecycle.gd`, 9
  `test_protocol_codec.gd`) total 11694 assertions per repeat with 0 failures
  on both pins; includes `checksum_goodbye=14`, `capacity=80`,
  `strict_timers=23`, `event_surface=252`, `close=609`, `golden=78`,
  `truncation=1137`.
- Mutation result: 34 non-equivalent production mutants across
  `input_endpoint.gd`, `endpoint_lifecycle.gd`, `protocol_codec.gd`,
  `protocol_validation.gd` and `peer_session.gd` fail named assertions; none
  survives; two true equivalent aliases are recorded separately.
- Limits: pinned lifecycle contract and local endpoint/lifecycle/session
  equivalence/divergence only; datagram counters, running timeout thresholds,
  receive resume ordering, checksum retention, event variant representation,
  coordinated drop/drop-report admission and wider B2 surfaces remain with
  their existing scopes or pending under #13. No production file changed and
  no production defect was found.
