# Firefox direct-link replacement qualification

## Work under review

Main Gate run `47480257105` passed. The launch queue selected #683 for
single-pair replacement and overlap on both Godot pins. Runs
`47481383739` and `47481383767` used the same checkout. The four
hosted rooms passed. The archive replay confirmed 102, 95, 239 and 246
frames with zero close errors.

## Findings and actions

| Finding | Evidence | Action |
| --- | --- | --- |
| A room audit must derive the required pair list from the requested cell. | Removing seats 2 and 3's replacement record from archive `15917060575` failed with `every requested pair must be replaced`. The live comparator accepts the pair list as an argument. | Check the expected pairs before reusing the comparator in the [archive audit](../../docs/native-browser-matrix.md#audit-a-room-archive) and [artifact guidance](../knowledge/harness-tooling.md). |
| Route and history checks answer different questions. | Archive `15234790590` replayed 217 overlap frames. Changing one input failed with `input row at frame 0, slot 3`. Changing one canonical state failed with `canonical state at frame 1, slot 1`. | Keep the history replay and require separate evidence for addressed relay during loss and fresh direct traffic after restoration. |
| The Nightly healthy control can fail before recovery starts. | Run `47473018143` timed out in the eight-seat Chromium/Firefox control on both engines. | Track the failing readiness predicate in [#685](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/685). |

## Prune ledger

Keep the historical inventory at its stated cutoff. The missing Firefox
replacement cells now have their own evidence table. Remove the pending
Firefox task pointer from the remaining acceptance section.

## Outcome

The [four Firefox room archives](../../docs/native-browser-matrix.md#four-seat-direct-link-replacement)
bind each replay to the checkout, package and engine pin. Both overlap rooms
restored the first pair on retry and the second pair on its first Offer.
