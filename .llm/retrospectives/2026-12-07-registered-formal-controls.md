# Execute the registered upstream controls

`docs/reference/INVENTORY.md` named four pinned expected-failure TLA+
configurations and the property each must break. The repository treated that
paragraph as the whole gate: nothing ran the configurations, so a neutralized
`FIX_MODE`, a renamed module or a fixed upstream bug kept it green. The new
`formal_controls.py` executes each row and requires its own counterexample.

## Findings and actions

| Finding | Change | Evidence |
| --- | --- | --- |
| A documented expected-failure claim with no executor is unverified prose. | Run each registered configuration and bind it to the property the inventory names. | Replacing `HandlersDisabled` with `FairDelivery` makes TLC exit 0, and the gate rejects it with `did not report 'Error: Temporal property EventuallyBothSynced was violated.'`. |
| A rejection cannot be distinguished from a crash by exit code alone. | Require the exact property line, its own exit code (12 invariant, 13 temporal property), and no parse/analysis failure. | A parse failure with the expected text in the log is rejected by `TLC failed to analyse the pinned module`. |
| A violation stops the breadth-first search, so `0 states left on queue` never appears on the negative side. | Pair each control with a passing companion on the same module and require the companion to exhaust the graph. | Positive states per module: 129,028 / 689,917 / 4,848 / 890,032; every negative leaves states queued. |
| TLC writes `_TTrace_` artefacts beside the module it runs, mutating the verified pin. | Copy `specs/tla` to the output directory and run the copy. | The first attempt left four `_TTrace_` pairs in the pinned tree and `require_unchanged` refused to publish; the scratch copy keeps 85 entries and zero artefacts. |
| The registered table could drift from the inventory it claims to execute. | Parse the same inventory rows in a unit test and compare both directions. | `test_every_documented_control_is_executed_with_its_documented_property` fails if a control is added, removed or renamed on either side. |

## Review lessons

- **A claim needs an executor, not a citation.** The inventory's table looked
  like a gate because it named properties precisely; precision made the missing
  executor harder to notice.
- **The negative exit code is not the verdict.** TLC returns 12 for an
  invariant and 13 for a liveness property, and both differ from a tool crash;
  binding each row to its own code and module is what makes the check
  load-bearing.
- **Non-vacuity needs its own run.** A counterexample legitimately halts the
  search, so the same configuration cannot also prove the model was exercisable.
  The positive companion is the non-vacuity witness.
- **A tool that writes where it reads will edit a pin.** Copy the model tree to
  scratch before every model check that runs a pinned source directly; keep
  `require_unchanged` as the backstop that catches the omission.
- **Placement needs a test too.** Adding the job to Nightly is a one-line YAML
  edit that a later refactor can drop; `test_nightly_owns_the_moved_axes` now
  asserts the launcher and artifact name stay in the model job.

Remaining wide-room investigation: [#685](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/685),
still blocked on a scheduled Nightly whose eight-seat healthy room completes.
