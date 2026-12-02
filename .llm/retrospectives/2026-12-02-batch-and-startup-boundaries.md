# Retrospective for batch admission and native startup

| Finding | Evidence | Action |
| --- | --- | --- |
| A caller can retain the same impossible batch indefinitely. | The seed-1701 relay, WebRTC and fallback suites reported `BACKPRESSURE (9)` where the empty queue required `TOO_LARGE (8)`. The fixed runtime passed 46 cases in each fresh process on Godot 4.3 and 4.7.2. | Compare the whole batch with total capacity before testing free space. Preserve the negotiated relay overhead and explain when a batch can be split. [Relay guide](../../docs/signalfish-relay.md#preserve-output-ownership-during-pressure) |
| Fixing the admission result still leaves the caller responsible for splitting its drain. | The example stopped with `TOO_LARGE (8)` and published zero packets through a one-packet coordinator and relay. The repaired route sends three original handshakes in order. The nine-packet control verifies that packet nine remains caller-owned after one service turn, independently of the downstream send limit. | Share the bounded prefix handoff between application backends and service the transport after a recoverable refusal. [Online match](../../examples/online/match.gd) |
| A native step can complete startup after the example's configured deadline. | `make test-focus SUITE=res://tests/unit/test_online_startup.gd FILTER=native_sync_deadline` on the baseline reported `playing` at equality and one microsecond late. The SDK delivered a queued packet before the failure check. The large-clock control caught early expiry from additive overflow. | Check elapsed time before SDK ingress and standalone match service. Treat both a forward step and a synchronized prediction stall as evidence that startup finished. [Startup test](../../tests/unit/test_online_startup.gd) |
| The built-in WebRTC peer blocks renegotiation after connecting on both Godot pins. | Stock Chromium exports reported `states:[2,2], codes:[1,1]` for local and remote second offers. A separate loopback case owned the browser peers through `JavaScriptBridge`, changed both ICE credential pairs and moved new bytes on the original channels. | Record why a restart needs a transport and SDK path that retain the pair. [Transport knowledge](../knowledge/transport-tooling.md) |
| Matching confirmed canonical rows can hide a false confirmation on a delivery or poll. | A one-field change at archived operation 17215 raised confirmation from 141 to 151 while the old checker still verified 154 unchanged rows. The new checker rejects a startup claim before its first local sample and a claim for row 144 before its original packet arrives. Both pins retain the exact 154 rows and 64 ms repair. | Check the receipt bound at every operation. Credit consecutive local stamps and original inputs with a matching reverse acknowledgement. [Wide pressure guide](../../docs/reference/p2p-fleet.md) |
| Addresses and sequence numbers can repeat across senders in a single TCP read. | The first delay probe chose a same-sequence ACK. The qualified room pairs bind the intended carrier at original decode and independently compare the exact corrective ADVANCE. The selected receive queues reach 9,865 and 9,861 bytes after the trigger reaches the proxy. | Bind the decoded carrier and prove correction in native receipt order. Identify the held carrier and the later TCP backlog independently. [Native transport guide](../../docs/native-backend-migration.md) |
| An edit to a reviewed dynamic reader invalidates its suite-selection fingerprint. | The combined harness first returned `unresolved_resource` for the online example test. Before and after loader inventories matched exactly. The refreshed digest made all eight selection tests pass. | Review the actual inputs and update only that reader's digest. Preserve the conservative fallback for any subsequent edit. [Suite selector](../../scripts/changed_suites.py) |

The batch guides now limit split advice to individually fitting packets. The
fallback guide distinguishes replacement qualification from the loopback
capability result. The real mixed-route, browser-route failure, and release
gates still apply.

Measure caller ownership at publication. Counts immediately before and after
service can both be zero even if a whole native drain passed through the caller.
Keep the failure diagnostics before closing the browser contexts. Compare
selected-socket backlog and carrier timing with the matched healthy route, and
exercise refused ownership in a separate deterministic control.
[Physical relay controls](../../scripts/reference/test_physical_relay.py)

Outcome is `findings-acted`.
