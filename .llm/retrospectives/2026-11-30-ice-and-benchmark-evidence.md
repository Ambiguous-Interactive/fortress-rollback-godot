# Retrospective for ICE, benchmark, and source evidence

The session started at `ce1a52ea`. The main Gate and Devcontainer Verify
completed successfully. The remote open PR list was empty.

| Finding | Evidence | Action |
| --- | --- | --- |
| A flat Web memory trace needs a positive control. | Missing, misaligned, and incomplete observations passed the initial host check. The first growth control bypassed the workload observer. | Drive the control through the same browser observer and sample the engine memory after completed workloads. Record capacity and live managed bytes in [testing infrastructure](../skills/testing/references/infrastructure.md). |
| Channel closure and application expiry can precede different browser outcomes. | The channel control returned adapter backpressure. Cutting the selected TURN route expired the session while Chromium still reported ICE connected. | Keep the healthy and channel-only controls and the exact observed order in the [WebRTC guide](../../docs/signalfish-webrtc.md). |
| A protocol receipt needs evidence at the endpoint that owns the data. | The input gap regression initially checked the delivery sink. The follow-up reads the receive history through endpoint status after accepting the missing frame. | Cite the ownership location in the [source inventory](../../docs/reference/INVENTORY.md) and require the incoming frame beyond the gap to be absent there. |
| A later refusal can add packets to the caller's protected batch. | The review's retry sequence rejected `[A]`, then `[A, B]`, and accepted `[A]`. The first-prefix check would lose `B`. | Keep a bounded sequence of distinct offered batches and verify the latest refusal through acceptance or expiry. |
| An empty conditional branch can lose its GDScript array type. | The live channel control exited at `ice_transport_service`. A minimal Godot 4.3 script reproduced `Trying to assign an array of type "Array" to a variable of type "Array[Dictionary]"`. Explicit initialization printed `empty_prefix=true` on both pins. | Record the typed-array initialization rule in [GDScript style](../skills/gdscript-style/SKILL.md). |
| Boundary samples can miss short-lived ownership or charge nested work twice. | The direct adapter can enqueue and drain in one poll. A synthetic timing receipt fit each scope separately and exceeded their combined wall interval. | Sample both sides of drain and subtract adapter work from measured receipt waits before testing the summed budget. Record the rule in [testing infrastructure](../skills/testing/references/infrastructure.md). |
| A verification wrapper can wait on its own lease. | The runner finished its individual 4.3 controls, then a category repeat waited under the wrapper's already-held host lock. | Release the wrapper and let runner entry points acquire their own lease, or pass the supported wave owner to nested launchers. |

The current [performance report](../../docs/experiments/session-hot-path-performance.md)
replaces the old Chromium-only scope summary. It records three Web browser
families, both native editor pins, three workload shapes, and the
measurement limits for each memory counter. The archived one-profile
measurements remain available for comparison.

The source audit retains the outstanding families and the release
certification rejection. The ICE issue retains the unobserved browser
transition and its deadline evidence.

The frozen `make gate` printed `"passed": true`. The reference and oracle
suites passed 50 and 26 files respectively. The scoped release bundles
verified 23/23 on both pins and rejected release certification for the
incomplete semantic audit.

Outcome is `findings-acted`.
