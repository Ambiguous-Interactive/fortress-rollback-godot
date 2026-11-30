# Retrospective for spectator and WebKit qualification

The session started from main `30e838f3`. Gate 46353131567 and Devcontainer
Verify 46353131458 both concluded `success`. The repository had zero open
pull requests.

| Finding | Evidence | Action |
| --- | --- | --- |
| A completed launcher attempt can leave its active marker behind. | The SHA-256-verified ZIP for artifact 15345179678 contained `{"passed":false,"failure":"in_progress"}` beside `runnerFailurePhase:"replacement"` and the seated SDK join deadline. | Publish a terminal receipt after cleanup on success and failure. The failure path records logs and selected scenario from the current attempt. |
| A close failure can change the observer's exit code and hide its starting verdict. | The first fresh review reproduced a malformed page result followed by close failure. The follow-up reproduced a page error and an intended admission rejection with an acknowledged disposal abort. | Record the browser's pre-close status. Run the same report checks even when close fails. Keep the close cause beside the originating failure. |
| A failed verification can remove the last copy of a completed export. | A forced export verification error occurred after `export/index.pck` was written. The next startup failure test occurred after successful preparation. | Record available exports before removing scratch. Register each retirement callback before starting its resource. |

The [infrastructure evidence guide](../skills/testing/references/infrastructure.md)
now describes atomic terminal publication, the export snapshot boundary and
validation using the original exit status. It replaces the less specific
cleanup guidance in that paragraph.

The regression suite uses `PYTHONPATH=scripts/reference:scripts python3 -m unittest
test_spectator_failure_receipt test_spectator_browser test_signalfish_spectator_live`.
It reported `Ran 25 tests` and `OK`. The browser controls also drove real
Chromium and the pinned local SignalFish server.

The fresh-room witness first stalled while the host waited for an observation
written only in the independent viewer context. The controller now sees the
viewer observation before acknowledging it in the host context. The isolated
run on both Godot pins then recorded `prefix=42`, `equality_accepted=0`, and
`fresh_prefix=48`. The original room and fresh restart both closed their
seated and viewer sockets.

The WebKit versions from builds 2370 and 2388 both identify as WebKitGTK 2.55.0.
The [bare framebuffer control](../../docs/reference/webkit-animated-blit.html)
recorded 19 errors on 2370 and zero on 2388 when only the built browser changed.
The [rendering guide](../../docs/signalfish-webrtc.md) records the stock template
hashes and replaces the earlier implicit-swap instructions. To qualify the
scope, the asymmetric rooms also required updated compositor pixels,
canonical input history and clean teardown on both Godot pins.

The first grouped run stopped at the shared Node controls. Four in-process
spectator tests reported `Cannot read properties of undefined (reading 'write')`.
The observer threw a CLI write error instead of its captured cleanup cause.
The CLI reporter now writes the diagnostic when it handles the original
failure object. The browser integration guide names the same three Node
control files the grouped transport command runs.

Outcome is `findings-acted`.
