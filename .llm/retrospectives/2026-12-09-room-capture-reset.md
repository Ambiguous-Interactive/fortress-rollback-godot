# Retrospective: 2026-12-09 room capture reset

## Work Under Review

- Scope: PR #730 (`Reset the wide-mesh capture between rooms`). Nine files,
  +213/−22 across two commits: the room-summary reset in `online_bridge.gd`, a
  deterministic unit case, a silent-room browser reuse control, its receipt
  validator and negative controls, the wide-mesh limits text, and the
  fallback/online-example guides.
- Trigger: launch queue #44 head #685 was blocked on a scheduled x64 Nightly, so
  the session took ready follow-up #728 from the 2026-12-08 retrospective.
- Evidence base: unit case `fresh_room_capture`; focused silent-room browser
  runs on Godot 4.3 and 4.7.2; the full 4.7.2 wide-mesh suite; `make gate`,
  `make test-reference`, `make lint-llm`, `make lint-source`; PR-tier Gate and
  merge-group qualification on the final head.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The leak was not only `mesh_relay_peers`. `mesh_queue_samples` and `turn_queue_bytes` also use running maxima, so a reused page would inherit the first room's queue peaks even after the relay list was fixed. | fact | The pre-fix unit case failed nine assertions: relay history plus all eight sampled and turn peaks. |
| 2 | A browser reuse control must resume the page after `pause_lobby`. The first attempt timed out in `connecting` because `finish()` freezes physics for its stable last sample. | technique | The first focused run timed out at the second room's create; adding `resume_lobby` reached gameplay and the empty baseline. |
| 3 | `window.fortressResources` accumulates across rooms on one page. The second room's teardown must require every recorded resource closed, not a fixed socket count. | technique | A passing second room reported 21 channels and two sockets, all closed; a fixed `websockets == 1` check rejected it. |
| 4 | The control is non-vacuous. Reverting only the reset makes the shipped verifier reject the second room with `wide mesh reuse control inherited relay history`. | fact | Pre-fix browser run failed with that message; the fixed run passed on both pins. |
| 5 | The first room's history and the second room's empty baseline are independently observable. | technique | 4.7.2: first room history non-empty, second pre-start baseline `[[], [], [], []]`; 4.3 the same. |
| 6 | The later Nightly is fresh #685 evidence, not a regression from this slice. The 4.3 eight-seat healthy room failed with relay history; the 4.7.2 eight-seat healthy room passed; the 4.7.2 Chromium role room timed out before correction. | fact | Nightly 48221274678 on `9342fb7c`; replay of the archived 4.3 room reproduces the verifier diagnostic. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Reset the relay list and both peak dictionaries when the match changes. | `scripts/reference/browser/online_bridge.gd` | `fresh_room_capture` passes; pre-fix fails. |
| 2 | Reset before every publish, not only in the connection wrapper. | `scripts/reference/browser/online_bridge.gd` | The native connection path cannot publish stale capture; `_process` calls the reset before the only publish. |
| 3 | Pin the per-publish same-room no-op and two consecutive new rooms. | `tests/unit/test_online_callbacks.gd` | 22 assertions, twice. |
| 4 | Leave and rejoin a second room on the same pages after the silent relay room. | `scripts/reference/browser/online_wide_mesh.cjs` | Both pins reached a playing mesh second room and clean teardown; full 4.7.2 suite passed. |
| 5 | Require the control for current silent runs and validate the pre-start baseline. | `scripts/reference/online_example_probe.py` | 17 rejected controls per pin, including missing control, inherited history, and not-mesh. |
| 6 | Replace the fresh-page operator advice with the reset contract. | `docs/signalfish-fallback.md`, `docs/online-example.md`, `.llm/knowledge/transport-tooling.md` | `make lint-llm`, `make lint-source`. |

## Prune Ledger

- Fixed at source: the capture now resets with the scheduling summary, so the
  producer cannot publish a previous room's relay or queue history.
- Retired: the "start a fresh browser page" workaround in the fallback guide.
- Considered, kept: the separate per-room `mesh_setup` capture. The connection
  path overwrites it; it is configuration, not an accumulating counter.
- Budget: no new skill. The rule is enforced by the unit case and the browser
  control, so prose does not carry the check.

## Advisories accepted after re-review

The fix-diff re-review confirmed the reset ordering and unit reachability
resolved. It raised these remaining items. They are recorded as advisories, not
defects in this slice:

- The suspension return still exits before the reuse control, but `silent` and
  `suspensionRole` are mutually exclusive in the only caller; a future mode
  that combines them must extend the guard.
- The second-room `playing` sample proves the mesh plan, not direct links or
  bounded queue peaks. The decisive reset evidence is the pre-start baseline;
  the unit case pins the queue clear. Requiring direct links there would turn a
  legitimate second-room warmup into a false failure.
- `validate_wide_mesh` still assumes the main receipt shape and can raise
  `TypeError` on a malformed synthetic reuse block. The browser producer and
  the fixture emit the shape; this is harness input validation, not production
  packet handling.
- The second room shares the first room's 120 s bound. The measured silent step
  is 34.0 s total for both rooms, leaving 86 s of headroom; the next step is a
  separate deadline only if CI shows a slow second handshake.

## Outcome

- State: `findings-acted`
- PR #730 merged as `f01b6afffe2f9c74835ad5fd2e77de433185588c`.
- PR head `75ca8e30` Gate run 48228868261 succeeded. Merge-group Gate run
  48232034667 succeeded and every Qualification matrix job passed.
- CodeRabbit rate limited on `75ca8e30` (`Result: Rate limited - Review rate
  limited`, all steps skipped); the earlier head `015f3c97` had a CodeRabbit
  approval with no actionable comments, and both OpenAI reviews reported zero
  findings. The rate-limited head is unavailable coverage, not a clean result.
- Remaining: #685 keeps its acceptance. The next session starts from the
  2026-12-09 Nightly evidence: 4.3 eight-seat healthy relay history and the
  4.7.2 eight-seat Chromium role timeout. #727 still owns the `plan_revision`
  baseline decision.
