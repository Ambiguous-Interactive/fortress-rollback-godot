# Retrospective for rendered WebKit and maximum prediction

| Finding | Evidence | Action |
| --- | --- | --- |
| Console silence can coexist with a frozen WebGL surface. | The shader-copy path logged zero WebGL errors in an actual two-peer room. Its six final compositor samples retained the initial green despite completing gameplay. The updated minimal scene also stayed red after Godot logged blue. Implicit swap produced the updated color on both pins. | Verify compositor pixels before and after gameplay against independently confirmed history. Keep the stock Chromium and draw-disabled WebKit controls. |
| Browser receive evidence can outlive the final gameplay record. | The healthy peer's final service poll admitted one more previously sent input at turn 1784. The SDK snapshot ended at 1783. Adding that exact admission made the original validator accept the captured receipt. | Read the SDK ledger after the last service poll while retaining the existing history and transport gates. |
| A short stall witness does not expose send-queue pressure or long-run pacing. | The first admitted 128-frame schedule elicited `WaitRecommendation { skip_frames: 4 }` at operation 411. The final catch-up schedule compared 779 operations and 516 packets, repaired 128 rows and confirmed frame 127 at both endpoints. | Drain outbound acknowledgements while the remote peer withholds input. Allow a single catch-up repair and record pacing with the existing lifecycle observer. See [oracle validation](../skills/testing/references/oracle-validation.md). |
| The suite selector fingerprints readers with dynamic file paths. | `make gate` reported `unresolved_resource` for `tests/oracle/p2p_trace.gd`. The only edits changed numeric validation. Its existing `FileAccess.open(args[1], FileAccess.READ)` call kept the same CLI-owned scenario path. | Refresh the reviewed reader hash and rerun the selector. The unchanged selector test reported `Ran 8 tests` and `OK`. |
| Exact carrier matches from successful rooms leave an earlier expiry unresolved. | The current and historical Firefox rooms and the current mixed rooms passed with canonical history and clean Leave. Neither observer captured a natural expiry. Loopback before, overlap and after controls passed. | Keep the natural warmup, release and post-history issues open. The verified loopbacks support the clock intervals once a natural failure recurs. |

Outcome is `findings-acted`. The browser fixture now measures live canvas
updates and the roadmap links the broader release matrix. The P2P profile
report qualifies the largest supported prediction window under the exercised
two-endpoint schedule.
