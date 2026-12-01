# Retrospective for packaged Web sync and peer evidence

Main Gate 46757688191 and Devcontainer Verify 46757688143 passed at
`8ad87f26`. The open PR list was empty.

| Finding | Evidence | Action |
| --- | --- | --- |
| A SAVE can serialize the wrong state while the live state still agrees. | A control corrupting byte zero of snapshot 47 in the installed 4.3 Web project reported `canonical divergence at 48`. Correct exports reported 93 matched saves and 45 restores per run. | Compare the writer bytes with uninterrupted state and corrupt the last SAVE, which does not need a later LOAD. [Oracle validation](../skills/testing/references/oracle-validation.md) |
| A page can overwrite a measured browser or module identity when its fields are merged last. | The revised Chromium controller hashes the delivered response and assigns both measured fields after the page fields. Both pins returned module SHA-256 `c983c1ab229f6b0cf01e0505503fc98b41b4de8d52a352ff59a4c596693559b6`. Both legacy-module controls reached the scene and failed setup. | Keep controller identities authoritative and compare the response with the package member. [Test infrastructure](../skills/testing/references/infrastructure.md) |
| A canceled LOAD is observable separately from an ordinary callback failure. | Both Chromium controls reported step 3 and failure frame 1. The canceled callback returned success, and its retained reader was expired inside and after dispatch. | Keep the complete terminal callback sequence and check retained-view lifetime after the return. [Test infrastructure](../skills/testing/references/infrastructure.md) |
| A page exception may prevent a completion marker. | A page that threw `native-sync-pageerror-control` produced only `TimeoutError` before the fix. Its Chromium log now includes the original exception before the same timeout. | Log page errors when they arrive, before waiting for the terminal marker. [Browser runner](../../experiments/gdextension/sync_browser.cjs) |
| The signed aggregate belongs to the pre-step pacing window. | TLC accepted 69 real transitions on each pin and rejected actual floor, retired-fold and early-advice mutations at transitions 1, 68 and 65. | Keep the bounded projection by its pinned model source and record window, aggregate and recommendation domains. [Pacing observation](../../docs/reference/INVENTORY.md#scoped-pacing-and-network-statistics-audit) |
| Final stage names alone cannot identify a missing spectator boundary. | The original failure recorded both seats reporting joined and the host attachment timeout, with no server acceptance trace. A controlled 4.3 hold preserved both server acceptances and the remote roster while the host stopped polling for 15,020,050 microseconds. All four exact-pin hosted comparison lanes passed. | Join server acceptances with each seat's SDK inventory by player and room. Preserve bounded service windows and partial evidence on failure. [Spectator comparison](../../docs/reference/jobs.md#serial-and-paired-spectator-cells) |

The shared native scenario replaces the separate Linux-only validation path.
The browser probe uses its own fresh export and the actual release addon.
The older spectator artifact lacks the observation needed to explain the
natural timeout. The existing #629 owns that follow-up and CI remains serial.

Outcome is `findings-acted`.
