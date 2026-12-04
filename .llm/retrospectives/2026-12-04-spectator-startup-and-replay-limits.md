# Spectator startup and replay limits

Main at `3d54864e` passed Gate 47274108555 and Devcontainer Verify
47274108557. GitHub listed 53 open issues and no open PRs.

| Observation | Evidence and action |
| --- | --- |
| A single immediate poll cannot distinguish a retried OFFER from a delayed duplicate ACCEPT. | Both Chromium viewers serviced an empty relay 61 times over more than one second before the host could send the next OFFER. Four offers occupied one 88-byte slot. Removing OFFER coalescing reproduced four slots and 352 bytes. The transport skill now calls out the full idle interval and canonical playback. |
| Accepting a late replay finish could permanently stop a healthy match. | The first omitted frame returned OK instead of HISTORY_UNAVAILABLE and made the next advance impossible. The same online entry point now refuses the unavailable boundary before entering finish mode. The exact-cap control keeps its final checksum and the late request preserves the downloadable bytes. |
| The older relay and session issues retain upstream acceptance dependencies. | `python3 -B scripts/reference/inventory.py --release` returned exit 1 with an uncovered P2P source family and 705 further coverage failures. The plan still points to #13 and the exact release prerequisites. |

Outcome is `findings-acted`.
