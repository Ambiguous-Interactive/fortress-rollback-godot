# Retrospective: 2026-12-15 handshake configuration agreement

## Work Under Review

- Scope: issue #13 (B2), the raw handshake configuration agreement scope after
  #767. Adds covered ledger scope `handshake-configuration-agreement`, extends
  `mismatch` and `delay_profile` in `tests/unit/test_handshake.gd`, adds the
  out-of-budget peer reply regression in `tests/unit/test_peer_session.gd`,
  and bounds local and remote handshake input delays with a shared
  `Validation.max_input_delay` helper used by `PeerSession`.
- Trigger: the #44 queue named the remaining B2 semantic scopes under #13; two
  adversarial review passes found a production defect and test gaps.
- Evidence base: eleven agreement mutants in
  `progress/session-771-mutants-baseline.log` vs `progress/session-771-mutants-green.log`,
  five budget/precedence mutants in `progress/session-771-review-mutants-baseline2.log`
  vs `progress/session-771-review-mutants-final.log`, red delay and peer logs
  in `progress/session-771-red-delay.json` and `progress/session-771-red-peer.json`,
  both-pin focused suites, coverage at seed 1701, `make gate`, and
  `make test-reference`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | A single-field mismatch case cannot catch field precedence, orientation, hexadecimal formatting or roster truncation because every field passes alone. | technique | Eleven production mutants survived the original `mismatch` case; all eleven failed named assertions after cumulative suffix fixtures with non-default local values and a three-slot roster. |
| 2 | Excluding `input_delay` from agreement equality is not enough: an unchecked remote delay can exceed the receiving core's remote-start or queue bounds on first input. | fact | Queue-128/delay-128 review reproduction reached running and terminated the core; the fixed peer test terminates at the handshake with an `input_delay` incompatibility. |
| 3 | The handshake local configuration also needs the same symmetric delay budget as `PeerSession`; otherwise a standalone endpoint can advertise a delay no receiving session can use. | fact | `delay_profile` refuses a local delay of 56 and accepts 55 under the default queue 128/prediction 8 budget; the local-budget mutant fails `local delay above budget refused`. |
| 4 | GDScript integer division truncates toward zero, so the peer budget is `(queue - 2 * prediction - 2) / 2` truncated, not mathematical floor. The capacity-9/prediction-4 budget is 0, pinned by the existing oracle contract. | fact | `scripts/oracle/p2p_contract.py:68-70` and `scripts/oracle/test_p2p.py:738` pin `(4, 9) -> 0`; the handshake boundary test accepts delay 0 and refuses 1 for that geometry. |
| 5 | The first over-budget regression used local delay 0 and no competing mismatch, so a hard-coded `ours = 0`, early-field ordering or digest ordering could survive. | technique | Three additional mutants (`delay_ours_zero`, `delay_check_first`, `delay_check_last`) survived the previous head and failed named assertions after the local-5, FPS-plus-delay and digest-plus-delay cases. |
| 6 | A new scope can map existing executed cases instead of adding a redundant case; coverage totals count port test identities, so mapping `mismatch` and `delay_profile` advances the certified total by two. | technique | Ledger scope `handshake-configuration-agreement`; coverage verified 81/81 supported identities on both pins. |
| 7 | The `test_reference` suite intermittently fails `test_an_interrupt_survives_a_sweep_anomaly_and_still_reaps` under parallel load; standalone passes and full rerun passes. | harness | `progress/session-771-test-reference-fix.log` failed at the sweep-anomaly assertion; standalone test passed in 0.014s; `progress/session-771-test-reference-fix2.log` passed 56/56 files. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add cumulative suffix mismatch fixtures with non-default local values, hex identities/bytes/digest, three-slot roster, equal-config reply, and unchanged accounting/binding assertions. | `tests/unit/test_handshake.gd` | `mismatch` 542 assertions per repeat on both pins; eleven mutants killed at named assertions. |
| 2 | Bound local and remote `input_delay` by the shared symmetric queue budget through `Validation.max_input_delay`; add boundary, precedence, orientation and peer-session regression tests. | `addons/fortress_rollback/protocol/protocol_validation.gd`, `handshake.gd`, `handshake_agreement.gd`, `core/peer_session.gd`, `tests/unit/test_handshake.gd`, `tests/unit/test_peer_session.gd` | red delay/peer tests fail before fix, green afterwards; five budget/precedence mutants killed. |
| 3 | Correct the budget wording to truncating integer division matching the peer session and oracle contract; add the capacity-9/prediction-4 geometry pin. | `docs/handshake.md`, `docs/reference/INVENTORY.md`, `docs/reference/session-configuration.md`, `.llm/knowledge/transport-tooling.md`, ledger rationale, `tests/unit/test_handshake.gd` | Oracle contract `p2p_contract.py`/`test_p2p.py`; `delay_profile` 43 assertions per repeat on both pins. |
| 4 | Record the mismatch-matrix and delay-budget lessons in the existing harness and transport knowledge tables. | `.llm/knowledge/harness-tooling.md`, `.llm/knowledge/transport-tooling.md` | `make lint-llm`, `make test-llm`. |

## Prune Ledger

- Fixed at source: `docs/handshake.md` now states that input delay equality is
  not compared, while an out-of-budget declared delay is an `input_delay`
  mismatch using truncating integer division; `docs/integration.md` documents
  the same peer budget and `docs/reference/session-configuration.md` states the
  actual truncating bound.
- Added: two knowledge rows, the covered ledger scope, and the retrospective.
- Considered but not added: a new skill; the lessons fit the existing
  harness-tooling and transport-tooling fact tables. No codec representation
  change: `test_protocol_codec.gd` intentionally accepts maximal independent
  field bounds for wire encoding and mismatch diagnosis. No floor change to the
  shared budget: the oracle contract pins GDScript truncation and the existing
  capacity-9 scenario uses its zero budget.
- Verify-on-touch: `make gate`, `make test-reference`, `make lint-llm`,
  `make test-llm`, `inventory.py`, and both-pin coverage recipe.

## Review

- Fresh-context adversarial review found three FIXABLE items on the first head
  (`d29857c6`/`b60fead7`): out-of-budget input delay terminated the core on
  first input, mismatch fixtures carried default delay/packet values and did
  not assert unchanged binding fields, and default local values plus small hex
  data left precedence/orientation/uppercase/three-slot gaps. All three were
  fixed in one round on `2434b673`.
- The fix-delta re-review found three correctness/test items: the helper and
  docs disagreed on truncating division for negative budgets, the over-budget
  fixtures did not defend orientation or precedence against local zero/default
  state, and the knowledge row overstated the exact failure threshold. All
  three were addressed by pinning truncating division in code comments, docs
  and tests, adding local-5/FPS/digest precedence fixtures, and rewording the
  knowledge row; no further sub-agent round was run.
- OpenAI Review reported 0 findings on `d29857c6`, `b60fead7` and `2434b673`.
  CodeRabbit approved `b60fead7`; later heads were rate-limited (`Review limit
  reached`, no actionable comments) under #307 and are recorded as unavailable
  coverage, not a clean review result. No inline comments or review threads
  existed.

## Outcome

- State: findings-acted
- Follow-ups: none beyond the pending PR delivery in #13/#44.
