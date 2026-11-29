# Retrospective for P2P recovery after queue wrap

| Finding | Evidence | Action |
| --- | --- | --- |
| Shared-slot lifecycle records need endpoint identities. | The original Rust and Godot adapters reject the combined profile. A single poll now gives endpoint 0 exactly three remote metric records, for endpoints 1, 2 and 3. | Attribute lifecycle records to endpoints. Read Rust metrics through a registered slot on each remote. |
| Receipt confirmation can precede canonical replay. | The healed links report frame 134 immediately before the LOADs at operations 4364 and 4366. The applied canonical frontier was still frame 130 at both endpoints before these steps. | Record both frontiers and require a canonical callback before giving repair credit. |
| A generic parser rejection gives weak clock evidence. | A schedule starting at 1 and 2 microseconds completes 38 operations. Moving only the first timestamp to 3 now makes both standalone observers report `protocol clock regressed`. | Keep the exact diagnostic in the standalone control. |
| Changing a launcher can invalidate all schedule hints. | The refreshed fingerprint covers 89 live-validated recipes. All 88 prior recipes reproduce unchanged. | Refresh the bundle when launcher routing changes, and keep the inventory test. |
| Editing a reviewed file reader widens affected-suite selection until its digest is renewed. | The eight selector tests passed on main. The edited observer caused three assertions to report `unresolved_resource`. The observer still reads only its explicit command-line scenario path. | Reaudit the reader and refresh its SHA-256 in the selector. Keep the unknown-reader controls. |
| An explicit lifecycle profile can disable a layout's default checksum traffic. | The checksum gate failed with `ValueError not raised` for an explicit zero interval in both a couch layout and a solo mesh. It now rejects both reports and accepts reports under enabled profiles. | Read the configured interval when deciding which packets a trace may contain. |
| A cold build can dominate the first lane timing. | The first 4.3 baseline took 466.7 seconds. Its warm repeat took 342.6 seconds, and both passed the same case inventory. | Record cold samples separately and compare warm receipts with exact case, digest and control inventories. |

The [oracle guidance](../skills/testing/references/oracle-validation.md) now
covers endpoint attribution and the distinction between receipt and applied
history. The [P2P oracle guide](../../docs/oracle-p2p.md) replaces the
single-local lifecycle restriction and records the new reproduction command.
The [roadmap](../../PLAN.md) points to the remaining fault and model coverage.
The [iteration report](../../docs/reference/iteration.md#november-29-ordinary-p2p-lane-split)
records both lane times and summed work.

Outcome is `findings-acted`.
