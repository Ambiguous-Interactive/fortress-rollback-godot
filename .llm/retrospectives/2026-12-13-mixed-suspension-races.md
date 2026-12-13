# Retrospective: 2026-12-13 mixed-browser suspension races

## Work Under Review

- Scope: the red Nightly Axes mixed-browser suspension rooms, issue #756, and
  the Chromium/Firefox witness. Files: `scripts/reference/browser/online.cjs`,
  `scripts/reference/browser/online_mesh_suspension.cjs`,
  `scripts/reference/browser/online_mesh_suspension.test.cjs`, and
  `.llm/knowledge/transport-tooling.md`.
- Trigger: Nightly Axes 49061845069 failed on main at `eeb272c8` in both the
  4.3 and 4.7.2 Chromium/Firefox mixed jobs. The same suspension step failed in
  six earlier nightlies.
- Evidence base: nightly 49061845069 and its artifacts; earlier nightlies
  48955597686, 48953900139, 48952259614, 48949718242, 48947160780 and
  48945394419; local focused runs on both pins; `make gate`, `make
  test-reference` and the Node witness test.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The four-seat suspension room can accept a restored route at a confirmed frame that is ahead of the shortest retained input history. The Python canonical check then rejects a valid browser receipt. | harness | Local 4.7.2 baseline: the browser returned `passed: true`, but the validator raised `suspended mesh lost bounded confirmation`; the accepted `after` sample reached confirmed 206 while the shortest per-seat input history had 203 rows. |
| 2 | A CDP debugger pause stops a Chromium renderer, not one Playwright page. Two Chromium suspension seats shared a browser process, so pausing one froze the other and its healthy direct link stopped carrying input. | harness | The hosted 4.3 failure timed out in the `during` wait with `relayPeers: []`; the failing pages were the two seats other than the paused page and its Firefox partner. The local 4.3 focused run passes when each Chromium seat has its own process. |
| 3 | The hosted 4.3 and 4.7.2 jobs fail at different stages of the same room, so the fix must cover both the route sample and the canonical history, not only one assertion. | fact | Nightly 49061845069: 4.3 failed the browser `during` wait; 4.7.2 failed the Python `after` check. |
| 4 | A fixed browser identity list cannot describe a room that launches an extra Chromium process. | harness | The suspension room now launches two Chromium browsers and one shared Firefox browser; the receipt names one pinned version per engine and the per-seat version list keeps the four allocations. |
| 5 | The local run reproduces the hosted 4.7.2 failure on the unmodified main tree, so the repair has a red check rather than only a flaky hosted signal. | fact | `.cache/reference/results/focused-472-baseline/run.log` ends with `ValueError: online example step browser_mesh_4-mixed-browser-suspended failed after 21347484 us: suspended mesh lost bounded confirmation`. |
| 6 | A barrier alone does not repair a frozen sample: the accepted route sample stores its own input array. The history must be bound to the sample after it covers the frontier. | technique | The first local fixed run still failed with after confirmed 220 and common 216 because the barrier waited on live inputs but returned the old sample. The second version binds the covering history; 4.7.2 passes with confirmed 214 and common 226, and 4.3 passes with confirmed 215 and common 232. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Give each Chromium seat its own browser process in a suspension room and assert the two-process allocation. | `scripts/reference/browser/online.cjs` | 4.7.2 and 4.3 focused rooms pass; the assertion runs before the room. |
| 2 | Wait for every page's retained history to cover the accepted frontier and bind that history to the accepted sample. | `scripts/reference/browser/online_mesh_suspension.cjs` | 4.7.2 and 4.3 focused rooms pass; `online_mesh_suspension.test.cjs` covers the frontier predicate and the binding. |
| 3 | Keep the paired browser identity stable while the room launches an extra Chromium process. | `scripts/reference/browser/online.cjs` | Both focused receipts name the pinned Chromium and Firefox versions and the four seat versions. |
| 4 | Record the renderer-freeze and history-lag facts. | `.llm/knowledge/transport-tooling.md` | The row cites nightly 49061845069 and the local red/green runs. |
| 5 | Track the failure class and the acceptance check. | #756 | The issue records the red run, the contract, and both focused cells. |

## Prune Ledger

- Fixed at source: the witness assumed a browser process is isolated to one
  page and that a route sample's own input history is the room's complete
  history. Both assumptions are gone.
- Added: one process assertion, one frontier predicate, one sample binding,
  one Node test, one knowledge row and issue #756.
- Considered but out of scope: the 8-seat mixed rooms and the healthy/chromium/
  firefox 4-seat rooms keep the shared browser processes. They do not pause a
  page, so the freeze does not apply.
- Verify-on-touch: `make gate`, `make test-reference` (56 files, 0 failed), the
  Node witness test, and focused 4.3/4.7.2 rooms.

## Review

- The fresh-context adversarial review is the diff plus #756. It checks the
  shared-process path, the browser identity contract, the barrier's failure
  mode, and the sample binding. A timeout in the barrier fails the room instead
  of accepting a short history.
- The local red and green receipts are archived under
  `.cache/reference/results/focused-472-baseline`, `focused-472-fixed`,
  `focused-472-final` and `focused-43-fixed`.
- Hosted review limits: the local focused rooms use the same pinned browsers,
  engines, server and protocol as the hosted jobs, but the Nightly dispatch is
  the qualification surface. #756 records the dispatch result.

## Outcome

- State: findings-acted
- Follow-ups: #39 keeps the same-candidate WebKit profile as the next launch
  task. #75 keeps live relay congestion, asymmetric routes and terminal SDK
  cases.
