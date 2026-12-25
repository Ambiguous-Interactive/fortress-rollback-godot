# Retrospective: 2026-12-25 protocol codec decode

## Work Under Review

- Scope: measured protocol codec decode optimization for #43; direct INPUT parsing, PackedByteArray reader, lazy Message.config; product scorecard refresh; tests and docs.
- Trigger: measured performance capability and runtime change across 4 addon/test files.
- Evidence base: `progress/session-812-codec-hot-path.md`, baseline/candidate benchmark runs on Godot 4.3 and 4.7.2, `make product-scorecard`, targeted protocol tests and `make gate`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Decoding an INPUT packet cost 3–5 times encoding it, dominated by `Message.new()` (5.2 us including 1.4 us default Config), `StreamPeerBuffer` header reads and copies (2.9 us), and a redundant `body_size()` pass (1.9–3.3 us). Direct `PackedByteArray` header and INPUT parsing plus a lazy `Message.config` cut codec p50 29–34% on both pins with identical canonical checksums. | technique / fact | `docs/experiments/session-hot-path-performance.md#protocol-codec-decode-and-lazy-message-configuration`; `progress/session-812-measure/*` |
| 2 | Making every Message byte field lazy added 50 lines and property getter/setter overhead on hot assignments and reads without improving `Message.new()` beyond the lazy Config alone. Reverting to lazy Config only kept the full measured gain. | technique | `progress/session-812-lazy-test.gd`; `progress/session-812-codec-profile.gd`: `Message.new` 4.97 us with no lazy fields, 3.63 us with lazy config, cold-field lazy variant no lower; `progress/session-812-fields-test.gd` showed slower assignment/read paths |
| 3 | Direct decode must reuse the canonical INPUT geometry rather than copy it: shared `protocol_validation.gd` predicates (`input_header_valid`, `input_players_valid`, `input_status_valid`) validate before status records or payload copies and compose `input_valid()` for encode sizing, retaining the 29–34% codec gain. Boundary tests pin start-frame overflow and existing malformed/truncation/fuzz cases cover the direct parser. | rule | `protocol_validation.gd::input_valid`; `test_protocol_codec.gd` both pins; final codec benchmark receipts |
| 4 | Public `Status` objects still allocate per slot (about 0.45 us each; 8 slots cost ~3.6 us per decode). Removing them would change the public `Array[Status]` message shape, so the allocation remains and total-allocation claims stay open. | fact / limit | `progress/session-812-codec-profile.gd`; report limits section; #43 |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Recorded the direct-decode/lazy-config finding and status allocation limit. | `.llm/knowledge/gdscript-runtime.md` | `make lint-llm`, `make test-llm` |
| 2 | Refreshed both-pin scorecard table and report with codec p50/p95 and unchanged checksums. | `docs/user-journeys.md`, `docs/experiments/session-hot-path-performance.md`, `CHANGELOG.md` | `make product-scorecard GODOT=<4.3>` and `<4.7.2>`, `make check-journeys` |
| 3 | Pinned lazy Config independence and INPUT start-frame overflow decode boundary. | `tests/unit/test_protocol_codec.gd` | protocol codec tests on both pins |

## Prune Ledger

- Retired: refreshed host scorecard figures and raised the upper observed steady-frame budget band after both-pin measurement.
- Fixed at source: one shared INPUT geometry predicate for decode and sizing; lazy Message.config stays independent per instance; no lazy byte-field layer.
- Kept: `GDScript runtime facts` as the canonical home for this measurement; no duplicate skill added.
- Verify on touch: `make lint-source`, `make lint-gd`, `make compile-gd`, `make lint-llm`, `make test-llm`, `make check-journeys`, `make product-scorecard`, `make gate`.

## Outcome

- State: findings-acted
- Follow-ups: #43 retains residual allocation separation, long-running memory-control and broader browser performance evidence; #44 queue reconciled.
