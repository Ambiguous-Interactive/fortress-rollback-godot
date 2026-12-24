# Retrospective: 2026-12-24 wide-mesh recovery wait budget

## Work Under Review

- Scope: align the wide-mesh browser witness's post-release direct-restoration
  wait with the three large-room SDK pair-recovery attempts and the direct
  restore grace; add a deterministic Node regression around the actual wait call.
- Issues addressed: #38 and #75 (browser mixed-path recovery), #44 (launch
  queue blocker).
- Investigation: main Nightly 51499928931 failed the 4.3 mixed eight-seat
  Chromium role room at `online_wide_mesh.cjs:303` because page 0 still reported
  slot 6 in `relay_peers` at the 30 s post-release deadline. The archived room
  released held signaling 22.4 s after the fault and recorded 18 peer
  connections (11 closed) against 14 (7 closed) on healthy pages. The first 30 s
  SDK recovery attempt expired during the hold, and the replacement channel
  opened near the old deadline while fallback still listed slot 6.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The post-release wait was 30 s, one attempt, while production grants three 30 s large-room attempts with 500 ms retry gaps and a 1 s ready grace before restoring direct. A first attempt consumed by held signaling can expire before release, leaving a later attempt to complete after the old deadline. | test harness budget defect (fixed) | The hosted artifact archived page 0 with `relay_peers=[slot 6]`, replacement channel open, all seven direct slots present, and `timeout 30000ms exceeded`; `Lobby.pair_recovery_timeout_ms(8)=30000` and `Lobby.LARGE_MESH_PAIR_RECOVERY_MS*3=90s` are pinned by `test_online_route_startup.gd::large_room_recovery_budgets`; SDK `pair_recovery_retry_msec=500` is in the pinned SDK revision in `docs/reference/pins.json`. |
| 2 | Raising only the final wait would leave the absolute room deadline at 120 s, which can be shorter than held-signaling setup plus retries and the restore grace. | room deadline mismatch (fixed) | `boundedRoom` now uses the explicit `WIDE_MESH_RECOVERY.room_timeout_ms` (180 s), pinned through the exported wrapper in the Node regression. |
| 3 | The Node regression drives the real `runWideMesh` wait path and exported `boundedRoom` wrapper, and fails against the old 30 s value with `post-release wait covers the replacement attempts, retry gaps and restore grace`, then passes at 92.5 s; four-seat rooms retain 30 s. | regression coverage (fixed) | New `wide mesh post-release wait covers every large-room recovery attempt` case in `webrtc_instrument.test.cjs`; temporary 30 s constant produced the named assertion failure before restoration. |
| 4 | No production fallback behavior changed; the four-seat silent-room route and probe rules remain untouched, and four-seat witness waits keep 30 s. | scope boundary (verified) | Candidate diff touches only the browser witness and its Node regression/docs; focused four-seat silent room remains on the same production bytes. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Derive the wide-mesh post-release wait from three 30 s attempts, their 500 ms retry gaps and 1 s restore grace (92.5 s) for more than four seats, retain 30 s for four seats, and raise the absolute room bound to 180 s. | `scripts/reference/browser/online_wide_mesh.cjs` | Node regression captures the actual timeout passed to the final `wait` call for 4 and 8 pages and the boundedRoom deadline; an earlier local single-core room timed out at the old post-release wait. |
| 2 | Add a deterministic Node regression for the wait and room budgets. | `scripts/reference/browser/webrtc_instrument.test.cjs` | Red with a temporary 30 s value (named assertion), green with 92.5 s. |
| 3 | Document the witness budget and its hosted failure history. | `docs/signalfish-fallback.md` | `make gate`, Node instrument tests, focused browser receipt. |

## Prune Ledger

- Fixed at source: wide-mesh witness timeout now derives from the documented
  recovery attempts and restore grace instead of a separate hard-coded 30 s.
- Retired: no speculative fallback probe retry was reintroduced; the reverted
  direct-probe behavior stays out of production.
- Verify on touch: `node --test scripts/reference/browser/webrtc_instrument.test.cjs`,
  focused `--online-wide-mixed-browser --version 4.3`, `make gate`, and grouped
  qualification.

## Outcome

- State: findings-acted.
- Follow-ups: four-seat silent room remains a required focused qualification
  control because it exercises the untouched production fallback route.
