# Retrospective for batch admission and native startup

| Finding | Evidence | Action |
| --- | --- | --- |
| A caller can retain the same impossible batch indefinitely. | The seed-1701 relay, WebRTC and fallback suites reported `BACKPRESSURE (9)` where the empty queue required `TOO_LARGE (8)`. The fixed runtime passed 46 cases in each fresh process on Godot 4.3 and 4.7.2. | Compare the whole batch with total capacity before testing free space. Preserve the negotiated relay overhead and explain when a batch can be split. [Relay guide](../../docs/signalfish-relay.md#preserve-output-ownership-during-pressure) |
| A native step can complete startup after the example's configured deadline. | `make test-focus SUITE=res://tests/unit/test_online_startup.gd FILTER=native_sync_deadline` on the baseline reported `playing` at equality and one microsecond late. The SDK delivered a queued packet before the failure check. The large-clock control caught early expiry from additive overflow. | Check elapsed time before SDK ingress and standalone match service. Treat both a forward step and a synchronized prediction stall as evidence that startup finished. [Startup test](../../tests/unit/test_online_startup.gd) |
| The built-in WebRTC peer blocks renegotiation after connecting on both Godot pins. | Stock Chromium exports reported `states:[2,2], codes:[1,1]` for local and remote second offers. A separate loopback case owned the browser peers through `JavaScriptBridge`, changed both ICE credential pairs and moved new bytes on the original channels. | Record why a restart needs a transport and SDK path that retain the pair. [Transport knowledge](../knowledge/transport-tooling.md) |

The batch guides now limit split advice to individually fitting packets. The
fallback guide distinguishes replacement qualification from the loopback
capability result. The real mixed-route, browser-route failure, and release
gates still apply.

Outcome is `findings-acted`.
