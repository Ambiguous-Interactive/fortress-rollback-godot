# Retrospective: 2027-01-01 clean-project spectator example

## Work Under Review

- Scope: include the self-contained spectator example in the clean-project
  starter, run its host and viewer in onboarding smoke, guard that smoke covers
  every staged example, and update clean-project documentation, journey
  evidence, knowledge and changelog.
- Trigger: queue item 4 (journey ease and onboarding, #9) after running
  `make onboarding-smoke` on both pinned engines exposed a clean-project flow
  that omitted the spectator example listed by the local example guides.
- Evidence base: `test_clean_project.py` and `test_onboarding_smoke.py`;
  source and archive-backed `make onboarding-smoke` on Godot 4.3 and 4.7.2;
  `make gate`; `make test-reference`; journey and harness checks.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The clean-project starter copied only the offline, integration and peer examples, so `res://examples/spectator/spectator.tscn` was absent from the project a developer creates from the clean-project command. | onboarding gap (fixed) | `clean_project.EXAMPLES` lacked `spectator`; both-pin smoke staged 132 files and could not open the spectator scene. |
| 2 | The onboarding smoke had no guard that its scene list covered every staged example. | test gap (fixed) | New `test_smoke_covers_every_staged_example` fails when `EXAMPLES` grows without updating `SMOKE_SCRIPT`. |
| 3 | The recorded archive smoke digest predated the last runtime edit and no longer matched a fresh addon archive. | stale evidence (fixed) | Fresh archive SHA-256 `610ba3b5...`; both pins report `files: 137`, `runtime_files: 107`, `example_files: 28`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Stage the spectator example with the other local examples. | `scripts/reference/clean_project.py`, `scripts/reference/test_clean_project.py` | 8 clean-project tests pass; both pins stage and import the four scenes. |
| 2 | Run spectator host and viewer gameplay in the onboarding smoke and guard example coverage. | `scripts/reference/onboarding_smoke.py`, `scripts/reference/test_onboarding_smoke.py` | 20 onboarding tests pass (1 real-engine test skipped in unit run); both-pin source and archive smokes pass with `FORTRESS_ONBOARDING_OK`. |
| 3 | Update clean-project guides, journey receipt, knowledge row, changelog and retrospective. | `README.md`, `docs/spectators.md`, `docs/package.md`, `docs/integration.md`, `docs/offline-example.md`, `docs/peer-example.md`, `docs/user-journeys.md`, `.llm/knowledge/harness-tooling.md`, `CHANGELOG.md` | `make check-journeys`, `make lint-source`, `make lint-llm`, `make gate`, `make test-reference`. |

## Prune Ledger

- Retired: the three-example assumption in clean-project tests, guides and the
  onboarding knowledge row.
- Fixed at source: the shared example list drives staging, and a test keeps the
  smoke scene inventory aligned with it.
- Kept for history: the 2026-12-31 clean-project retrospective remains as the
  original delivery record.
- Verify on touch: `test_clean_project test_onboarding_smoke`; both-pin
  `make onboarding-smoke GODOT=<editor> ARCHIVE=<tar>`.

## Review and Limits

- Fresh-context adversarial review found that the first coverage guard only
  matched the example path as a substring, so deleting a scene from `SCENES`
  could still pass, and that two docs still said three examples. Commit
  `61208e7b` checks the `SCENES` block and both `_started`/`_advanced` branches
  for every staged example and fixes the wording. The real-engine smoke stays
  in the qualification matrix; the unit suite keeps its optional real-engine
  test skipped without `--godot`.
- The local example set is offline, integration, peer and spectator. Online and
  native examples still need their separate SDK, archive and export setup.

## Outcome

- State: findings-acted
- Follow-ups: #9 and #44 keep the wider onboarding and release gates; the
  browser online room gaps remain in #38/#75/#612/#638.
