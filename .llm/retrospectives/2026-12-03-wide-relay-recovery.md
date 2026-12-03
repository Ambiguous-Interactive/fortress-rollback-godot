# Retrospective for wide relay recovery

Main started at `414ccd6a` with no open PRs.
[Gate 46999677104](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46999677104)
and [Devcontainer Verify 46999677365](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46999677365)
had passed.

| Observation | Evidence and action |
| --- | --- |
| The lobby roster and the session configuration each own a player count. | The focused `wide_relay` baseline returned `ERR_INVALID_DATA` for four and eight seats. It passed at two. Set the session count from the already validated profile and reserve the game's actual snapshot size. The lobby regression decodes one distinct handshake token and destination per remote seat for all counts from two through eight. |
| Broadcast makes a room handle copies for every recipient even when the application names only one recipient. | An eight-seat Chromium run on 4.3 ended before its first confirmation. Three endpoints reported timeout and the related four-seat run carried broadcast opcode `0x85`. After enabling the existing private route for GDScript, `make test-focus SUITE=res://tests/unit/test_signalfish_relay.gd` passed 17 cases in both fresh processes on 4.7.2. The incomplete-plan control still broadcasts. |
| Ordinary SDK work can share the poll that observes a stale carrier. | The raw 4.3 receipt recorded one stale refusal and one unrelated 119-byte receive. The updated bridge drains ordinary traffic before taking the isolated sample. [Transport tooling](../knowledge/transport-tooling.md) records the reusable procedure. |
| Seeing some traffic from every sender does not establish correction coverage. | The browser now holds inputs until every remote has supplied the first speculative frame. The verdict independently decodes the released samples and compares the repaired same-frame save against the original input histories. Its mutation controls reject missing senders and changed saved bytes. |
| Pausing all browser clients can create a second outage before the planned socket cut. | Eight seats confirmed through frame 32 or later, then two expired during the shared-browser pause. Capture the first verified input span for each sender and pause only the selected seat around the cut and stale injection. This leaves the other seats available to service liveness. |
| Drawing eight software-rendered views can dominate a network fixture. | The selected-seat pause still failed once before the cut, with a 1,643,025-microsecond service gap. Disabling drawing in the eight-seat fixture allowed both pins to finish under the same protocol deadlines. |
| The browser can report its original WebSocket closed before the SDK clears the room. | In an eight-seat 4.7.2 repeat, browser page 4 retained the room ID on its first sample. Its next sample had the same frame 42, confirmed frame 34, and empty queues, with the room ID cleared. The fixture now waits for both conditions while the separate reconnect observer stays live. |

The [pinned browser launcher](../../docs/signalfish-relay.md#browser-reconnect-qualification)
with `--relay-reconnect --offline` returned
`{"passed": true, "engines": ["4.3", "4.7.2"], "runs": 2}`.
The source-bound receipt has SHA-256
`934e6348425f00f4b38d2d7200d4a2b8e9e686648c169e66c404dd9bf7c160d4`.
Each pin ran 2-, 4-, and 8-seat rooms. Across all six cells the verdict
checked 1,344 confirmed states, rejected 58 receipt mutations, and closed
62 signaling sockets. The selected eight-seat interruption cleared 128
queued sends on each pin.

The [relay guide](../../docs/signalfish-relay.md#browser-reconnect-qualification)
supersedes the two-player description of the launcher. The online guide
specifies which rooms offer file capture. Existing replay files retain their format.
The [plan](../../PLAN.md#open-work) keeps relay membership, established ICE
failure, and broader browser release qualification in their existing issues.

## Stale carrier sample

The first 4.3 two-seat run of `signalfish_webrtc_probe.py --relay-reconnect --offline`
recorded this queue change during the same SDK poll as the stale injection.

| Relay observation | Before | After |
| --- | --- | --- |
| Frame | 8 | 8 |
| Confirmed frame | -1 | -1 |
| Rejected carriers | 0 | 1 |
| Receive packets | 0 | 1 |
| Receive bytes | 0 | 119 |

The stale carrier reported `WRONG_SOURCE` and the gameplay bytes matched.
Draining ordinary SDK traffic before sampling isolated the stale carrier.
The final verdict requires the rejection counter to increase by one and
the queue and gameplay state to match across the isolated poll.

Outcome is `findings-acted`.
