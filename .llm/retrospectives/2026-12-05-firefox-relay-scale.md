# Firefox forced-relay scale qualification

## Work under review

Main Gate run `47474617502` passed. The launch queue selected #680 to
qualify stock Firefox forced relay at four and eight seats on both Godot
pins. Runs `47475645986` and `47475648063` used one checkout.

## Findings and actions

| Finding | Evidence | Action |
| --- | --- | --- |
| Stock relay logs include browser relay counters. | The stock two-seat archive `15903108148` has `wire.relay_trace` counters and no `inputs.relay_trace_build` hash. | Record the distinction in the [archive audit](../../docs/native-browser-matrix.md#audit-a-room-archive) and the existing [artifact fact](../knowledge/harness-tooling.md). |
| Relay coverage needs addressed input evidence in both directions. | The room audit matched each seat's input sender and recipient sets against the frozen roster. Injecting a direct packet counter failed with `forced relay traffic only`. | Add both traffic checks to the archive audit. |
| The history and departure checks catch distinct omissions. | The two-seat control replayed 40 frames. The three mutations failed with `input row at frame 0, slot 0`, `canonical state at frame 1, slot 1`, and `one Leave per seat`. | Keep the checkout's comparison and check the departure list separately. |

## Prune ledger

Replace the finished relay pointer with the remaining Firefox startup and
channel-close work. Keep the older traced results and preserve their scope.

## Outcome

Findings acted on. The same-candidate browser matrix remains under #39.
