# Retrospective: 2026-12-19 bounded wire codec

## Work Under Review

- Scope: pinned `src/network/codec.rs` envelope, bounded field decode, frame
  domain, stream frame decoder and diagnostic classifier, plus the
  `src/network/codec_depth.rs` recursion fence, versus local FRGP v3
  `protocol_codec.gd`/`protocol_reader.gd`/`protocol_validation.gd` and the
  endpoint's atomic decode refusal. Adds
  `tests/unit/test_protocol_codec.gd::bounded_wire_admission`, the
  `tests/fixtures/protocol/pinned_v6.json` fixture with all 23 exact v6 packets,
  ledger scopes `bounded-wire-admission` and `recursion-depth-rejection`,
  inventory and protocol documentation, and one transport knowledge row. This is
  a test-only audit with no production change and no production defect found.
- Trigger: the #13 B2 semantic-audit series after #784; this is the first codec
  source-family audit.
- Evidence base: focused and mapped runs at seed 1701 on both pins, the mutation
  harness, `make gate`, `make test-reference`, `make suite-inventory`,
  `make lint-source`, `make lint-llm`, inventory verification, and the pinned
  source hashes (`codec.rs` `541ecdd64e20e23fe21c6e7df3cc52b2f5adc03bcf88749e759ed2cb6b7ece43`,
  `codec_depth.rs` `a2c33df1a307dfa10990f01dbbc2a40f860a75c2de3f4613501aae3fceb00eb1`,
  `wire_golden_v6.rs` `7e1b97f26bfc25cd6293813ccbe936fbd6bad5dcdfdd17d1f667905961e324e9`).
- Review status: fresh-context adversarial review and complete feedback scan are
  recorded in the session log and linked issues.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Pinned `decode_message` admits exactly protocol version 6 (`src/lib.rs:308,527`; `codec.rs:1713-1721`), zero flags (`1722-1727`), a connection id that is nonzero with a nonzero low 16 bits (`1728-1733`; `src/lib.rs:310-312`), a four-byte little-endian variant (`1740`), variants 0..=22 with 10..=16 recognized and rejected when hot join is disabled (`1799-1804`) and other values unknown (`1841-1846`), and rejects every trailing byte (`1849-1854`). | fact | `codec.rs:1713-1854`; `src/lib.rs:307-312,527`. |
| 2 | Pinned variable-length fields are length-prefixed with a u64 read as usize (`read_usize`, `636-646`) and checked against the remaining packet bytes before reservation (`ensure_length_within_remaining`, `697-714`; `take_bytes` `552-566`). Input statuses use 7-byte entries and input bytes a u64 take (`772-821`); floors use 4 (`823-844`); drop prepare targets 4 and participants 2 (`909-951`); report receipts 10 (`966-1001`); backfill bytes via `take_bytes` (`1003-1029`); abort targets 4 (`1820-1827`); snapshot state 1, bridge inputs 1, bridge statuses 7, certified dropped 2 and basis events 8 with a 64-event cap and canonical sorted unique basis (`1067-1233`; `messages.rs:345,358-394`). | fact | `codec.rs:552-714,772-1233,1820-1827`; `messages.rs:345,358-394`. |
| 3 | Pinned `read_frame` accepts every nonnegative i32 through `i32::MAX`, plus only `Frame::NULL` (-1) for nullable fields (`605-618`); status, floor, drop and basis-floor fields are nullable, while checksum and basis-event floors are not (`660-668`, `823-844`, `966-1029`, `1811-1815`, `1166`, `1187-1192`, `1755-1759`). `Input.start_frame` and `ack_frame` are raw `read_i32` with no decode-time sign check (`772-821`), and the codec leaves roster/cardinality checks to the session layer. The source checks the minimum header and magic before body decode (`protocol_codec.gd:49-55,71`); the case pins the final `INVALID_PACKET`, not an order observation. | fact | `codec.rs:605-618,660-668,772-821,823-844,966-1029,1166,1187-1192,1755-1759,1811-1815`; `protocol_codec.gd:49-55,71`. |
| 4 | Pinned `DEFAULT_MAX_FRAME_LEN` is the 64 MiB rle cap (`546`), and `FrameDecoder` (`1380-1588`) uses a four-byte little-endian prefix that must be nonzero and within `1..=DEFAULT_MAX_FRAME_LEN`, reserves before copy, buffers partial prefix and payload, yields at most one message per push, requires consumed == declared, poisons until reset, finishes only between frames and reports `buffered_len`; tests cover every split, one-byte chunks, one frame per call, exact/over limit, zero length poisoning, malformed/trailing payloads and partial finish (`2183-2367`). | fact | `codec.rs:546,1380-1588,2183-2367`. |
| 5 | Pinned `MAX_BOUNDED_DECODE_LEN` is 64 MiB (`1893`), `decode_bounded` applies the byte cap plus the depth seed (`1937-1972`), and over-cap input is rejected before decode (`2016-2026`). `codec_depth.rs` defines `MAX_DECODE_DEPTH = 128` (`55`), the depth wrapper (`61-112`), per-container increments (`233-310`, `390-435`) and tests for transparency, exact limits, map/struct-variant recursion and copy-input hiding (`793-1021`). The fence exists because recursive serde state can exhaust the Rust call stack under the byte cap; the Godot state is opaque bytes with no recursive decoder. | fact | `codec.rs:1893-2026`; `codec_depth.rs:55-121,233-310,390-435,793-1021`. |
| 6 | Pinned `classify_wire_bytes` (`315-349`) is diagnostic only: legacy-unversioned suspicion, bad sentinel, unsupported version, unknown flags, else malformed, with a stable precedence pinned by `2509-2549`. It has no accepted variant; a valid v6 keepalive classifies as malformed, while a v2 fixture packet with a nonzero legacy tail reaches the version branch and classifies as unsupported version. The source comment's claim that valid v2 bytes fall through to malformed conflicts with that branch. The pinned test covers legacy, bad sentinel, version 7, flags, a one-byte packet, a sentinel-collision legacy packet and a valid v6 keepalive, not v2. | fact | `codec.rs:288-349,2509-2549`; v2 fixture `wire_golden_v2.rs:17-21`. |
| 7 | Pinned v6 exact fixtures cover 23 variants (`wire_golden_v6.rs:18-130`) and are made immutable by `every_protocol_v6_variant_has_immutable_exact_bytes` (`379-381`), with disabled hot-join recognition at `385-391`. The local source rejects at the minimum-header or `FRGP` magic check before body decode (`protocol_codec.gd:49-55,71`); the case requires every raw packet to return `INVALID_PACKET`, requires the local version fence when the magic is substituted, and no packet reaches endpoint state. The fixture records the source revision, source digest and a canonical content digest; `scripts/reference/test_pinned_v6_fixture.py` verifies the digest and compares every byte to the pinned source when available. | fact | `wire_golden_v6.rs:18-130,379-381,385-391`; `pinned_v6.json`; `test_pinned_v6_fixture.py`; `test_protocol_codec.gd::bounded_wire_admission`. |
| 8 | Local FRGP v3 is a reviewed intentional divergence: `protocol_codec.gd:8-10` fixes a 44-byte header with magic `FRGP`, little-endian version 3, kinds 1..=12, zero reserved flags, 16-byte session, 8-byte sender, 8-byte connection and a four-byte body length; `decode` (`44-76`) checks type, limits, packet cap, minimum header, magic, version, kind, flags, declared body length, expected identity, body validity and exact consumption with typed `INVALID_TYPE`/`INVALID_LIMITS`/`LIMIT_EXCEEDED`/`INVALID_PACKET`/`UNSUPPORTED_VERSION`/`UNSUPPORTED_KIND`/`IDENTITY_MISMATCH` codes. `protocol_validation.gd:62-147` owns the per-kind geometry; a lifecycle-enabled endpoint maps any decode failure to `INVALID_PACKET` before state, outbox, events or transitions change (`input_endpoint.gd:162-172`). | fact | `protocol_codec.gd:8-76`; `protocol_reader.gd:13-34`; `protocol_validation.gd:7-162`; `input_endpoint.gd:162-172`. |
| 9 | The local codec is stricter than the pinned decoder at the codec layer: non-null input start, exactly one status per roster slot, exact input data geometry and `body_size` cardinality. It has no stream framer, no diagnostic classifier and no recursive state decoder. These are reviewed divergences, not parity claims, and no mixed Rust/Godot wire compatibility is offered. | fact | `protocol_validation.gd:62-147`; `docs/protocol.md#translated-rejection-controls`. |
| 10 | Scope limits: the stream `FrameDecoder` and 64 MiB stream cap are not applicable to datagrams; `codec_depth.rs` is excluded because local state is opaque bytes; `classify_wire_bytes` has no local equivalent; snapshot and hot-join fields remain deferred. The endpoint atomicity case runs a lifecycle-enabled endpoint; the lifecycle-disabled path is covered by the existing endpoint suite. Pinned input negative start/ack acceptance is source-observed and not executed locally. The case reuses the endpoint suite's test helpers, as other suites do; the mutation harness is machine-local under `progress/`. | limit | Ledger scopes `bounded-wire-admission`, `recursion-depth-rejection`; `docs/reference/INVENTORY.md#scoped-bounded-wire-codec-audit`; `test_input_endpoint.gd` helper pattern. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add all 23 exact pinned v6 packets with provenance. | `tests/fixtures/protocol/pinned_v6.json` | Extraction check against `wire_golden_v6.rs`; source digest recorded. |
| 2 | Add the registered bounded-codec case with exact taxonomy, v6 refusal, count/frame fences, canonical re-encode and endpoint atomicity. | `tests/unit/test_protocol_codec.gd` | Focused runs on both pins; assertion counts in the session report. |
| 3 | Register the case in the ownership inventory. | `scripts/reference/ownership_probes.py` | `make suite-inventory`; `make gate`. |
| 4 | Record pinned contract, local divergence, exclusions and mapped cases. | `docs/protocol.md`, `docs/reference/INVENTORY.md`, `docs/reference/parity-ledger.json` | `python3 -m json.tool`; inventory verification; `make gate`. |
| 5 | Add the durable codec fact. | `.llm/knowledge/transport-tooling.md` | `make lint-llm`. |
| 6 | Run targeted production mutants across the codec and validation files. | `progress/session-785-mutants.py`/`.log` | `TOTAL 32 SURVIVED/0 KILLED/32 INCOMPLETE/0`; restore clean. |
| 7 | Run focused/mapped evidence, gate, reference tests, suite inventory, source/harness lint, inventory verify and diff check. | Session report | Commands and outputs recorded there. |
| 8 | Add a committed content-digest and source-comparison test for the v6 fixture. | `scripts/reference/test_pinned_v6_fixture.py` | `unittest` passes; the reference-baseline job fails closed if the pinned source is missing. |

## Prune Ledger

- Fixed at source: the codec source family had no semantic scope; its exact v6
  envelope, bounded vector reservations, frame domain, stream framer, depth fence
  and diagnostic classifier now have one ledger decision, one inventory section,
  one protocol-control table update, one fixture, one registered case and one
  knowledge checkpoint.
- Added: one fixture, one registered case, one ownership entry, one ledger scope
  for `codec.rs`, one excluded ledger scope for `codec_depth.rs`, one inventory
  section, one protocol divergence note, one knowledge row, one mutant harness,
  one session report and this retrospective.
- Considered but out of scope: production changes; re-claiming the wire fixture,
  input-byte, ACK, retransmission, datagram, quality, checksum or floor scopes;
  snapshot/hot-join field parsing; a local stream framer or diagnostic
  classifier.
- Verify-on-touch: focused `bounded_wire_admission` and the full
  `test_protocol_codec.gd` suite on both pins; `make suite-inventory`,
  `make gate`, `make test-reference`, `python3 scripts/reference/inventory.py`,
  mutation script and `git diff --check`.

## Review

- Fresh-context adversarial review findings and dispositions are recorded in the
  session log; the fix round and re-review outcome are appended there before
  delivery.

## Outcome

- State: findings-acted (exact counts and delivery evidence are appended after
  the evidence run and merge queue).
- Focused result: `bounded_wire_admission` passes on both pins at seed 1701.
- Mapped result: the full codec suite passes on both pins; the ledger maps the
  new case plus `golden`, `truncation`, `malformed` and `limits`.
- Mutation result: all counted codec mutants fail a named assertion; true
  equivalences are recorded separately.
- Limits: as in finding 10; the new codec scope is
  intentional-divergence/divergent and adds no supported identity, and the depth
  scope is excluded, so coverage remains 84/84.
