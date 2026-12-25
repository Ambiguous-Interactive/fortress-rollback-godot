# Retrospective: 2026-12-25 product outcomes and task graph

## Work Under Review

- Scope: outcome-first GOAL and verification policy, developer journey scorecard,
  clean-project onboarding smoke, periodic hot-path scorecard, product-health
  report, retrospective/workspace/testing guidance, and task-graph reconciliation.
- Trigger: large harness/process change and user correction after ten days of
  audit/verification drift.
- Evidence base: `progress/session-810-product-outcomes.md`, issue #44 history,
  closure suites on Godot 4.3/4.7.2, oracle/queue/P2P probes, onboarding and
  hot-path receipts, `make gate`, `make test-reference`, and scorecard checks.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The session loop optimized green audit slices over product outcomes: Dec 15-25 merged 40 PRs, only 4 touched `addons/` (+120/-21), 35 subjects were audit/verify/record/extend; #44 reported no ready task after #762 while the task chain stayed open and the previous retrospective supplied next audit candidates. | rule / harness | `git log --since=2026-12-15 --until=2026-12-25 --numstat`; retros 2026-12-15..25; #44 comments; new `scripts/product_health.py` reported `health: replan` on the last three pre-session merges |
| 2 | Task templates acted as append-only logs: implementation and tests existed while every checkbox stayed open, so #44/#43 dependencies never cleared even though `docs/supported.md` declared the driver/expert API, replay, spectator playback and drop supported. | process / task graph | issue bodies #25/#26/#27/#28/#29/#40 before closure; `docs/supported.md`; `.cache/reference/results/closure-4.3.json` and `closure-4.7.2.json` |
| 3 | Verification-only work lacked an executable product counterweight: no journey scorecard, no clean-project onboarding check with tracked commands/time, and no periodic hot-path scorecard tied to #43. | harness gap | new scorecard, onboarding smoke, hot-path wrapper, workflow steps and controls |
| 4 | A broad `docs/**/*.md` filter would classify audit docs as user-visible product changes. User-facing surfaces need an explicit allowlist and a visible reason when `health: replan` fires. | tooling technique | `scripts/product_health.py` explicit `USER_DOCUMENTS`; `scripts/tests/test_product_health.py` controls |
| 5 | Evidence runs require a frozen tree: editing `docs/user-journeys.md` during `make gate` failed `test-changed` with `source_changed_during_capture`. | procedure reinforcement | invalidated first `progress/session-810-gate.log`; existing testing skill rule 8 |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Define outcome-first objective, impact requirement and no-audit-fallback selection. | `GOAL.md`, `docs/verification-policy.md`, `.llm/context.md` | `test_llm_repo_state.py` new product-outcome phrases and `make test-llm` |
| 2 | Add eight-journey product scorecard and validator. | `docs/user-journeys.md`, `scripts/check_user_journeys.py`, `scripts/tests/test_user_journeys.py` | `make check-journeys`; `make test-llm` |
| 3 | Add clean-project onboarding smoke and validated hot-path scorecard, run in qualification and nightly on both pins. | `scripts/reference/onboarding_smoke.py`, `hot_path_scorecard.py`, their tests, workflows, `Makefile`, performance report | real 4.3/4.7.2 onboarding receipts; 4.7.2 hot-path receipt; `make test-reference`; `test_workflow_tiers.py` |
| 4 | Add product-health report and periodic scope check. | `scripts/product_health.py`, `scripts/tests/test_product_health.py`, `Makefile`, policy and GOAL | 5 unit tests; `product_health.py --count 3` reported `health: replan` |
| 5 | Stop retrospectives from seeding audit backlogs; add session-close disk/progress hygiene. | retrospective skill/template, workspace-hygiene and testing skills, `Makefile disk` | `test_retrospective_loop.py`; `make test-llm` |
| 6 | Reconcile outcome-complete tasks and rebuild launch queue. | GitHub #13/#25/#26/#27/#28/#29/#40 closed; #43/#44 updated | issue comments with executed command evidence and PR/merge SHA |

## Prune Ledger

- Retired: the recorded audit-series fallback and retrospective-generated "next
  narrow candidates"; #13 semantic audit closed as complete.
- Fixed at source: GOAL objective/impact rules, policy queue rules, task-closure
  checklist, retrospective task-boundary rule, PLAN open-work rows and progress
  hygiene.
- Kept: 45 deferred ledger families remain explicit release-coverage inputs with
  ledger ownership routing, not session backlog.
- Verify on touch: `make lint-source`, `make lint-llm`, `make test-llm`,
  `make test-reference`, `make check-journeys`, `make onboarding-smoke`,
  `make product-health`, `make gate`.

## Review

- Fresh-context adversarial review of the first PR head found six actionable
  issues: incomplete hot-path metric validation; unbackticked path/target and
  anchor gaps in the journey validator; merge runs classified as
  verification-only; stale composite receipts; PATH engine names rejected in the
  onboarding control; and a relative benchmark script path. All were fixed with
  negative controls in commit `80fd64df`.
- Delta adversarial review of `80fd64df` found eight actionable control gaps:
  nonpositive checksum acceptance; same-document anchors skipped; duplicate or
  fenced headings mishandled; malformed merge/file records misclassified or
  crashing; uncaught invalid UTF-8 and CLI errors; an untested rooted benchmark
  path; incomplete composite-receipt ordering control; and URL/prose false
  positives. All were fixed with controls before merge.
- PR review (OpenAI Review and CodeRabbit) found and the final commits fixed:
  verification-tool scripts counted as user-visible product progress; hot-path
  scorecard missing from qualification; completed audit status in the PLAN
  map; Git-quoted and first-parent merge paths; unmerged-branch history and the
  newest-five replan rule; invalid benchmark workload metadata and mixed
  stderr; onboarding scenes not started or exercised; evidence path prefix
  validation; unordered percentile validation; first-parent traversal and
  rename detection; ordinary `ERROR:` detection; fenced onboarding commands;
  scene-tree lifecycle gameplay checks; journey table separator and relative
  link handling; inline make commands; and U+2028 commit subjects.

## Outcome

- State: findings-acted (final PR, CI and review evidence in the session log).
- Follow-ups: #44 product queue (browser lifecycle reliability, #43 measured
  optimization, #444 native journey, #34 simulated profiles, #9 onboarding ease,
  #45/#47/#49 replay/spectator qualification, #44 release candidate).
