# Retrospective: 2026-12-16 input frame byte shape

## Work Under Review

- Scope: the internal pinned `InputBytes` frame byte-shape contract in
  `src/network/protocol/input_bytes.rs`. Adds the
  `tests/unit/test_input_endpoint.gd::input_batch_shape` case, registers the
  case in the ownership inventory, adds the `input-frame-byte-shape` ledger
  scope, documents the local fixed-width wire in the inventory and
  `docs/input-exchange.md`, and records one transport knowledge row. This is a
  test-only audit with no production change.
- Trigger: the #44 queue named the pending input byte-shape family after #775.
- Evidence base: pinned file SHA-256
  `a0560e47e27f97cd6ccda1b54f662b36422eccab85fa4e58182c288a196ec1af`,
  22 production mutants in `progress/session-776-mutants.log`, focused runs at
  79 assertions per repeat on both pins, `make gate`, `make test-reference`,
  both-pin coverage at seed 1701.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Pinned `InputBytes` concatenates one serialized `Config::Input` per present player in ascending `PlayerHandle` order. `InputSource` requires `get` plus `serializable_len` for pre-reservation, while `InputBytes` owns the ascending-handle walk. `try_from_inputs` measures the default length once, rejects zero and per-player width mismatches, records the first non-NULL frame and warns on frame disagreement; `try_to_player_inputs_exact` is all-or-nothing with zero, divisibility, range, trailing-byte and decode errors, discards already decoded entries on `Err`, and the test-only `to_player_inputs` logs and returns an empty vector on failure. `zeroed` has structured overflow and allocation errors. | fact | Pinned `input_bytes.rs` lines 22-26, 28-65, 68, 103, 121, 161, 198, 323 and 369-378. |
| 2 | Upstream inline tests cover construction, ordering, partial maps, variable-width rejection, padded slices, length bombs, overflow, clone independence, null/max frames and large counts. Kani adds frame/bytes preservation, clone independence, slice bounds, divisibility, zero players, first non-null selection, null detection, empty input and extreme frames. The Kani module is a harness proof, not executed runtime evidence. | fact | Pinned `input_bytes.rs` tests and lines 1263-1718. |
| 3 | The local wire is fixed-width: `_read_input` requires `byte_count == frame_count * players.size() * limits.input_width`, bounded players and frames, and exactly `limits.player_count` statuses. `body_size` rechecks aggregate length, strictly increasing in-range players, start-frame overflow and a nullable ack. `input_endpoint.gd::_receive_frames` requires the exact remote roster, slices at `remote_slots * input_width`, rejects whole-packet conflicts and stages only contiguous rows. | fact | `protocol_codec.gd:292-318`; `protocol_validation.gd:74-93`; `input_endpoint.gd:477-562`. |
| 4 | The local representation is a reviewed divergence: the pinned `InputBytes` boundary stores equal-width serialized records and applies delta/RLE compression later at the packet layer, while the local wire uses raw fixed-width records and omits that separate compression; the exact aggregate check replaces per-player trailing-byte checks; frame metadata is `start_frame + index`, not `InputBytes.frame`; both implementations reject a zero-player input (pinned returns `ZeroPlayers`, while the local decoder rejects an empty packet player list and its roster bound of two is separate); and there is no partial-result API. Ascending ordering, exact partitioning, whole-batch rejection and bounded lengths are preserved. | fact | Ledger scope `input-frame-byte-shape`; `docs/reference/INVENTORY.md#scoped-input-frame-byte-shape-audit`. |
| 5 | A malformed wire shape cannot be produced through the encoder, so a decoder audit must patch a canonical packet. Asserting the 97-byte size and named offsets makes layout drift fail at the layout assertion instead of a later decode symptom. | technique | `input_batch_shape` canonical packet; `INPUT_*_OFFSET` constants. |
| 6 | The remote roster equality is checked twice in the endpoint: once in `receive` before state work and again in `_receive_frames`. A mutant that changed only one occurrence survived the patch; the recorded mutant changes both comparisons. | technique | `input_endpoint.gd:191,478`; `progress/session-776-mutants.log`. |
| 7 | Both implementations reject a zero-player input with different boundaries: pinned `try_to_player_inputs_exact(0)` returns `ZeroPlayers`, while the local decoder rejects an empty packet named-player list under its roster bound. `limits.player_count >= 2` constrains roster size, not the packet player count. | fact | Pinned `input_bytes.rs:323`; `tests/unit/test_input_endpoint.gd` zero-player packet; `protocol_codec.gd:297`; `protocol_validation.gd:81`. |
| 8 | Adversarial review found the caller-mutation assertion mutated a copy never passed to `receive`. The case now passes a mutable copy, zeroes it after the accepted call, and asserts both sink rows and received history against their pre-mutation values. | fix | `test_input_endpoint.gd` `input_batch_shape`; `progress/session-776-mutants.log`. |
| 9 | Adversarial review found status bytes 59..86 were described but not asserted. Canonical statuses now carry last_frame values -1, 7, 2147483647 and 0; the case asserts the exact 28-byte region and every decoded status count, last_frame, disconnected and epoch field. | fix | `test_input_endpoint.gd`; writer constant mutant `codec_writer_status_frame_constant`. |
| 10 | Adversarial review found the appended and truncated packets failed at the header length check before reaching their deeper guards. The case patches the header body length to 54 and 52, exercising the remaining-bytes guard at `protocol_codec.gd:72` and the truncated body path. | fix | `test_input_endpoint.gd`; mutant `codec_remaining_bytes_guard_removed`. |
| 11 | Adversarial review found malformed ACK and status fields unasserted and the zero-frame/zero-player patches structurally inconsistent. The case adds ACK -2, status flag 2 and first status last_frame -2 patches and structurally consistent 91-byte and 88-byte packets; lower bounds duplicated in `_read_input` and `body_size` are recorded as layering. | fix | `test_input_endpoint.gd`; mutants `validation_ack_frame_check_removed`, `codec_status_flag_check_removed`, `validation_status_frame_check_removed`. |
| 12 | Adversarial review found the conflict packet had a non-inert piggyback ACK and the blanket retention sentence hid sink-refusal prefix behavior. The conflict now leaves a pending local frame and ack_frame 0 untouched, and the docs distinguish all-or-nothing refusals from a sink refusal that keeps the accepted prefix, emits no ACK and terminates. | fix | `test_input_endpoint.gd`; `docs/input-exchange.md`; mutant `receive_conflict_check_removed`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add `input_batch_shape`: canonical 97-byte packet and offsets, exact 28-byte status region and decoded status fields, exact three-byte sink rows, ACK 1, progress transition, real caller mutation isolation, duplicate idempotence, conflict rejection with pending local frame and piggyback ACK untouched, encoder shape rejection, structural zero-frame/zero-player packets, and malformed ACK/status/appended/truncated decoder rejections. | `tests/unit/test_input_endpoint.gd` | 79 assertions per repeat, two fresh processes per command, two commands per pin; 22 named production mutants fail. |
| 2 | Register the case in the ownership inventory expectation. | `scripts/reference/ownership_probes.py` | `make suite-inventory`; `make test-reference`. |
| 3 | Record the pinned and local byte-shape mapping as a covered, supported scope with exact markers and review evidence. | `docs/reference/parity-ledger.json` | `python3 scripts/reference/inventory.py`; `make test-reference`. |
| 4 | Document the fixed-width rows, exact aggregate check, all-or-nothing validation refusals, sink-refusal accepted prefix, roster equality, per-frame slicing and reviewed divergence. | `docs/input-exchange.md`, `docs/reference/INVENTORY.md` | `make lint-source`; `make gate`. |
| 5 | Record the canonical-packet patch technique. | `.llm/knowledge/transport-tooling.md` | `make lint-llm`; `make test-llm` (parent Gate). |
| 6 | Correct the pinned byte-boundary wording and zero-player bound distinction after CodeRabbit review. | `docs/input-exchange.md`, `docs/reference/INVENTORY.md`, `docs/reference/parity-ledger.json`, this retrospective | `make gate`; `make lint-source`; inventory verification `python3 scripts/reference/inventory.py`; both-pin coverage `51382dd` and `0ef2d14`. |

## Prune Ledger

- Fixed at source: the input wire shape now has one canonical layout record,
  named offsets and a scoped ledger decision instead of an unstated
  fixed-width assumption.
- Added: one test case, one ledger scope, one inventory section, one input
  exchange subsection, one knowledge row and this retrospective.
- Considered but out of scope: the upstream RLE decoded-byte budget and the
  `src/network/protocol/mod.rs` input admission path. Neither is claimed by
  this scope, and both remain pending B2 work.
- Verify-on-touch: focused `input_batch_shape` on both pins, `make gate`,
  `make test-reference`, `make lint-source`, `python3
  scripts/reference/inventory.py`, and the both-pin coverage recipe.

## Review

- The adversarial review returned nine actionable findings and requested
  changes. This fix round addressed all nine: pinned legacy `to_player_inputs`
  returns an empty vector on failure; `InputSource` exposes `get` and
  `serializable_len`; caller mutation uses the receipt bytes; status bytes are
  asserted; conflict pins the pending piggyback ACK; retention wording
  distinguishes sink-refusal prefixes; appended/truncated patches reach deeper
  guards; ACK and status malformed patches exist; and zero-frame/zero-player
  packets are structurally consistent.
- Self-review confirmed the two duplicated roster checks, the writer-mutant kill
  through the exact status region, and that the five new mutants each fail a
  named assertion.
- A naive "ack before conflict" reorder is observationally equivalent because
  the uncommitted plan is discarded; the case still pins the API contract that
  no ACK is emitted and pending state is unchanged.
- Single-file lower-bound mutants for zero frame count or zero players survive
  because `_read_input` and `body_size` both enforce the bound; `_read_input` rejects
  first on the unmutated path and the structurally consistent packets exercise the
  intended guards without an incidental arithmetic mismatch.
- Fix-delta re-review on `cbee392b` returned Approve: all nine findings are
  addressed and no blocking defect was found. Two advisory wording notes
  (body-length offset and lower-bound layering) were applied in a final docs-only
  commit.
- The zero-player rejection is asserted locally with valid four-player limits and
  recorded as a shared obligation, not an untestable difference.
- OpenAI review on `e6b61257` reported 0 findings. CodeRabbit on `e6b61257`
  raised two minor documentation findings (equal-width serialization versus
  packet delta/RLE compression; zero-player input rejection versus the roster
  minimum); both were fixed in `02640826` and the threads were resolved with
  that fix commit.

## Outcome

- State: findings-acted.
- Focused result: `input_batch_shape` passes 79 assertions per repeat in two
  fresh processes, run twice per pin at seed 1701.
- Mutation result: 22 targeted production mutants across `_read_input`, the
  writer, the `body_size` `INPUT` branch and `_receive_frames`; all 22 fail named
  `input_batch_shape` assertions and none survives.
- Coverage at seed 1701 on clean documentation-fix head `02640826`:
  4.3 bundle SHA-256
  `51382dd17cade7ae5eb4fffb2895f5c5d3b18cf22180b52112cd410d01868d00`;
  4.7.2 bundle SHA-256
  `0ef2d14cf73f9c630ba67c1be6a66ba5627d5ff5c4f2d1d2bfca12fe0a25ceca`.
  Both printed `coverage verified: 83/83 supported identities`.
  Each native receipt records `input_batch_shape` at 79 assertions in both
  fresh-process repeats. `coverage.py --release` exited 1 on both pins with
  `incomplete semantic audit blocks release coverage certification`. The
  later documentation commit changes only this retrospective; the ledger and
  test are unchanged.
- Limits: the pinned RLE decoded-byte budget and the `mod.rs` input admission
  path remain pending. This scope covers the internal `InputBytes` byte shape
  and the local fixed-width wire only.
- Next narrow candidate: the remaining B2 semantic audit under #13, starting
  with the `src/network/protocol/mod.rs` input and ACK admission surfaces.
