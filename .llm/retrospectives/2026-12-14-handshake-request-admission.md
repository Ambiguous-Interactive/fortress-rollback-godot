# Retrospective: 2026-12-14 handshake request admission

## Work Under Review

- Scope: issue #13 (B2), the request-side slice after #765. It adds the
  `requests` case to `tests/unit/test_handshake.gd`, the
  `accepted-sync-request-admission` ledger scope, the
  `docs/reference/INVENTORY.md#raw-handshake-request-admission` section, and
  the `make suite-inventory` guard for selected-suite case declarations.
- Trigger: #765 recorded the request-side admission, wire layout and random-ID
  representation as separate scopes. The request branch had only incidental
  assertions in `roundtrips` and `mismatch`.
- Evidence base: the old-suite/new-case mutant split, both-pin coverage at
  seed 1701, `make gate`, `make test-reference`, PR #766 and the hosted Gate.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The old cases did not bind the pre-begin refusal, first-mismatch stickiness against a different later mismatch, or the already-incompatible disposition. | fact | `initializing_answers`, `nonsticky_mismatch`, `already_observed` and `later_incompatible_event` pass the old suite and fail `requests`. |
| 2 | A request path could consume a peer token, bind a compatible connection, or drop a duplicate request without failing the old suite. | fact | `request_consumes`, `bind_compatible_only` and `duplicate_request_dedup` pass the old suite and fail `requests`. |
| 3 | The old suite did not distinguish local answer fields from defaults. | fact | `answer_remote_config` and `reply_defaults` pass the old suite and fail `requests`; `request_binds_packet_limit` fails both suites. |
| 4 | The old suite could not see retry suppression with a token, timeout suppression after failure, or a refusal that queued a reply. | fact | `retry_only_with_token`, `timeout_after_failure` and `refusal_answers` pass the old suite and fail `requests`. |
| 5 | Six broader mutants fail both suites; the new case adds stronger assertions but not the first coverage of those branches. | fact | `observe_when_running`, `request_binds`, `failed_retries`, `strict_unbound_connection`, `no_answer_after_failure` and `request_binds_packet_limit` in `progress/session-766-old-vs-new.log`. |
| 6 | The new case was missing from the ownership inventory, which fails the merge-group reference tests. | fact | Adversarial review finding 1; `test_ownership_probes.py` guard failed with `requests` absent. The same miss appears in the 2026-10-24, 2026-12-02 and 2026-12-09 retrospectives. |
| 7 | The default `timeout_us = -1` made the "does not time out" assertion vacuous. | fact | Review finding 2; a hoisted timeout mutant passed the 99-assertion draft. |
| 8 | Distinct local values were needed for the answer payload, packet-limit binding and duplicate request checks. | fact | Review findings 3-6; the strengthened case passes on both pins and kills the new mutants. |
| 9 | The first 4.3 coverage attempt failed before certification because `cargo` was absent from `PATH`. | harness | `Native P2P coverage failed: [Errno 2] No such file or directory: 'cargo'`. |
| 10 | The re-review found the distinctive endpoint kept `retry_interval_us` at 200000 us, so the 1000 us poll could not retry and the retry-suppression assertion was vacuous again. | fact | `retry_only_with_token` passed all 145 assertions until the interval was set to 200 us; then it failed `failed handshake does not retry`. |
| 11 | The re-review found `suite-inventory` was not declared `.PHONY`, so a same-named path could skip the guard. | fact | `Makefile` `.PHONY` line omitted the new target; fixed in the same commit. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add typed refusal, wildcard connection, answer payload and duplicate request checks. | `test_handshake.gd` | `requests` 145 assertions per repeat on 4.3 and 4.7.2. |
| 2 | Check full accounting on admitted requests and the sticky mismatch with a later different mismatch. | `test_handshake.gd` | Eighteen mutants fail `requests`; twelve pass the old suite. |
| 3 | Set non-default local fields and a different advertised packet limit. | `test_handshake.gd` | `reply_defaults`, `answer_remote_config`, `request_binds_packet_limit`. |
| 4 | Poll past a finite timeout after failure. | `test_handshake.gd` | `timeout_after_failure`. |
| 5 | Register `requests` in the ownership inventory and run the declaration guard in `make gate` and the Gate harness job. | `ownership_probes.py`, `Makefile`, `gate.yml`, `test_workflow_tiers.py`, testing skill | `make suite-inventory`; workflow-tier self-tests. |
| 6 | Record the scope, the port's wire-identity extension and marker 2349. | ledger + INVENTORY | Inventory verified; coverage 79/79 on both pins at `042e2eca` (bundles `a0e085f5...` and `b3747aec...`). |

## Prune Ledger

- Fixed at source: no production change; the audit strengthened the observable
  checks and corrected the ledger's attribution.
- Added: one case, one ledger scope, one inventory section, one compliance
  check in the fast gate, one workflow-tier assertion and this retrospective.
  No new skill.
- Pruned: the testing skill sentence that said only the CI negative-control
  job runs the inventory gate; it now names `make suite-inventory`.
- Considered but out of scope: splitting the case into admission and running
  halves, or a shared handshake fixture across cases. The case is one scenario;
  a split would not reduce the assertions or concepts.
- Verify-on-touch: the handshake suite, `make suite-inventory`, and the
  coverage recipe with `CARGO_HOME`, `RUSTUP_HOME` and the 1.99.1 toolchain.

## Review

- Fresh-context adversarial review: ten findings on the first head, all fixed
  in one round. The findings covered the missing ownership registration,
  vacuous timeout, duplicate requests, default-valued payload checks, a later
  incompatible request, refusal atomicity, the empty state artifact and the
  ledger attribution.
- Re-review of the new diff: two findings, both correctness defects. The
  retry interval stayed at its default, making failed-handshake retry
  suppression vacuous; `suite-inventory` was missing from `.PHONY`. Both are
  fixed in the follow-up commit, and the focused mutants confirm the named
  retry and timeout assertions. No further review round was run.
- OpenAI: three heads reviewed, each `0 findings`; the last on `042e2eca`.
- CodeRabbit approved the first head with no actionable comments. It was rate
  limited on `d47cddcd` and `042e2eca` (run `7a5add42-88e5-46bd-893f-a44bea7b0510`
  on the latter); recorded as unavailable coverage on those heads.
- Cursor Bugbot reported that on-demand usage is disabled; unavailable
  coverage.

## Outcome

- State: findings-acted.
- PR #766 carries the slice; #13 stays open for the whole-source audit.
