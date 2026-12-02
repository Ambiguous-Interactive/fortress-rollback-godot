# Retrospective for route, replay and driver recovery

Main Gate 46808351694 and Devcontainer Verify 46808351712 passed at
`d07c5f2f`. The authenticated issue inventory showed 53 open issues and no
open pull requests.

| Finding | Evidence | Action |
| --- | --- | --- |
| A shared relay backlog can hold a recovered direct link on relay. | `make test-focus SUITE=res://tests/unit/test_signalfish_fallback.gd FILTER=restore_with_other_relay_backlog` returned no direct packet at grace equality and two relay packets where one was expected. The fixed suites passed 41 cases twice on each editor. Removing the new destination gate failed `restore`, which holds that destination's own older envelope. | Keep the readiness grace and check the relay FIFO for the destination before restoring direct. [Networking transport](../skills/networking-transport/SKILL.md) |
| Matching playback bytes can hide missing replay checksums. | Both receipt-staged drop cases preserved every canonical prefix but verified only three of six checksums on each pin. Boundary 3 was the first missing checksum. The repaired callback and expert playback verify all six. The predicted controls and failed-recovery fence still pass. | Restore checksums from completed corrective saves and compare exact expected checksums and playback coverage. [Replay regression](../../tests/unit/test_replay_drop.gd) |
| A callback cancellation reason can masquerade as an operation code. | Both Linux pins reported code 4 and only three completions at the cancelled sync LOAD. Both peer probes reported code 3 at the cancelled SAVE. The installed Linux and exported Chromium probes now report termination and retain the original reasons. | Separate terminal results from diagnostic reasons. Test a dispatch refusal and a waiting result as cancellation causes. [Rollback fundamentals](../skills/rollback-fundamentals/SKILL.md) |

The fallback guide now points to the completed 257-frame asymmetric recording
witness. The longer witness checks ring reuse and a bounded TCP stream hold.
Physical slow-recipient backlog remains under #636. The supported way to
negotiate fresh ICE credentials on the same browser connection belongs to
#638, with its own controls and acceptance.

The first transport-focused run saw 41 passing cases in both engine processes
but returned `source_changed` after a changelog edit. The accepted receipts
came from the frozen transport commit. The existing snapshot fence caught the
edit as intended.

Outcome is `findings-acted`.
