# Mixed-browser room capacity

## Work under review

Nightly [47473018143](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47473018143)
failed the initial all-direct wait in the eight-seat healthy room on both
Godot pins. The logs show all seven direct senders at every seat before the
snapshot. At timeout seven or eight seats had active relay routes. One seat
ended after a 4,171,120 µs receive gap.

## Findings and actions

| Finding | Evidence | Action |
| --- | --- | --- |
| A late receipt can establish the failing phase and route state. | The stack names the initial wait. The cumulative direct sender keys coexist with nonempty active relay lists. | Keep the phase, active routes, confirmed frontier, and protocol clocks together when comparing runs. |
| Runner pressure reproduced broad fallback locally. | Full-host and four-CPU controls passed all 12 rooms. On two CPUs, the original eight-seat healthy case switched to relay and timed out at the later confirmed frontier wait. | Compare host capacity on one checkout before changing protocol deadlines. |
| A context preserves the seat's browser session inside its engine's instance. | Playwright's [isolation contract](https://playwright.dev/docs/browser-contexts) and the [native witness](../../scripts/reference/browser/native_online.cjs) use this allocation. X11 showed four distinct Firefox windows at x coordinates 80, 240, 400, and 560. | Share browser instances by engine and retain individually owned seat contexts and evidence. |

## Prune ledger

Replace the wide witness's per-seat process launches. Keep the historical
Nightly archives and the open-link recovery case in
[#667](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/667).
The archived timeout provides no first-switch receipt, so its precise trigger
remains unresolved.

## Outcome

At two CPUs, process sharing kept all eight seats connected and reached
confirmed frames 47–50. Peak service gap fell from 803,940 to 378,269 µs and
peak relay receive depth from 128 to 15 in the sampled rooms. The outer
validator still rejected the unexpected relay routes. A smaller viewport
also failed that validator and raised the observed relay receive peak to
103, so the witness retains its original viewport. Treat these runs as
capacity stress. The production protocol deadlines are the same on both
paths.

The original `--online-wide-mixed-browser` command under `taskset -c 0-3`
passed all 12 shared-instance rooms on Godot 4.3 and 4.7.2. It made 8,158
canonical comparisons and rejected all 208 negative controls. The cleanup
test rejects on the original launch sequence and a control that stops
closing contexts after the first rejection.

The first PR review found a surviving TURN receipt reference to the retired
browser variable. The live Godot 4.3 healthy TURN room reproduced
`ReferenceError: wideBrowser is not defined` when publishing its result.
The receipt now reads the acquired Chromium instance. The publication
control passes on main and fails on the first PR head. For shared launcher
changes, trace each caller through receipt publication and teardown. The
mixed-browser matrix exercises only one of those callers.
