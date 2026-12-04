# Replay resume and mixed browsers

Main at `a1d85ccf` passed Gate 47285118469 and Devcontainer Verify
47285118454. GitHub listed 53 open issues and no open pull requests.

| Observation | Evidence and action |
| --- | --- |
| Finishing a replay can hold a healthy match while another player stops sampling. | The two-peer control reached pending capture with healthy transport. The old UI left Finish disabled and the frame frozen. The Chromium check clicked Resume, sampled an identical confirmed recording, then requested Finish again. Both pins settled with code 0 after delivery and verified the downloaded ending. The rollback skill now records how Resume releases the capture. |
| The playable scene can recover a direct channel with Chromium and Firefox in the same room. | Both editor pins used private relay to repair the held frame before replacement channels carried new input. The browser check verifies canonical state, both identities, and complete teardown. Nightly repeats that two-seat case. |
| The existing replay ownership cases can run using the pinned WebKit GTK bundle. | On both editors, the real WebKit process agreed on all 132 cases in each phase. Each positive phase downloaded and reopened three replay boundaries. The five existing corruption and download controls retained their exact verdicts. Nightly owns these WebKit cases. |
| Timing changes in the P2P launcher can invalidate schedule provenance even when every schedule is unchanged. | The compressed corpus check found that only the launcher entry in `generation_inputs` changed. All 100 case payloads are identical. The timing report uses a sidecar tied to the original receipt digest, and `make test-oracle` passed all 28 test files. |
| Ownership starts before browser preparation and covers all published evidence. | PR #666 review found that a mixed run could reach shared Firefox preparation without the host lease. It also found successful pressure timing beside a newer receipt in a reused output directory. Focused controls cover both boundaries. The testing skill records the lease and companion receipt lifetimes. |
| Source certification still gates the broader replay and browser issues. | `python3 -B scripts/reference/inventory.py --release` exited 1 with an uncovered P2P source family and 705 additional coverage failures. The plan keeps the release gate and points to the next playable mixed-browser scope. |

Outcome is `findings-acted`.
