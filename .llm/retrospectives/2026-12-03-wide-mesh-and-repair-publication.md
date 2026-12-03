# Retrospective for wide mesh rooms and rollback publication

[Main Gate 47026864820](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47026864820)
passed at `dd7b08cb`. No earlier pull request remained open.

| Observation | Evidence and action |
| --- | --- |
| A wide transport fixture can pass while the shipped scene always opens a two-seat room. | The `mesh_room_sizes` case followed both shipped buttons. It failed without engine errors at every width from three to eight. The repaired controls passed 15 assertions in both repeats on Godot 4.3 and 4.7.2. |
| A channel loss can preserve play without correcting a prediction. | The first four-seat Chromium run reached confirmed frame 933 on relay with one LOAD per affected peer. A later eight-seat trial stalled at confirmed frame 35 before either peer could predict changed frame 43. The fixture now holds the first changed input on one established channel. It records the receiver's confirmation and LOAD count in the same browser call that closes the channel. Both peers verify relay delivery and direct recovery. |
| Clearing input-queue markers can hide a pending repair from another reader. | A failed LOAD exposed row one with the newly received byte while the game still held its old prediction. The isolated regression kept row zero readable after failure and made row one unavailable. Both pinned source-bound runs passed 64 cases in each fresh process. The [rollback skill](../skills/rollback-fundamentals/SKILL.md) records the shared boundary. |
| A supported release exclusion needs an exact source boundary. | The pinned builder guards are compiled only with opt-in hot join. The ledger now excludes that scope, and `python3 scripts/reference/inventory.py` verifies 741 files and 401 families. Other pending source scopes still block release certification. |
| A cache path can contain the correct executable name from a different revision. | The first browser launcher rejected a server build receipt from `8cbf5d9e`. The pinned server is `3cd1173f`. Use a binary and build receipt from the same verified build directory. |

The [online guide](../../docs/online-example.md#verification) uses the pinned
browser versions from the launcher and replaces the stale version in the
older prose. Issues [#612](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/612)
and [#638](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/638)
retain different requirements for public ICE failure and in-place restart.

Outcome is `findings-acted`.
