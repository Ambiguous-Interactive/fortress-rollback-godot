# Retrospective: 2026-12-08 observable receive silence

## Work Under Review

- Scope: PR #719, merged as `a395e3c6`. Six files, +213/−2:
  `signalfish_webrtc.gd` exposes `receive_blocked()`, `signalfish_fallback.gd`
  restarts the receive watch on unobserved direct polls, two unit suites
  (190 lines), the fallback guide, and one knowledge entry.
- Trigger: incident (#685's recurring healthy-room fallback) plus corrections
  (two independent reviewers found the same hole in the first fix).
- Evidence base: Nightly
  [47978536570](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/47978536570)
  archived room receipts replayed through the shipped verifier; `make gate`;
  `make test-changed` (46 suites); both pinned engines; mutation runs of each
  guard; grouped qualification `CONTROLS: success` / `MATRIX: success`
  ([run 48157319248](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/48157319248)).

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The healthy-room fallback was not a remote route failure at all. Every unintended transition is `receive_silence` 11–98 ms past the 1,200 ms window on an open channel, and four remote slots fire in one poll with one shared `last_direct_us`. A shared receipt clock means one local receive loop stopped, not four peers. | fact | Replaying `4.7.2-online-mesh-8-mixed-browser-healthy.log` from nightly `47978536570`: page 7 activations for slots 0/4/5/6 all at `transport_us` 5,810,160 with `last_direct_us` 4,599,160. |
| 2 | A watch that measures "time since last accepted receipt" silently measures the adapter, not the peer. The direct adapter retains a refused inbound packet and stops reading the socket, so every peer's clock freezes together; the watch then declares them all silent. | technique | Before the fix, `tests/unit/test_signalfish_fallback_receive_pressure.gd::retained_receive` failed 5 assertions with `relay_peers [V]`; the `unobserved_silence` control still selected relay exactly at the window. |
| 3 | The poll that *clears* a retained head is just as blind, and accepting the retained packet refreshes only its sender. My first fix and its test both missed this because the test watched a single peer. | technique | `tests/unit/test_signalfish_fallback_recovery_gap.gd::other_peer_recovery_gap`: before `13fa2c24`, the second peer selected relay on the recovery poll (`actual [V, W] expected [W]`). |
| 4 | A test with one watched peer cannot see a per-peer clock refresh bug. Coverage needed a third seat and a long gap between polls; the review caught it, not the first test. | technique | Same case; two remotes (`M.V`, `M.W`) required, and the gap had to exceed the window (200 vs a 20 µs window). |
| 5 | Writing the red case first paid off twice: the first red run localized the mechanism, and mutation runs afterwards proved each guard load-bearing (`within_poll_block` alone fails when the in-poll flag is dropped; all four fail without both guards). | technique (reinforce) | Mutation table in the PR comment; unmutated tree green on both pins. |
| 6 | A single-peer variant left uncommitted was not load-bearing, so committing it would have added a test with no distinct failure. | technique | Dropping the in-poll guard failed only `within_poll_block`; the single-peer `recovery_gap` case stayed green. |
| 7 | `gh run view --json jobs` for a run with a `Qualification matrix` reusable workflow lists jobs as `Qualification matrix / …`; the CONTROLS/MATRIX verdict lives in the `Qualification summary` job log, not the job conclusion. | fact | `gh run view 48157319248 --job 147805313614 --log` printed `CONTROLS: success` and `MATRIX: success`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Recorded the trace signature and the "unread interval is not silence" rule. | `../knowledge/transport-tooling.md` | `make lint-llm` |
| 2 | Documented the watch's observable-silence contract, including the clearing poll, in the fallback guide. | `docs/signalfish-fallback.md` | `make lint-llm`; `make lint-source` |
| 3 | Encoded the retained-head, recovery-gap and within-poll shapes as deterministic cases with a paired unobserved-silence control. | `tests/unit/test_signalfish_fallback_receive_pressure.gd`, `..._recovery_gap.gd` | Both fresh runs, both pinned engines; 5 red mutations. |
| 4 | Made the adapter report its blocked state at the interface, so the router can reason about observability instead of wall time. | `addons/fortress_rollback/transport/signalfish_webrtc.gd` | `make gate` (`compile-gd` 0 unexpected). |
| 5 | Replied to both reviewers with the reproduced failure and the guard mutation table. | PR #719 comments | Thread resolved; OpenAI review on the final head reported 0 findings. |

## Prune Ledger

- Fixed at source: the fallback guide's silence paragraph now states the
  observability rule once, instead of leaving it implicit in code comments.
- Retired: the uncommitted single-peer test variant (no distinct failure).
- Considered, kept: the 2026-12-04 knowledge entry "budget direct silence and
  peer expiry together". This work narrows it rather than contradicting it: the
  budget still applies, but only to time the adapter actually observed.
- Budget: knowledge remains at nine topic files; nothing merged.
- Verify-on-touch: re-ran the retained-head, recovery-gap and within-poll cases
  on both pins, and `make gate`.

## Outcome

- State: `findings-acted`
- The production fix is merged and locally synchronized (`HEAD == origin/main`).
- Remaining: #685 stays open for the hosted x64 re-qualification. If the next
  Nightly still fails the healthy arm, the next hypothesis is the direct
  adapter's per-poll receive budget (8 packets with seven peers per poll).
