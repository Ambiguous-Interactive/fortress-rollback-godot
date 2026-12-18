# Retrospective: 2026-12-18 datagram budget and message accounting

## Work Under Review

- Scope: the pinned `src/network/protocol/mod.rs` `queue_message` and
  `handle_message` message accounting, 1200-byte portable datagram and
  1472-byte IPv4/UDP fragmentation guards, and `PeerMetrics` snapshot
  (`src/metrics.rs`, `P2PSession::peer_metrics`) versus the local GDScript
  FRGP v3 packet cap, handshake negotiation, endpoint batch sizing and
  status/diagnostics. Adds
  `tests/unit/test_input_endpoint.gd::datagram_budget_accounting` (156
  assertions) with real 1199/1200/1471/1472-byte endpoint packets, registers
  it in the ownership inventory, adds ledger scope
  `datagram-budget-message-accounting`, documents contract/divergence in
  `docs/input-exchange.md` and `docs/reference/INVENTORY.md`, and appends one
  transport knowledge row. This is a test-only audit with no production
  change and no production defect found.
- Trigger: the #13 B2 test-only `src/network/protocol/mod.rs` semantic-audit
  series after #781.
- Evidence base: focused and mapped runs at seed 1701 on both pins (two fresh
  processes per invocation, twice per pin), 32 targeted production mutants in
  `progress/session-782-mutants.log`, `make gate`, `make test-reference`,
  `make suite-inventory`, `make lint-source`, `make lint-llm`, inventory
  verification, and pinned `mod.rs` SHA-256
  `0e9f53032736ac9823f2ce22b59b3056ac8cc0f8667aef68c3f2cc3cd14d9e49`.
- Review status: fresh-context adversarial review on the initial diff found
  five fixable issues plus citation/port-ID/boundary advisories. One fix round
  applied all of them; fix-delta re-review approved with no new defect.
  Coordinator commit, coverage, PR delivery and merge remain pending.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Pinned `mod.rs:89-93` defines `UDP_HEADER_SIZE = 28`, `PORTABLE_DATAGRAM_PAYLOAD_THRESHOLD = 1200` and `IPV4_UDP_PAYLOAD_FRAGMENTATION_THRESHOLD = 1472`. `queue_message` (2439-2496) measures full `Message::encoded_len` (8-byte header plus body, `messages.rs:756-863,899-911`, wire-exact property `codec.rs:3388-3403`), counts inclusive `>=` occurrences in saturating portability/fragmentation counters (fields 501-507, zeroed 1054-1065), emits one `Warning`/`Error` `NetworkProtocol` diagnostic per endpoint era, and always increments saturating packet/byte/per-kind accounting before pushing `send_queue`. It never rejects, truncates or fragments by size and has no state guard. Tests 7101-7143 pin 1199/1200/1471/1472 counts 3/1 and one warning/error; 7145-7166 pin portability/fragmentation saturation only. Byte/packet/per-kind/compression saturation and threshold-flag reset per era remain source-observed rather than saturated in cited tests (`metrics.rs:1582-1596` uses small counts). | fact | `mod.rs:89-93,482-507,2439-2496,7073-7166`; `messages.rs:44-49,756-863,899-911,1322-1334`; `codec.rs:3388-3403`; `metrics.rs:985-990,1582-1596`. |
| 2 | Pinned `handle_message` (2502-2607) increments saturating `packets_received`, `bytes_received` by `msg.encoded_len()` and `messages_received_by_kind` at 2505-2514 before Shutdown, connection-id, state (`message_allowed_in_current_state` closes at 2637), unbound-Goodbye filters, liveness refresh, resume or dispatch. Test 7232-7283 asserts packets/bytes/per-kind for three wrong-connection-id bodies, and after Shutdown asserts only `packets_received` for the added KeepAlive (`mod.rs:7274-7282`); bytes/kind increments for that Shutdown packet remain source-observed at 2513-2514. Test 5091-5167 covers state-drop side effects only. Liveness/resume remain shared with the reviewed receive-refresh-and-resume scope. | fact | `mod.rs:2502-2607,2609-2637,5091-5167,7232-7283`. |
| 3 | Pinned `peer_metrics()` (1205-1229) returns a 15-field `PeerMetrics` snapshot (`metrics.rs:1004-1138`: u64 bytes/packets/kind counts (23 categories)/compression/risk counters, pending output/checksum gauges, `ping_ms: u128`, remote/average frame advantage i32) valid from construction without state or elapsed-second gating. Tests 7191-7230, 7232-7283, 7286-7322 and 7325-7338 cover send/receive kinds, pre-filter receive (with the Shutdown packet-counter qualification above), compression and gauges; default zero at `metrics.rs:1599-1616`. `network_stats` (1161-1203) requires Synchronizing/Running and one whole second, adds 28-byte UDP/IP headers to `kbps_sent` and reads `send_queue_len` from `pending_output.len()`; those semantics stay owned by the reviewed pacing/network-statistics, input-send and checksum scopes. `P2PSession::peer_metrics` wraps per-handle endpoint snapshots and `P2PSession::metrics` merges SocketMetrics. | fact | `mod.rs:1161-1229,7191-7338`; `metrics.rs:800-847,950-991,1004-1138,1599-1616`; `p2p_session.rs:11655-11690,12452-12456`. |
| 4 | Local FRGP v3 is a reviewed intentional divergence: 44-byte header, `max_packet_bytes` 44..1048576 (option bound `handshake_types.gd:37`), handshake advertises local cap and lowers `remote_packet_bytes` by `min` only on accepted replies (`handshake.gd:28-35,51-65,198-208,258-270`), endpoint configure requires `60 + max(local_slots, remote_slots) + 7*player_count + max(local_width, remote_width)` (`input_endpoint.gd:48-73`), `_send_pending` batches by `min(local cap, remote)` (`428-440`), and codec encode/decode reject over-cap packets with `LIMIT_EXCEEDED` mapped to `INVALID_PACKET` at receive. No 1200/1472 warnings/counters/observer/`peer_metrics` exist. Standalone lifecycle-disabled endpoint status has 20 keys and handshake status 13 with no overlap with the 15 pinned fields; lifecycle-enabled endpoint status adds 13 lifecycle keys for 33 keys total (`endpoint_lifecycle.gd:9-35`), overlapping only `remote_frame_advantage`/`average_frame_advantage`, which stay owned by the pacing scope. Endpoint/session expose no pinned telemetry methods/properties. Session `diagnostics()` peer rows expose index/state/pending_frames/last_received_frame/last_acked_frame/round_trip_time_ms/average_frame_advantage plus dropped/departed/freeze_frame where present, and top-level schema/frame/lifecycle/reason/failure fields, frames_ahead, statistics and optional trace (`peer_session.gd:640-679`), all owned by existing contracts. | fact | `protocol_codec.gd:8-52`; `protocol_validation.gd:11-21,62-93`; `handshake_types.gd:30-41`; `handshake.gd:21-65,156-162,198-208,258-270`; `input_endpoint.gd:48-73,162-172,312-323,428-456,565-574`; `endpoint_lifecycle.gd:9-35`; `peer_session.gd:640-679`. |
| 5 | The new 156-assertion `datagram_budget_accounting` case is data-driven across real endpoint packets of 1199, 1200, 1471 and 1472 bytes in alternating local/remote cap directions, queues one extra frame so cap truncation is observable, checks exact envelope/fields, full inbound sink-map equality, cap boundaries, negotiation, atomic over-cap rejection, local- and remote-dominant 8-player configure geometry (185/186), a remote-dominant cap-190 tight-cap send proving local-slot overhead 117 over max-slot 123, accepted/rejected advertised sync caps 44/1048576 vs 43/1048577, exact standalone 20-key and lifecycle 33-key status shapes with only the two frame-advantage overlaps, and absent telemetry APIs. Thirty-two targeted production mutants across five files all fail named assertions (`TOTAL 32 SURVIVED/0`) and restore clean, including the three new remote-dominant configure/send-overhead guards. Replacing `_send_pending`'s `min(local limit, remote_packet_bytes)` with only `remote_packet_bytes` is observationally equivalent on the public boundary because handshake initializes that value to the local option and only lowers it. | fact | `tests/unit/test_input_endpoint.gd::datagram_budget_accounting`; `progress/session-782-mutants.py`; `progress/session-782-mutants.log` `EQUIVALENT (not counted)`. |
| 6 | Scope limits: this audit claims the datagram thresholds/counters, message accounting, `PeerMetrics` snapshot shape and local negotiated cap/status divergence only. `NetworkStats` kbps/queue/timing, TimeSync gauges, input compression counters, pending-checksum gauge, native/P2P oracle replay and wider B2 surfaces remain owned by their existing scopes or pending under #13. No production file changed and no production defect was found. | limit | Existing ledger scopes `scoped-pacing-and-network-statistics-audit`, `input-send-retransmission`, `checksum-report-retention-basis`; new ledger scope rationale. |
| 7 | Adversarial review fix round: added remote-dominant local/remote geometry coverage and tight-cap send fixture with three targeted mutants; narrowed Shutdown receive-accounting wording (test asserts only `packets_received` after Shutdown; bytes/kind source-observed); qualified status shape as standalone 20-key with lifecycle-enabled 33-key/two-gauge overlap and added assertions; replaced partial sink checks with full sink-map equality; qualified diagnostics peer-row/top-level wording; corrected `2609-2637`, `endpoint_lifecycle.gd:9-35`, `handshake_types.gd:37` and `max(local_slots, remote_slots)` citations; added advertised 44/1048576 accepted rows and handshake `requests`/`echoes`/`mismatch` port IDs; updated counts everywhere to 156 assertions and 32 mutants. | fix | Test 156 assertions; `progress/session-782-mutants.log` `TOTAL 32 SURVIVED/0`; updated INVENTORY/input-exchange/ledger/knowledge/report. |
| 8 | External CodeRabbit review approved the PR and recorded one out-of-diff Functional Correctness note on the packet-cap wording: a configured peer cannot advertise a cap below one frame without failing its own configure, so the 44-byte advertised boundary establishes codec validation rather than negotiation. The contract texts now qualify that configured peers enforce the narrowed cap while a non-conforming codec-valid below-one-frame advertisement can bind and hit `_send_pending`'s one-frame `clampi` floor; the test and production change are untouched. | fix | `docs/reference/INVENTORY.md`, `docs/input-exchange.md`, `docs/reference/parity-ledger.json`, `.llm/knowledge/transport-tooling.md`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add `datagram_budget_accounting` with real 1199/1200/1471/1472 endpoint packets, negotiation both directions, cap enforcement, status shapes and absent telemetry. | `tests/unit/test_input_endpoint.gd` | 156 assertions per repeat, two fresh processes, both pins twice at seed 1701. |
| 2 | Register the new case in the ownership inventory. | `scripts/reference/ownership_probes.py` | `make suite-inventory`; `make gate`. |
| 3 | Record pinned 1200/1472 inclusive guards/counters/warnings, pre-filter accounting, `PeerMetrics` shape and local cap/status divergence. | `docs/reference/parity-ledger.json` scope `datagram-budget-message-accounting` | `python3 -m json.tool`; `python3 scripts/reference/inventory.py`. |
| 4 | Document contract, untested pinned counters/warnings, local divergence and counts with cross-references to pacing/input/checksum scopes. | `docs/reference/INVENTORY.md`, `docs/input-exchange.md` | `make lint-source`; `make lint-llm`; `make gate`. |
| 5 | Add durable datagram-budget audit technique fact. | `.llm/knowledge/transport-tooling.md` | `make lint-llm`; `make test-llm`. |
| 6 | Run 32 non-equivalent mutants plus 1 recorded equivalent. | `progress/session-782-mutants.py`, `progress/session-782-mutants.log` | 32/32 named kills, `TOTAL 32 SURVIVED/0`, restore clean. |
| 7 | Run focused/mapped evidence, gate, reference tests, suite inventory, source/harness lint and inventory verify; record session log. | `progress/session-782-datagram-accounting.md` | Commands and outputs recorded there. |
| 8 | Apply all five adversarial review fixes and citation/port-ID/boundary advisories in one pass, rerun all evidence and update counts. | Test, docs, ledger, knowledge, retrospective, report | Focused/mapped 156 assertions and 43 records both pins twice; mutation `TOTAL 32 SURVIVED/0`; gate, reference tests, inventory verify, lints clean. |
| 9 | Qualify the packet-cap contract against CodeRabbit's out-of-diff finding: configured peers enforce the narrowed cap, while a codec-valid below-one-frame advertisement can bind and hit the one-frame floor. | `docs/reference/INVENTORY.md`, `docs/input-exchange.md`, `docs/reference/parity-ledger.json`, `.llm/knowledge/transport-tooling.md` | `make lint-llm`; `make lint-source`; `python3 -m json.tool`; code/test unchanged from covered head. |

## Prune Ledger

- Fixed at source: pinned message accounting, 1200/1472 inclusive guards,
  one-shot warning/alarm diagnostics, saturating risk counters, `PeerMetrics`
  field shape, local negotiated packet-cap/status divergence and both local
  and remote slot-dominance geometry now have one ledger scope, one inventory
  audit section, one contract subsection, one assertion inventory and one
  knowledge checkpoint.
- Added: one registered test case and ownership entry, one ledger scope, one
  inventory section, one input-exchange subsection, one knowledge row, one
  mutant script/log, one session report and this retrospective.
- Considered but out of scope: production changes; re-claiming `NetworkStats`
  / TimeSync gauge semantics, compression counters or checksum retention;
  native/P2P oracle replay; wider B2 audit under #13.
- Verify-on-touch: focused `datagram_budget_accounting` and mapped
  `test_input_endpoint.gd`, `test_handshake.gd`, `test_protocol_codec.gd` on
  both pins twice; `make suite-inventory`, `make gate`, `make test-reference`,
  `python3 scripts/reference/inventory.py`, mutation script and `git diff --check`.

## Review

- Fresh-context adversarial review on the initial diff found five fixable
  findings (remote-dominant geometry coverage, Shutdown receive-accounting
  overclaim, lifecycle-enabled 33-key status overlap, full inbound sink-map
  assertion, diagnostics wording) plus citation/port-ID/boundary advisories.
  One fix round addressed all of them (156 assertions, 32 mutants). The
  fix-delta re-review verified all five prior findings resolved, all
  advisories applied, and no new correctness or structural defect.
- External review: CodeRabbit approved head `a45ccc5a` with no inline threads
  and recorded one out-of-diff Functional Correctness note about configured
  peer caps versus codec-valid advertisements. The finding was accepted and
  addressed by narrowing the contract wording (Finding 8), without changing
  tests or production code. OpenAI Review reported 0 findings on
  `a45ccc5a`; check annotations were only two `.github` `app-id` deprecation
  warnings.

## Outcome

- State: findings-acted (adversarial review and fix-delta re-review approved;
  delivery evidence recorded in the session log and linked issues).
- Focused result: `datagram_budget_accounting` passes 156 assertions per
  repeat in two fresh processes, twice per pin at seed 1701 on Godot 4.3 and
  4.7.2; mapped runs pass 43 suite-case records (18 endpoint, 16 handshake, 9
  codec) on both pins with 0 failures.
- Mutation result: 32 non-equivalent production mutants across
  `protocol_codec.gd`, `protocol_validation.gd`, `handshake_types.gd`,
  `handshake.gd` and `input_endpoint.gd` fail named assertions, none survives;
  one `_send_pending` remote-only alias is recorded equivalent separately.
- Limits: datagram budget/accounting and local negotiated cap/status
  divergence only; `NetworkStats`, TimeSync, compression, checksum gauges,
  native/P2P oracle replay and wider B2 surfaces remain with their existing
  scopes or pending under #13. No production file changed and no production
  defect was found.
