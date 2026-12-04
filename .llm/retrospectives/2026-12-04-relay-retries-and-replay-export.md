# Relay retries and replay export

Main at `ab200ce2` passed Gate 47398162345 and Devcontainer Verify 47398162122.
GitHub listed 51 open issues and zero open pull requests.

| Observation | Evidence and action |
| --- | --- |
| A short export triggered a full input copy on older Godot. | The [paired replay benchmark](../../docs/experiments/session-hot-path-performance.md#exporting-a-short-finalized-replay-prefix) reduced 200 one-frame exports from 1,038,738 to 4,033 µs on Godot 4.3. Godot 4.7.2 stayed near 1 ms for the same batch. Each editor matched the original output hashes at all four prefix sizes and the captured terminal boundary. A slice on 4.7.2 substantially slowed the 8 MiB prefix. The [runtime note](../knowledge/gdscript-runtime.md) records the upstream resize difference. |
| Identical queued history retries could end spectator playback. | The old relay returned `RECEIVE_OVERFLOW` for repeated pending ROW, END, or both. The same test passed with one copy. Both pinned editors passed the fix through the actual relay, stream and driver. The regression compares all original canonical values and checks that a retry can reenter after service. |
| Linear duplicate checks slowed distinct spectator traffic. | Review prompted a 4,096-row ingress check. Godot 4.3 took 108 ms on the old code, 463 ms with a linear queue search, and 109 ms with the membership index. The index shares the ordered queue's owned packet, preserves its service order, and clears with it. The [transport skill](../skills/networking-transport/SKILL.md) now covers exact pending history retries as well as liveness. |
| An unrelated commit can invalidate a waiting native receipt. | The first full 4.3 run reported `source_changed` after the candidate commit moved while it waited for capacity. Its case records exposed two fixture defects. Distinct packets now test overflow, and the one-packet service test allows a second turn for END. Use the frozen final head for the aggregate verdict. |
| SignalFish has separate outer frame and encoded payload limits. | The pinned server delivered a 101-byte Fortress envelope and returned `MESSAGE_TOO_LARGE` for 102 bytes on both pinned editors, through broadcast and private routing. The SDK's public protocol dictionary retains the optional MessagePack allowance. Relay setup now rejects the oversized configuration before attaching and checks the allowance separately from the carrier bytes. The [relay guide](../../docs/signalfish-relay.md) records the two limits and shows how to drain a batch incrementally. |
| A browser can receive identical retransmissions on different SignalFish carriers. | The eight-seat Firefox room repaired and continued playing, but its first receipt lacked the selected carrier. A Node control reproduced the one-to-many match on inner bytes. The witness now joins the exact SDK carrier to its queued packet and checks input retention when that packet leaves the adapter. A delivery without a matching carrier cannot give credit to a later retry. Fresh original traffic on untouched links is verified while replacement signaling remains held. |

The source inventory command `python3 -B scripts/reference/inventory.py --release`
exited 1 and reported uncovered P2P behavior plus 705 additional coverage
failures. The [plan](../../PLAN.md) retains the release, source applicability
and expert session prerequisites.

Outcome is `findings-acted`.
