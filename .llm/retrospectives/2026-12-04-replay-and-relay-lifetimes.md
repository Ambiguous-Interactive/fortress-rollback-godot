# Replay and relay lifetimes

Main `9f024e68` passed Gate 47261592159 and Devcontainer Verify 47261592115.
The session started with 53 open issues and zero open PRs.

| Observation | Evidence and action |
| --- | --- |
| A pending replay finish outlived a stopped match. | `make test-focus SUITE=res://tests/unit/test_online_diagnostics.gd FILTER=replay_finish_interrupted` observed code 3 after interruption, where route loss requires 23 and explicit detach requires 19. The repaired suite also compares the previously finalized replay bytes. The [rollback skill](../skills/rollback-fundamentals/SKILL.md) now covers interrupted capture alongside synchronization. |
| Relay setup had no single owner across getters. | The `setup_ownership` case observed nested setup return 0 and outer cancellation retain one observer. Independent review exposed a second failure. Adapter detach from a late ProtocolInfo getter still returned 0 and installed one observer. A single setup guard owns cancellation and the capacity check reads each SDK limit once. The final attachment observation gates installation. |
| Pending keepalives could empty the spectator queue by overflowing it. | The `heartbeat_burst` case with eight equal heartbeats observed zero queued packets and TERMINATED where the one-heartbeat control played the row. Exact pending retries share the queued packet and its service time. The [transport skill](../skills/networking-transport/SKILL.md) now pairs the capacity control with its priority and deadline guidance. |

The focused Godot 4.3 run reported `{"count":58,"passed":true,"errors":[]}`
in each fresh run, covering the replay example and both relay suites at seed
1701. The spectator fairness case now measures the coalesced pending occupancy.
The existing release prerequisites in the [plan](../../PLAN.md) still apply.

Hosted review supplied two additional controls. The replay case reported pending
codes 3 and 22 when the peer terminated with either reason. It now reports
TERMINATED and leaves the peer reason available. A ProtocolInfo getter armed a
configuration write in the final limit scan. The stale mixed observation returned
OK and installed an observer. Both observations now run after the SDK and adapter
reads. A later SDK getter also changed the cached server frame ceiling. The first
candidate reported OK and installed an observer. The final setup compares both
local and advertised limits in the same pair of observations. The setup case
rejects either change and verifies a successful fresh retry.

Outcome is `findings-acted`.
