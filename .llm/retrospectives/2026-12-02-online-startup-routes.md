# Retrospective for online room startup

| Finding | Evidence | Action |
| --- | --- | --- |
| The GDScript example could reject an accepted SDK plan. | On the baseline, the ready-mesh control passed while direct relay and host-to-relay plans reached `failed`. A withheld initial mesh offer kept both lobbies in `starting`. | Test route admission through the application that owns the rollback session. Start the coordinator at the direct grace deadline so it can handle missing links. [Transport knowledge](../knowledge/transport-tooling.md) |
| Transport setup could win on the expiry turn. | The seed-1701 deadline case started a ready mesh at equality and one microsecond late. After repair, those turns skip SDK polling and emit zero direct packets. The one-microsecond-early control still sends a handshake. | Apply the connection deadline before SDK polls and route setup. Keep the before, equal and after cases together. [Startup test](../../tests/unit/test_online_route_startup.gd) |
| A synthetic startup state omitted its clock. | The first changed-suite run failed only the `mesh_departure` case. It set `starting` directly with the unset deadline `-1`, causing expiry before its scripted departure. | Set the production deadline in the fixture and retain every departure assertion. [Departure test](../../tests/unit/test_online_failure_cleanup.gd) |
| A concurrent browser command wait can look for another page's ID. | The fixture timed out with the creator at command 3 and the joiner at command 4. Both were ready. Capturing the issued ID before the evaluation let each wait read its own acknowledgment. | Keep the existing per-page command correlation guidance. [Browser testing](../skills/testing/references/browser-integration.md) |

Exported Godot 4.3 and 4.7.2 rooms in Chromium 156.0.8078.4 verified 304
confirmed snapshots from original inputs. Each pin ran the direct control,
the server-selected relay plan, and a mesh with a held initial offer. Both
relay cases forced a correction on both players. The held-offer case confirmed
over relay, then confirmed more original inputs after direct traffic resumed.
The plan tracks physical relay pressure, reconnect boundaries and established
ICE failure.

Outcome is `findings-acted`.
