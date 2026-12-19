# Retrospective: 2026-12-19 local input submission audit

## Work Under Review

- Scope: test-only audit of the pinned `P2PSession::add_local_input` and
  `advance_frame` local-input path against the local expert `Session`, driver
  list and peer facade. Adds `test_driver.gd::local_input_admission` (126
  assertions), the ledger scope `local-input-submission`, an inventory section,
  one transport knowledge row and the ownership registration. No production
  change.
- Trigger: the remaining B2 semantic audit under #13; the launch queue has no
  ready task after #762, and no ledger scope claimed local input submission.
- Evidence base: focused and full `test_driver.gd` runs on 4.3 and 4.7.2 at
  seed 1701, ten targeted mutants, `make gate`, `make lint-source`,
  `make lint-gd`, `make lint-llm`, `make suite-inventory`, the ledger JSON
  check, `git diff --check`, and the reference suite.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Pinned `add_local_input` silently overwrites a repeated local sample; the local expert surface keeps the first sample and rejects a differing repeat with `INPUT_ALREADY_SUBMITTED`, while an identical repeat stays idempotent. The driver accepts one entry per player by collapsing identical list entries and rejecting conflicts. | fact | `p2p_session.rs:6355-6383`, tests 30245-30323; `session.gd:139-154`; `driver.gd:408-411`; case assertions. |
| 2 | Pinned stamps the current frame inside `add_local_input`; the local expert API requires the caller's `sample_frame` to equal the current frame, `Driver.step` validates the caller-provided frame, and `Driver.step_local` infers it. A stale frame after an advance is refused rather than restamped. | fact | `p2p_session.rs:6368`; `session.gd:135-136`; `driver.gd:244`; case stale-frame assertions. |
| 3 | Pinned clears staged inputs when `advance_frame` advances. The local core clears them only when the final `ADVANCE` callback completes, so the sample stays readable through validation, stalls, open-batch refusals, callback failures and recovery. | fact | `p2p_session.rs:6799`; `session.gd:649-657`; case idle-recovery, open-batch, callback-failure and SAVE boundary assertions; mapped `staged_sample` for pending recovery. |
| 4 | The peer facade is stricter than the driver: it rejects any duplicate player entry, including identical bytes, and returns `MISSING_LOCAL_INPUT` for a list longer than its local set before checking membership. The driver accepts identical duplicates and returns `INVALID_PLAYER` for a remote entry. | fact | `peer_session.gd:916-930`; `driver.gd:399-417`; existing `input_validation` and `scheduled_inputs` cases. |
| 5 | The public driver/expert `begin_advance` folds confirmation after staging; the peer captures the pinned pre-staging fold and passes it privately. With a one-frame prediction window and zero delay the driver can admit one frame earlier, but state and input order are unchanged. | fact | `session.gd:511-512,579`; `peer_session.gd:476-478,381-388`; recorded as a cadence-only divergence, not fixed. |
| 6 | Sparse local slots are queue indices, and the `ADVANCE` row packs local players in ascending roster order even when the declared local list is not ordered. | fact | `p2p_session.rs:6369-6379,30312-30322`; `session.gd:245-249`; `peer_session.gd:104-115,164-165`; case packing assertions. |
| 7 | A test that iterates `batch.next_request()` without completing the active request loops forever: the batch returns the same active request until `complete_request`. | technique | First focused run stalled at zero completed cases; the case now completes the SAVE before requesting the ADVANCE (`session.gd:797-835`). |
| 8 | The audit's fresh-context source review independently found the same overwrite/frame/release divergences plus the peer duplicate and list-shape differences. It also flagged the admission-fold difference as a suspected low-severity cadence defect; the peer already matches pinned, so the public driver divergence is recorded rather than fixed in this test-only slice. | fact | `progress/session-789-source-audit.md`; D1-D14 and S1-S3. |
| 9 | `test-changed` treats the ledger JSON change as unknown input and selects all 150 suites, so the local gate ran the full unit category rather than only the changed suite. | fact | `make gate` output: `"reason": "unknown_input", "changed_count": 5, "inventory_count": 150, "selected_count": 150`; `"passed": true`. |
| 10 | A mutant that clears staged samples when a callback fails passed the suite; the case now completes an `ADVANCE` with `callback_ok=false` and reads both staged samples after the terminal failure. | technique | `session_callback_release` mutant; `failed callback keeps the first sample` assertions. |
| 11 | A mutant that releases staged samples on the `SAVE` request passed the case; the case now asserts the samples survive `SAVE` and clear only after the final `ADVANCE`. | technique | `session_save_release` mutant; `save does not release the staged sample` assertion. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add the local-input admission case. | `tests/unit/test_driver.gd` | 126 assertions per fresh process, twice per pin. |
| 2 | Register the case in the ownership inventory. | `scripts/reference/ownership_probes.py` | `make suite-inventory`. |
| 3 | Record the pinned contract, local behavior and reviewed differences. | `docs/reference/INVENTORY.md`, `docs/reference/parity-ledger.json` | ledger JSON valid; `make lint-llm` where applicable. |
| 4 | Record the durable technique and divergence. | `.llm/knowledge/transport-tooling.md` | `make lint-llm`. |
| 5 | Write this retrospective. | `.llm/retrospectives/2026-12-19-local-input-submission.md` | Markdown review; `make lint-llm`. |

## Prune Ledger

- Fixed at source: none. The audit found no behavior that changes simulated
  input bytes, release conditions, sparse indexing or the no-partial-send
  guarantee.
- Added: one case, one ledger scope, one inventory section, one knowledge row
  and this retrospective.
- Considered but out of scope: aligning the public driver/expert admission fold
  with the peer (cadence only; the peer already matches pinned); the peer's
  duplicate/list-shape policy; the terminal `scheduled_local_input` read
  asymmetry; `step_local` count precedence; delay-raise staging.
- Verify-on-touch: the focused case and full driver suite on both pins, the
  eight mutants, `make gate`, `make test-reference` when `scripts/reference`
  changes, `make lint-source`, `make lint-gd`, `make lint-llm`,
  `make suite-inventory` and `git diff --check`.

## Outcome

- State: findings-acted.
- Follow-ups: none. The admission-fold cadence difference is recorded as a
  reviewed divergence on the non-network API; the peer path matches pinned.
