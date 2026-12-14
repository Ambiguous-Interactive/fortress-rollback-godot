# Retrospective: 2026-12-14 handshake reply accounting

## Work Under Review

- Scope: issue #13 (B2), the next semantic-audit slice after #702. It
  strengthens `tests/unit/test_handshake.gd` `roundtrips` and `echoes`, adds
  the `accepted-sync-reply-accounting` ledger scope, and documents the audit in
  `docs/reference/INVENTORY.md#raw-handshake-roundtrip-accounting`.
- Trigger: the pinned `on_sync_reply` accounting had no scoped parity
  decision, and the existing cases asserted only the event kind and the
  remaining count.
- Evidence base: ten local production mutants on both pins, the documented
  coverage recipe at seed 1701, `make gate`, `make test-reference`, PR #765,
  and the hosted Gate.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The old `roundtrips` case replied immediately after each request, so the completed count and the sent count were always equal. | fact | The strengthened case retries once; the progress payloads now carry counts 1 and 2 with sent counts 2 and 3. |
| 2 | A double decrement and an uncounted retry were invisible to the old assertions. | fact | Mutants `remaining -= 2` and the removed `requests_sent` increment failed the new assertions on both pins. |
| 3 | The running control used an already-consumed token, so deleting the non-synchronizing gate still passed every case. | fact | The live token 4 control; the `state_gate_removed` mutant fails `running stale pending unchanged`, `running stale consumed unchanged`, `running stale mismatch unchanged` and `stale echo emits nothing`. |
| 4 | The unknown echo used the same connection as the valid reply, so binding on an unknown echo was invisible. | fact | The `unknown_binds` mutant fails `unknown cannot bind a connection` and later admission assertions after the unknown uses connection 21. |
| 5 | The duplicate echo could re-enter the live set or clear consumed history without failing the counters. | fact | The `duplicate_reenters` and `consumed_cleared` mutants fail `duplicate keeps the live echo` and `duplicate consumes nothing new`. |
| 6 | The first draft attributed the packet limit to the pinned reply handler, but the pinned `SyncReply` has no packet-size field. | fact | `grep -rn max_packet_bytes` over the pinned source returns no result; the docs now name the limit as a GDScript wire extension. |
| 7 | The elapsed expectation began at zero, so dropping the `now_us - start_us` subtraction was invisible. | fact | The clock now begins at 5000; the `elapsed_no_subtract` mutant reports 6 and 7 ms instead of 1 and 2. |
| 8 | The coverage total counts mapped case identities, not decisions, so one scope with two existing cases advances the total by two. | harness | `scripts/reference/coverage.py` totals `sum(len(identities) for _, identities in supported)`; this scope moves 76 to 78. |
| 9 | Replacing a heading while inserting a section deleted the following heading. | risk | The first committed draft removed `### Raw link interruption and resume`; the docs diff caught it and the amended commit restored the heading. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Separate the retry from the completed count and assert the full progress payload above a nonzero clock. | `test_handshake.gd` | `roundtrips` 54 assertions per repeat on both pins. |
| 2 | Assert unknown, colliding and duplicate admission leaves identity, counters, consumed history and queues unchanged. | `test_handshake.gd` | `echoes` 31 assertions per repeat on both pins. |
| 3 | Reject a live echo after running before it can apply its configuration. | `test_handshake.gd` | `state_gate_removed` fails on both pins. |
| 4 | Bind both cases to the pinned reply handler and mark the packet limit as a port extension. | ledger + INVENTORY | Inventory verified; coverage 78/78 on both pins. |
| 5 | Record the coverage count semantics. | `.llm/knowledge/harness-tooling.md` | The verifier expression and the 76 to 78 measurement. |

## Prune Ledger

- Fixed at source: no production change; the audit strengthened the observable
  checks and corrected one overclaim.
- Added: the strengthened assertions, one ledger scope, one INVENTORY section,
  one knowledge row and this retrospective. No new skill.
- Considered but out of scope: a repository-wide markdown anchor check. The
  deleted heading was still referenced by the ledger evidence string, and the
  harness link lint does not resolve fragments; a one-off edit mistake does not
  justify a new checker.
- Verify-on-touch: the handshake suite, the ledger preflight and the coverage
  recipe.

## Review

- Fresh-context adversarial review: five findings, all fixed in the single fix
  round. The reviewer tested the `state_gate_removed`, `unknown_binds`,
  `duplicate_reenters`, `elapsed_no_subtract` and `pending.clear` mutants; each
  fix adds a named failing assertion on both pins.
- OpenAI: one finding on the first head. The duplicate-echo case did not prove
  the live pending echo survived; fixed with a pending-set comparison and the
  `pending.clear` control. The review of the fixed head reported zero findings.
- CodeRabbit approved the first head and skipped the later heads; the skip is
  recorded as unavailable coverage, not as a clean review.

## Outcome

- State: findings-acted.
- PR #765 carries the slice; #13 stays open for the whole-source audit.
