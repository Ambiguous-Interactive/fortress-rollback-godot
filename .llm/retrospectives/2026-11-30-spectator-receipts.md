# Retrospective for terminal spectator receipts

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

Outcome is `findings-acted`.
