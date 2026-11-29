# Pinned upstream fleet schedule

Run the two-player network-only smoke cell on either pinned Godot editor.

```sh
python3 scripts/oracle/p2p_launch.py --fleet --offline --godot godot
```

The upstream `run_smoke_fleet` test generates this cell with seed 3 and
`SimConfig::smoke(2)`. The [retained schema-20 schedule](../../scripts/oracle/fixtures/fleet/pr-smoke-two-peer-seed-3.json)
carries all 600 steps, the independent link seed, both initial directed link
policies and the three ordered events. The planner regenerates the schedule
with the pinned upstream function and requires equality before executing it.
The receipt identifies the source file and SHA-256, the revision, and the
retained schedule digest. [Pinned fleet test](https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/tests/simulation/fleet.rs#L30-L48)

The planner applies `Block` and `HealAll` through the
pinned upstream `SimNet`. It keeps the original step clock at 16,000 µs
and uses the fleet's original forward endpoint order and loopback identities
at ports 20001 and 20002. Due packet IDs come from the modeled fabric in
each recipient's dequeue order. An unsupported event fails with its
zero-based source index. The source-step numbers refer to visits in the
upstream schedule. Translated operation numbers include individual packet
deliveries and are also zero-based.

The differential starts after the ordinary oracle's real handshake and runs
the P2P oracle game. The native fleet authors a four-byte sample from the
outer clock step on each attempt. The translated case uses that formula for
the first attempt at each frame and retains the sample through stalled
retries. Checksum traffic retains the source's 30-frame cadence. Quality
reports and idle keepalives stay outside this gameplay window.

The pinned fabric makes delivery decisions for the translated game packet
stream. The native fleet receives each due batch in one poll at the peer
visit. The translated oracle services each due message as a delivery
operation at that visit's clock, in the same dequeue order. The native
fleet test separately checks its own handshake, polling and game. An exact
comparison of native whole-visit requests would need a batch boundary in
both observers.

## Evidence

| Source decision | Source step | Clock (µs) | First translated operation |
| --- | ---: | ---: | ---: |
| Block peer 0 → peer 1 | 206 | 3,296,000 | 1242 |
| Reopen peer 0 → peer 1 | 233 | 3,728,000 | 1316 |
| Reset link policies | 350 | 5,600,000 | 1969 |

The cut blocks 32 sends, including 19 input packets. Peer 1 stalls at
operation 1277. At operation 1339 a delivered input flight raises its
confirmed frontier and sends an acknowledgement. The next step loads
and repairs the affected state before advancing. Each editor agrees with
pinned Rust on 3,494 operations, 2,321 sent packets and 571 confirmed
rows in two fresh executions. Replacing delivery 1339 with a poll at the
same peer and time produces the first difference at operation 1339.
The confirmed frontier and acknowledgement differ.

## Directional bandwidth

The same command also runs the fixed schedule with the
[bandwidth profile](../../scripts/oracle/fixtures/fleet/pr-smoke-two-peer-seed-3-bandwidth.json).
Peer 0 → peer 1 receives a rate of 4,200 bytes/s, a 512-byte burst, and a
256-byte queue. The pinned fabric charges the upstream codec's encoded
packet length. The reverse link keeps its generated policy.

The shaper queues 393 datagrams and tail-drops 63 datagrams totaling 4,325
bytes. The queue reaches its 256-byte limit and delays a datagram by up to
59.9 ms. At the original heal step, 154 queued bytes remain across three
datagrams. The queue reaches zero by the final step. The reopened link
delivers an input at operation 1242, and the next step loads frame 207
and advances.

Both pinned editors match complete Rust traces across 3,370 operations and
2,261 sent packets in two fresh executions. An independent game rebuilds
the 571 confirmed rows from the original fleet sample formula, including
the first sample retained during stalled retries.

The launcher keeps the original schedule, translated scenario, runtime logs,
confirmed rows, negative-control scenario and first differing records in
`.cache/reference/results/p2p-fleet/` by default. The fleet entry in
`receipt.json` binds these artifacts to the source, planner executable and
engine. It also records the network counts, recovery boundaries, and shaped
link statistics.
