# Retrospective: 2027-01-01 clean-project online example

## Work Under Review

- Scope: stage the online example in the clean-project starter, initialize its
  missing-SDK screen and no-server replay and diagnostic viewers in onboarding
  smoke, pin coverage for every staged scene, and update guides, scorecard,
  knowledge and changelog.
- Trigger: queue item 4 (journey ease and onboarding, #9) after both-pin
  onboarding smoke passed with four examples while the ready replay and
  diagnostic viewer journeys live under `examples/online` and need no server
  or SDK.
- Evidence base: `test_clean_project.py` and `test_onboarding_smoke.py`; source
  and archive-backed `make onboarding-smoke` on Godot 4.3 and 4.7.2; `make gate`;
  `make test-reference`; journey, source and harness checks.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The clean-project starter omitted `examples/online`, so the online setup scene and the no-server replay and diagnostic viewers could not be opened in the generated project. | onboarding gap (fixed) | Base red: `AssertionError: 'examples/online/online.tscn' not found` in `test_clean_project`; clean project staged 28 example files. |
| 2 | Onboarding smoke only covered one scene per example directory, so a new viewer scene could be staged without being initialized. | test gap (fixed) | `test_smoke_covers_every_staged_example` now requires every staged `.tscn` in `SCENES` with both started and advanced checks. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Stage the online example with the other examples. | `scripts/reference/clean_project.py`, `scripts/reference/test_clean_project.py` | 20 clean-project and onboarding tests pass; staged example files 47, total smoke files 156. |
| 2 | Initialize the online missing-SDK screen and the replay and diagnostic viewers in onboarding smoke. | `scripts/reference/onboarding_smoke.py`, `scripts/reference/test_onboarding_smoke.py` | Both pins pass source and archive-backed smokes with `FORTRESS_ONBOARDING_OK` and `files: 156`. |
| 3 | Update clean-project guides, scorecard evidence, knowledge row, changelog and retrospective. | `README.md`, `docs/package.md`, `docs/integration.md`, `docs/online-example.md`, `docs/offline-example.md`, `docs/peer-example.md`, `docs/user-journeys.md`, `.llm/knowledge/harness-tooling.md`, `CHANGELOG.md` | `make check-journeys`, `make lint-source`, `make lint-llm`, `make test-reference`, `make gate`. |

## Prune Ledger

- Retired: the four-example clean-project wording and the one-scene-per-directory
  smoke assumption.
- Fixed at source: the shared `EXAMPLES` list drives staging, and the scene
  coverage test iterates every staged `.tscn`.
- Verify on touch: `test_clean_project test_onboarding_smoke`; both-pin
  `make onboarding-smoke GODOT=<editor>` and archive-backed smoke.

## Review and Limits

- Fresh-context adversarial review found two findings, both fixed before the
  commit: the smoke coverage guard used `glob` instead of recursive `rglob` for
  nested staged scenes, and the new scene checks read model properties without
  asserting the rendered status label. The guard now uses `rglob`, and the three
  scene checks require both the model state/message and the visible `_status`
  label to contain the expected guidance.
- PR review asked the coverage guard to prove branch placement instead of
  counting path occurrences. The test now extracts `_started` and `_advanced`
  separately and requires each scene path in both bodies; removing one advanced
  branch fails the guard.
- Clean-project browser play still requires the separate SignalFish SDK, Web
  export preset and server setup in `docs/online-example.md`; this session adds
  the setup scene and offline viewers only, not browser qualification.

## Outcome

- State: findings-acted
- Follow-ups: #9 and #44 keep the wider onboarding and release gates; browser
  online room gaps remain in #38/#75/#612/#638.
