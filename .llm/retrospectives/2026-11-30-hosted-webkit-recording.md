# Retrospective for hosted WebKit recording

We added a focused Ubuntu 24.04 x86_64 run for both pinned Godot versions.
It exercises stock WebKit rendering and retains the draw-disabled WebKit
and stock Chromium controls. Main started green at `e065b395` and the
repository had no open PRs.

| Finding | Evidence | Action |
| --- | --- | --- |
| A display startup failure can leave a probe without a receipt. | Fresh review forced Xvfb to exit before the primary variant. Both controls ran and the variant log survived, but its JSON was absent. | Publish a variant-specific failure receipt before Xvfb. The shell control verifies success, probe failure, and display startup failure. |
| The same relay envelope can have several valid server stamps. | Hosted Godot 4.3 Chromium neutral room. Exact carrier admission 12 at turn 2227 matched the released chunk. Admission 13 at turn 2240 used the same envelope with a different stamp and followed recovery at turn 2233. | Join the held packet by exact carrier. Keep duplicate-stamp rejection, admission timing and the first-prefix-supplier check. |
| A witness can contradict its own order. | Fresh review placed an earlier admission after recovery by assigning a decreasing turn. It also made the old stamp mutation match a legitimate retransmit. | Reject decreasing turns. Change the exact held admission's release in the live control. Cover missing and substituted stamps in the focused test. |
| A replay control can fail at the inventory cap before reaching stamp validation. | A valid 128-message receipt reached the inventory check after a duplicate row was appended. | Reuse another row when one is available. The capped receipt then passed and rejected all 16 controls. |
| A commit during a local Gate invalidates its verification snapshot. | Both fresh runs reported 888 passing cases, but the runner returned `source_changed`. The frozen rerun reported `{"passed": true, ...}`. | Commit candidate changes before running the pre-push Gate. |

The [infrastructure guide](../skills/testing/references/infrastructure.md)
now specifies the outer-launcher receipt boundary, the physical stamp
identity, and the admission ordering required for the recovery prefix.

`PYTHONPATH=scripts/reference python3 -m unittest test_webrtc_recording
test_signalfish_webrtc_probe` printed `Ran 32 tests` and `OK`. The new
retransmit test reached the original stamp assertion before the repair.
The same hosted Chromium log then passed all three rooms and rejected all
16 controls. The first run's 4.3 ZIP matched GitHub's SHA-256
`f45af2780096e129616671ea421951621bcfbd454da1e8cb73eedfcfa579784e`.
[First hosted run](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46471341109)

Outcome is `findings-acted`.
