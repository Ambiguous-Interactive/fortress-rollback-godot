# Firefox startup and channel-loss qualification

## Work under review

Main Gate run `47477518963` passed. The launch queue selected #682 for
four-seat stock Firefox startup and live channel loss on both Godot pins.
Runs `47478274678` and `47478274724` used one checkout.

## Findings and actions

| Finding | Evidence | Action |
| --- | --- | --- |
| A room can replay valid history without proving continuation after a channel closes. | In archive `14856818512`, the live close was at frame 21 and the history covered 40 frames. Setting the observed close frontier to 40 failed with `confirmed frontier advances after close`. | Add the before/after route observations and later frontier to the [archive audit](../../docs/native-browser-matrix.md#audit-a-room-archive) and [artifact fact](../knowledge/harness-tooling.md). |
| The failed pair's relay route and startup grace need their own checks. | Changing the startup delay below 3000 ms failed with `startup grace boundary`. Adding a third sender failed with `relay only with the closed peer`. | Audit the affected pair's grace transition and compare exact sender and recipient sets. |
| Cumulative relay counters need a post-close comparison. | Resetting an affected seat's relay input count to its `afterClose` value failed with `addressed input advances in both directions after close`. | Check positive addressed input deltas in each direction using `afterClose` and `peers`. |
| Historical logs and current receipts have different teardown coverage. | The 4.3 archive replayed both histories but lacks `departureCommands`. The current browser witness waits for every page, socket and channel to close after Leave. | Use old logs to test route and history checks. Require current departure records and successful hosted teardown for acceptance. |

## Prune ledger

Keep the historical inventory at its original cutoff. Move the Firefox
replacement and overlap cases to the front of the remaining browser
work. Track them under #683.

## Outcome

All four hosted Web room steps passed. The archive audit replayed 40 confirmed
frames per room and recorded zero close errors. A missing Leave in the new
4.7.2 log failed with `one Leave per seat`. See the [four browser archives](../../docs/native-browser-matrix.md#four-seat-startup-and-channel-loss).
