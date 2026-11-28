# Retrospective — 2026-11-28 WebKit recording and drop history

## Findings and actions

| Finding | Evidence | Action |
| --- | --- | --- |
| WebKit's mesh and rendering failures had separate causes in the recording fixture. | Without local STUN, the Godot 4.3 WebKit room stopped at `wait_timeout_connect_mesh`. With local STUN it reached frame 257 and then failed its console check on GTK WebGL self-blits. With scene drawing disabled the label passed all three rooms on both pins. | Keep local STUN and scope the render switch to the empty WebKit recording fixture. The [browser setup](../../docs/signalfish-webrtc.md) records the tested scope and retains the console check. |
| Selecting WebKit in a launcher test leaves the page's initialization options untested. | The mocked launch passed when it discarded both initialization calls. After adding the assertions, forcing the render flag off rejected WebKit and forcing it on rejected the mixed Firefox and Chromium pair. The instrument suite passed all 163 tests. | Check the option sent to each page. Preserve both browser paths as controls. |
| Agreement between an encoder and decoder can preserve the same wire mistake. | Independent Python packing matched the three added Godot barrier vectors. Comparison against the previous commit found all eleven earlier packet and projection pairs unchanged. | Pin the witnessed inventory, donor plan and final history chunk in the existing fixture. Exercise truncation and add the case to the exported inventory. |
| A filtered Cargo run can exit successfully with zero matching tests. | Review caught an unguarded filter in the initial command. The revised command selected the manifest toolchain and printed `1 passed; 0 failed` for each exact upstream test. | Document the invocation and record the match-count guard in [oracle guidance](../skills/testing/references/oracle-validation.md). |
| Native runner fan-out can exceed a restricted CPU mask. | A three-CPU backfill run with default fan-out recorded shard watchdog failures without engine errors. Running the same 4.3 suite with one job returned `"passed": true`. | Record the serial backfill command and size the job count to the [available CPU mask](../skills/testing/references/infrastructure.md#faster-local-iteration). |
| A live recipient protects the donor row it still needs. | The pinned comparison reported Godot tag 5 replaced by tag 23 while tag 8 and its original bytes remained resident. The donor's Goodbye caused refusal with the exposed replay preserved. | Link the physical retention and membership cases from the [source comparison](../../docs/oracle-p2p.md#donor-retention-at-the-live-recipient-bound). Remove stale qualification entries from the supported scope and plan. |

## Outcome

State is `findings-acted`. The scoped WebKit recording witness and retained
history evidence are documented. The broader browser, codec, and release
gates remain in their owning issues. Issue #565 owns rendered WebKit rooms.
The native expiry investigations still need matching natural directed-link
evidence.
