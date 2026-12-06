# Bind TLC control verdicts by their own names

The [handshake formal gate](../../docs/oracle-handshake.md#bounded-model-projection)
passed six verdicts through TLC but read the checker's transcript by argument
position: the duplicate control was never inspected, and the mismatch and
timeout controls were located by slicing between neighbouring `PASS` lines.
The [previous session](2026-12-06-handshake-timeout-retry.md) merged while the
fix was being pushed; [#706](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/706)
carried it forward.

## Findings and actions

| Finding | Change | Evidence |
| --- | --- | --- |
| A positional slice cannot prove which case a counterexample belongs to. | Split the transcript at every verdict line and key each block by its own case name. | Reversing and rotating the verdict order binds the same prefixes; a reorder under the old slice fails the `1..3` / `1..4` literals. |
| The duplicate control's disposition was never checked: TLC could accept the mutant and the gate would still pass. | Require each submitted name to carry its declared disposition. | HEAD's binder accepted a transcript whose duplicate control was `accepted`; the new binder rejects it with `expected 'rejected as required', observed 'accepted'`. |
| The timeout prefix was a literal that assumed three sends. | Derive the expected prefix from the mutated row: a control stuck at row `n` prints `traceIndex = 1..n`. | A three-row timeout control binds to `1..3`; a mutant that restores the literal kills the derived-prefix test. |
| Missing, extra or duplicated verdicts could shift every later block. | Compare the verdict-name set exactly and reject a repeated name. | Dropped, unsubmitted and duplicated names each fail closed. |
| A `PASS` line the parser does not recognize disappears from the parsed set. | Require every `PASS`-prefixed line to be a complete verdict. | Pre-fix, `PASS unexpected: skipped (...)` bound all six expected cases and passed; post-fix it raises `unrecognized verdict line`. |

The receipt now carries every control's bound prefix and the mismatch and
timeout prefixes beside their existing digests. The [harness note](../knowledge/harness-tooling.md)
records the binding rule.

## Review lessons

- **A slice is not a name.** Any assertion that finds a record by counting its
  neighbours breaks when the producer reorders. Parse the label the producer
  prints and key by it.
- **Parse the whole line class, not the shape you expect.** Matching only the
  complete verdict form made an unrecognized `PASS` line invisible; the review
  caught that an extra case could pass the gate. A prefix match plus a strict
  full-line parse fails closed on both ends.
- **A check that skips a case is not a check.** The duplicate control was in the
  receipt but out of the assertion, so a surviving mutant was invisible. Enumerate
  the submitted set and require a verdict for each member.
- **Derive an expected prefix from the mutation.** A literal encodes one
  schedule; the mutated row is the schedule's own statement.
- **Close the follow-up race.** The 703 session merged with an unmerged local
  improvement. Opening #706 at that point kept the work traceable instead of
  losing it, and this session consumed that issue.

Remaining wide-room investigation: [#685](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/685),
still waiting on a scheduled Nightly whose eight-seat healthy room completes.
