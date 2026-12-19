# Retrospective: 2026-12-19 local round-trip configure gate

## Work Under Review

- Scope: fix #787, the latent unchecked local-decode latch found by the #786
  construction-preflight audit. Adds `Codec.decode_encoded`, one protected
  `_decode_local` step in `FortressHandshake`, `FortressInputEndpoint` and
  `FortressPeerSession`, and four cases (`decode_gate` plus three
  `decode_preflight` cases). The endpoint now latches `_limits`, `_local` and
  `_handshake` only after the gate succeeds.
- Trigger: #786 recorded the latent gap and filed #787 with a validator-removal
  probe; the launch queue says no ready launch task remains after #762.
- Evidence base: full four-suite runs on both pins, five targeted mutants, `make
  gate`, `make lint-source`, `make lint-gd`, `make lint-llm`, `make
  test-reference`, `make suite-inventory`, the ledger JSON check and `git diff
  --check`.
- Review status: fresh-context adversarial review requested; fix round and
  delivery evidence are recorded in the session report and issue comments.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | A configure path that stores `Codec.decode(...).message` without checking the result can latch a null local message and return `OK`. The public validators make it unreachable today; the same class existed in three configure paths. | fact | `handshake.gd`, `input_endpoint.gd`, `peer_session.gd` before the fix; #787 reproduction with the neutral-cardinality validator removed. |
| 2 | Centralizing the encode/decode gate removes the class instead of adding three copies of the check. `decode_encoded` propagates a failed encode code and returns the decode failure, so one check covers both. | technique | `protocol_codec.gd::decode_encoded`; `decode_gate` covers failed encode and corrupted bytes. |
| 3 | A fail-once subclass that overrides only the protected `_decode_local` step exercises the real public `configure` failure path with a protected decode-step seam. The endpoint case also proves the second configure succeeds, which the pre-fix endpoint could not do because it latched `_handshake` even when the decode failed. | technique | `test_handshake.gd`, `test_input_endpoint.gd`, `test_peer_session.gd` subclasses; `decode_preflight` cases. |
| 4 | Removing the peer-session check aborts the case on the null dereference the check prevents, not only a wrong return code. | fact | `mutants.json` `peer_session_ignores_gate`: `case_aborted` plus the named refusal assertion. |
| 5 | `test-changed` treats the ledger JSON change as unknown input and selects all 150 suites; the local gate therefore ran the full unit category on 4.7.2, not only the four suites. | fact | `make gate` output: `"reason": "unknown_input", "changed_count": 16, "inventory_count": 150, "selected_count": 150`; `"passed": true`. |
| 6 | The remaining `Codec.encode(...).bytes` callsites are send-path encoders over already validated state; they do not latch a caller-visible message. A codec-valid remote cap below one frame can still queue a local-limit packet above that cap at the documented `clampi(..., 1, ...)` floor; the peer rejects it and the retry repeats, which stays with the datagram-budget scope. | limit | `input_endpoint.gd` `_send_pending`/`_send_input`/`_ack`/`_encode`, `handshake.gd` `_packet`; `docs/reference/INVENTORY.md` datagram scope. |
| 7 | One `make test-reference` run failed `test_an_interrupt_survives_a_sweep_anomaly_and_still_reaps` under parallel load, while the isolated test and the full rerun passed. The failure named an unreaped `/usr/bin/python3` child in state `R` and a sweep anomaly. Do not weaken the check; treat it as a timing/load flake and re-run cleanly. | fact | First run `progress/session-787/test-reference.log`: `57 files, 1 failed`; isolated `-k` run: `OK`; clean rerun `progress/session-787/test-reference-rerun.log`: `57 files, 0 failed`, 708.6 s. |
| 8 | OpenAI review reported that an endpoint decode failure after `handshake.configure` could leave the handshake latched. The fixed code already returned before assigning `_handshake`, and the case asserts an empty status and a second configure success. The ordering is now structural: the local gate runs before the handshake object is created, so no future assignment order can recreate the report. | fact | OpenAI review on head `4ba32113`; reorder in `input_endpoint.gd`; `decode_preflight` still passes; the endpoint mutant still fails the refusal, status and reconfigure assertions. |
| 9 | The #786 audit text still said "No production change." and quoted the old 2432/2273 full-suite totals; this branch changes production and adds assertions. | fact | Adversarial review, ledger construction scope; corrected to 2438/2284, 18/20 cases, and "#786 made no production change; #787 fixed the decode gate." |
| 10 | Inserting the new helpers near the top shifted later line references in the inventory, ledger and input-exchange guide. | fact | Adversarial review; `decode_encoded` and the three `_decode_local` methods now sit at the end of their files, and the remaining `input_endpoint.gd` references are re-anchored after the configure reorder (+4 after line 73; configure is 35-110). |
| 11 | Four send-path `Codec.encode(...).bytes` callsites still ignore the encode code. They do not latch a caller-visible message, and a codec-valid remote cap below one frame makes the send path queue a local-limit packet above that cap, so the peer rejects it and the retry repeats. This stays a documented divergence, not a configure latch. | limit | Adversarial review; `handshake.gd` `_packet`, `input_endpoint.gd` `_send_input`/`_ack`/`_encode`; inventory and input-exchange now state the over-cap local-packet behavior. |
| 12 | The endpoint and peer tests did not pin the private latch fields that the inventory says stay empty until the gate passes. | fact | Adversarial review; the endpoint case now asserts `_handshake`, `_limits` and `_local` are null after refusal and set after recovery (11 assertions), and the peer case asserts `peer_ids()` is empty after refusal and populated after recovery (4 assertions). |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add the shared canonical decode gate. | `protocol_codec.gd` | `decode_gate` 16 assertions per repeat. |
| 2 | Route the three configure paths through the gate and refuse before latching. | `handshake.gd`, `input_endpoint.gd`, `peer_session.gd` | Three `decode_preflight` cases; five mutants. |
| 3 | Register the cases and document the contract. | `scripts/reference/ownership_probes.py`, `docs/reference/INVENTORY.md`, `docs/reference/parity-ledger.json`, `docs/handshake.md`, `docs/input-exchange.md`, `docs/peer-session.md` | `make suite-inventory`, ledger JSON check, docs review. |
| 4 | Record the durable lesson. | `.llm/knowledge/transport-tooling.md` | `make lint-llm`. |
| 5 | Add the public fix note. | `CHANGELOG.md` | Markdown review; no rendered-length issue. |

## Prune Ledger

- Fixed at source: the #786 "latent unchecked-result gap / filed as follow-up"
  paragraph now records the fix and the four cases. The ledger construction
  scope maps the new cases and its rationale ends with the fixed contract.
- Added: one codec case, three configure cases, one ownership registration set,
  one knowledge row, one changelog entry, one session report and this
  retrospective.
- Considered but out of scope: send-path empty-byte behavior (finding 6); a
  static test hook; a peer-session validator-regression harness; the
  `Int`/`Float`-typed `Result` access patterns outside configure.
- Verify-on-touch: the four cases, the four suites on 4.3 and 4.7.2, the
  mutation harness, `make gate`, `make test-reference` when
  `scripts/reference` changes, `make lint-source`, `make lint-gd`, `make
  lint-llm` and `git diff --check`.

## Review

The fresh-context adversarial review found three actionable documentation
findings and four advisory findings. The actionable set is fixed in one round:
the stale "No production change"/2432/2273 evidence is updated to 2438/2284 with
18/20 cases; the new helpers sit at the end of their files and the remaining
`input_endpoint.gd` line references are re-anchored; and the send-path
`Codec.encode(...).bytes` sites are recorded as a documented divergence with the
actual over-cap local-packet behavior. Two advisory findings were also taken: the
endpoint and peer cases now pin the private latch fields, and `decode_encoded`
returns a fresh failed-encode result instead of aliasing the caller's result.
The seam wording now says "protected decode-step seam, not a production flag or
static hook."

OpenAI review on head `4ba32113` reported the endpoint atomicity finding in
finding 8; the local gate now runs before `handshake.configure`, and OpenAI's
review on head `492bab64` reported 0 findings. CodeRabbit approved head
`4ba32113` and noted one knowledge/inventory sentence overstated the peer-session
case; the wording now says the peer case proves refusal and the second configure,
while the handshake and endpoint cases also assert the empty status. CodeRabbit
then reported `Review rate limited` on the current head (check run
`155878462705`: `Review rate limited`, every step skipped), so the current-head
external review is unavailable coverage rather than a clean review. Cursor
Bugbot is unavailable (on-demand usage not enabled). The mutation harness leaves
the tree byte-clean; the five mutants all fail the intended case. One endpoint
mutant row is an isolation control: the codec swallow mutant does not reach the
endpoint case because the subclass overrides the decode step, so the codec and
endpoint checks are tested independently. The first reference run hit the
`test_owned_process` flake in finding 7; the isolated and full reruns passed,
and no check was weakened.

## Outcome

- State: findings-acted; delivery in progress.
- Focused result: `decode_gate` 16 assertions and three `decode_preflight`
  cases at 6/11/4 assertions per repeat, on both 4.3 and 4.7.2.
- Mapped result: the four suites ran 69 suite-case records per fresh-process
  invocation, 0 failures, with 73,432 assertions summed across the two
  top-level runs on each pin.
- Mutation result: five targeted mutants, all fail named assertions; restore
  byte-clean.
- Gate: `make gate` exit 0 after the review reorder and the final docs pass;
  150 changed suites passed; both pins compiled.
- Reference: clean rerun 57 files, 0 failed, 708.6 s.
- Limits: send-path encoders stay outside the configure latch class (finding
  11); the owned-process flake stays recorded as a load-sensitive check rather
  than rewritten (finding 7).
