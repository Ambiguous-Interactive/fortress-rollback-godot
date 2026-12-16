# Retrospective: 2026-12-15 handshake retry and timeout boundaries

## Work Under Review

- Scope: issue #13 (B2), the raw handshake retry and timeout boundary scope
  after #771. Adds the `timers` case to `tests/unit/test_handshake.gd`, accounts
  for it in `scripts/reference/ownership_probes.py`, adds the covered ledger
  scope `handshake-retry-timeout-boundaries`, documents the audit in
  `docs/reference/INVENTORY.md#raw-handshake-retry-and-timeout-boundaries`,
  updates the `docs/handshake.md` verification list, and adds one
  `harness-tooling` knowledge row. This is a test and source-audit slice with no
  production change.
- Trigger: the #44 queue named the remaining B2 semantic scopes under #13,
  starting with raw handshake retry and timeout boundaries.
- Evidence base: seventeen production mutants in
  `progress/session-772-mutants-green.log`, both-pin focused runs
  `progress/session-772-timers-fix-43.json` and
  `progress/session-772-timers-fix-472.json`, pinned source lines in
  `src/network/protocol/mod.rs`, `make gate`, `make test-reference`, both-pin
  coverage at seed 1701, and PR delivery.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Pinned synchronization timers are gated by both the `Synchronizing` state and an unset handshake failure, and both deadlines are strict `>`. Timeout elapsed is measured from `synchronize`, while retry elapsed is measured from the last queued packet. | fact | Pinned `poll` lines 1665-1700, `queue_message` line 2482, and regressions 4489, 4757 and 7475; `timers` asserts disabled, zero, equality and one-microsecond boundaries plus running and mismatch suppression. |
| 2 | The same poll reports a timeout before sending its retry, and a timeout is diagnostic-only. | fact | Pinned regression `handshake_trace_records_timeout_before_same_poll_retry`; the `retry_traced_before_timeout` mutant fails `timeout precedes retry`, `timeout observes pre-retry count` and `retry follows timeout`. |
| 3 | A test helper can silently override the configuration under test. `_endpoint` forced `retry_interval_us` to 200, so the first `timers` draft ran with wrong deadlines and failed on default retry. | technique | The first focused run failed 15 assertions; `_timed_endpoint` preserves the configured intervals and the final case passes 162 assertions per repeat on both pins. |
| 4 | Timer assertions are sensitive to leftover transitions: a poll that does nothing still needs the prior receive's transitions drained before asserting an empty transition trail. | technique | The initial draft failed `running poll traces nothing`; draining before the running poll fixed it while retaining the mutant kill for `running_keeps_sync_timers`. |
| 5 | Queueing any request or reply refreshes the retry clock, but receiving an unknown, duplicate, stale or rejected reply does not; a reply after the timeout deadline still completes because only `poll` reports timeouts. | fact | `timers` covers request-answer and follow-up refresh, unknown, duplicate and stale non-refresh, and final and late completion; mutants `request_reply_does_not_refresh_send_clock`, `reply_received_refreshes_send_clock`, `stale_reply_refreshes_send_clock` and `running_keeps_sync_timers` fail named assertions. |
| 6 | Seventeen targeted production mutants were all killed by the new case. | technique | `progress/session-772-mutants-green.log` records each mutant, exit code, failure count and named failing labels on Godot 4.3. |
| 7 | The pinned default timeout is enabled at 20 seconds while the port's handshake default is disabled, and the port bounds timer inputs and keeps atomic callback refusal policies. | fact | `docs/reference/session-configuration.md`, `docs/handshake.md` bounds, and the ledger rationale distinguish supported timer obligations from local policy. |
| 8 | The first review found missing send-clock non-refresh assertions on completion, stale replies and suppressed mismatch polls, stale wording gaps, and an inaccurate `why_new` comment. | technique | Three completion/stale mutants survive the first 138-assertion draft; the fixed 162-assertion case kills all seventeen mutants, including `completion_refreshes_send_clock` and `stale_reply_refreshes_send_clock`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add `timers` covering strict retry/timeout boundaries, nonzero-clock elapsed, floored milliseconds, one-shot timeout, same-poll timeout-before-retry order, disabled and zero timeouts, initializing state, send-clock refresh and non-refresh on completion/stale/unknown/duplicate/rejected traffic, running suppression, late reply and request completion, and mismatch suppression from both paths. | `tests/unit/test_handshake.gd` | 162 assertions per repeat on both pins; 17 mutants killed at named assertions. |
| 2 | Register `timers` in the selected-suite ownership inventory. | `scripts/reference/ownership_probes.py` | `make suite-inventory`; `make gate`. |
| 3 | Record covered ledger scope `handshake-retry-timeout-boundaries` backed by discovered markers in the pinned poll, queue and regression lines. | `docs/reference/parity-ledger.json` | `python3 scripts/reference/inventory.py --ledger docs/reference/parity-ledger.json`; both-pin coverage. |
| 4 | Document the pinned timer contract, case coverage and local policy boundaries. | `docs/reference/INVENTORY.md`, `docs/handshake.md` | Inventory verification and coverage receipts. |
| 5 | Record the helper-override and transition-drain lessons in the harness-tooling fact table. | `.llm/knowledge/harness-tooling.md` | `make lint-llm`, `make test-llm`. |
| 6 | Fix all three first-review findings and three advisories in one round: send-clock assertions, stale wording, `why_new`, initializing poll, late request receive, rationale alignment. | `tests/unit/test_handshake.gd`, `docs/handshake.md`, `docs/reference/INVENTORY.md`, `docs/reference/parity-ledger.json` | Both pins pass `timers` at 162 assertions; 17 mutants killed. |

## Prune Ledger

- Fixed at source: `docs/handshake.md` verification list now names retry/timeout
  boundaries, same-poll ordering, disabled/zero timeouts, refresh and
  suppression; no stale duplicate scope wording remains.
- Added: one test case, one ownership inventory entry, one covered ledger scope,
  one inventory section, one knowledge row and this retrospective.
- Considered but out of scope: a new skill; the helper-override and drain
  lessons fit the existing `harness-tooling` fact table. No production change
  because the pinned timer behavior was already implemented correctly.
- Verify-on-touch: `make gate`, `make test-reference`, `make lint-llm`,
  `make test-llm`, `python3 scripts/reference/inventory.py`, and the both-pin
  coverage recipe.

## Review

- Fresh-context adversarial review of the first diff found three actionable
  items: send-clock non-refresh assertions were missing for final completion,
  stale replies and suppressed mismatch polls; stale/rejected reply wording was
  missing from `docs/handshake.md`, the inventory and the ledger; and the
  `why_new` comment inaccurately described the existing `time` case. Three
  advisories covered initializing poll silence, late request receipt and
  rationale wording alignment.
- All were addressed in one fix round: `timers` rose from 138 to 162 assertions
  per repeat, the three new mutants were killed, documentation and ledger wording
  were corrected, and initializing/late-request checks were added. The
  fix-delta re-review of the new diff found no actionable defects; its two
  advisory wording items were also applied before commit.
- Hosted OpenAI Review reported the stale 138-assertion row in this
  retrospective; the row was corrected to 162 and the refresh finding was aligned
  with the stale/rejected wording. CodeRabbit reported that the harness-tooling
  evidence link named the git-ignored `progress/` file; the link now targets
  this committed retrospective. Both findings were fixed in a follow-up commit,
  with coverage rerun at the new head.

## Outcome

- State: findings-acted.
- Follow-ups: none beyond the pending PR delivery recorded in #13 and #44.
