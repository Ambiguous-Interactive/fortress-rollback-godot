# Retrospective: 2026-12-09 plan_revision exclusion

## Work Under Review

- Scope: PR #734 (`Record the plan_revision exclusion`). Four files, +33/−8:
  the strict baseline decision in `docs/signalfish-fallback.md`, the
  transport-tooling knowledge entry, the `warmup_trigger` fixture parameter, and
  the pinned trigger case.
- Trigger: launch queue #44's second ready task after #685's hosted x64
  qualification blocked. #727 asked whether a `plan_revision` warmup transition
  belongs in the fault-free claim and required a pinned case plus an archive
  replay.
- Evidence base: focused and module `test_online_example_probe` runs; 144
  archived wide-mixed receipts replayed under the old and current rules;
  `make gate`, `make lint-source`, `make lint-llm`; PR-tier Gate and the
  merge-queue grouped qualification on the final head.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The strict baseline is the right decision. A `plan_revision` is a control-plane route change, not a channel fault, but it still records relay delivery, and a supported fault-free room should need no relay transition. | decision | The issue's revisit trigger names a plan_revision-only rejection; no such receipt exists. |
| 2 | The trigger is not in the generic receipt. Only the eight-seat mixed route trace records `first_activations`; qualifying a plan revision would require a new receipt field and a narrower rule for every room. | fact | `online.cjs` sets `observerRoutes` only for `exactRepair && count === 8`; the baseline check reads `relay_peers_seen`. |
| 3 | The fixture was modeling only `receive_silence`. A plan_revision case would have passed the same rejection without proving the trigger was the intended shape. | technique | `wide_mesh_fixture._activation` hard-coded `trigger: 'receive_silence'`; the new parameter labels both. |
| 4 | The archive replay is a no-op under the decision, as expected. 144 receipts (82 four-seat, 62 eight-seat) produced 127 accepts under both rules and 0 verdict changes; the two non-empty-baseline rooms were already rejected by the old rule. | fact | `progress/session-727-replay.py`; counts in issue #727. |
| 5 | The 2026-12-09 Nightly failure is not this decision. Both rooms' unexpected transitions are `receive_silence`; the 4.3 healthy room ran at 1.5–1.7 confirmed frames/s against a 1.2 s window, while the passing 4.7.2 healthy room ran at 3.0–3.3. | fact | `progress/session-727-685-diagnosis.py`; issue #685 comment 7557753871. |
| 6 | The issue's three acceptance points fit one small PR: decision record, pinned fixture/test, and replay. No production code change was needed. | technique | `make gate` green; grouped qualification green. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Record the exclusion and its rationale. | `docs/signalfish-fallback.md` | `make lint-llm`; `make lint-source`. |
| 2 | Replace the pending question with the decision. | `.llm/knowledge/transport-tooling.md` | `make lint-llm`. |
| 3 | Let the fixture label a warmup activation with either trigger. | `scripts/reference/wide_mesh_fixture.py` | The new test asserts the recorded trigger. |
| 4 | Pin both triggers and keep the clean-room control. | `scripts/reference/test_online_example_probe.py` | 3 focused tests and 41 module tests pass. |
| 5 | Replay the archive and report 0 verdict changes. | issue #727 | 144 receipts; 127 accepts under both rules. |
| 6 | Record the fresh #685 cadence diagnosis instead of treating it as a baseline decision. | issue #685 | Artifact checks and the frame-rate table. |
| 7 | Distill the cadence check into the transport-tooling knowledge. | `.llm/knowledge/transport-tooling.md` | `make lint-llm`; linked issue comment. |

## Prune Ledger

- Fixed at source: the knowledge entry no longer says #727 is pending; the
  decision is recorded next to the baseline rule.
- Added: one cadence row. It separates a fixed silence window from the room's
  measured input rate, so a slow hosted run is not diagnosed as a channel fault.
- Retired: the open question in the fallback guide. The issue closes with the
  decision, not a follow-up.
- Considered, kept: no new skill or check. The deterministic check is the
  fixture case; prose no longer carries a pending decision.
- Budget: knowledge remains at nine topic files; no new files.
- Verify-on-touch: re-ran the focused and module tests, `make gate`,
  `make lint-source`, and `make lint-llm`.

## Outcome

- State: `findings-acted`
- PR #734 merged as `4e592c8e113a931e37ca6624a7b5c6c70dc4dd09`.
- PR head `5e3de561` Gate run 48346359776 succeeded; Devcontainer Verify run
  48346359945 succeeded. Merge-group run 48347862316 printed
  `CONTROLS: success` and `MATRIX: success`.
- #727 closed with the decision and replay evidence. #685 remains the launch
  head with the hosted x64 cadence hypothesis.
- Local `main` equals `origin/main` at `4e592c8e`.
