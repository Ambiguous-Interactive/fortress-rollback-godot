# Retrospective: 2027-01-01 clean-project Web export preset

## Work Under Review

- Scope: stage the shared Web export preset in `clean_project.py`, share the
  preset constant with `online_install.py`, update docs, counts and tests.
- Trigger: queue item 4 (journey ease and onboarding, #9) after the clean
  project included the online example but could not export it to Web.
- Evidence base: base clean-project export failed with `ERROR: This project
  doesn't have an export_presets.cfg file at its root.`; fixed clean projects
  exported on Godot 4.3 and 4.7.2 after installing the pinned SDK; the 4.7.2
  export loaded in Chromium with no page or console errors; `make gate`,
  `make test-reference`, `make test-oracle`, `make onboarding-smoke`,
  `make lint-source`, `make check-journeys` and `make lint-llm` passed.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The clean-project starter staged the online example without an export preset, so the documented Web export stopped before exporting. | onboarding gap (fixed) | Base command exited 1 with `ERROR: This project doesn't have an export_presets.cfg file at its root.`; fixed exports contained `index.html`, `index.js`, `index.pck` and `index.wasm` on both pins. |
| 2 | The online installer and clean-project starter need the same Web preset, or the two onboarding paths drift. | structural simplification | `online_install.py` now imports `WEB_EXPORT_PRESET` from `clean_project.py`; `test_clean_project` requires the staged file to equal that constant. |
| 3 | Onboarding smoke counts and the knowledge row still described the preset-less project. | stale evidence | `test_onboarding_smoke` now requires 157 files; source and archive smokes on both pins reported `files: 157`; `docs/user-journeys.md` and `.llm/knowledge/harness-tooling.md` were refreshed. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Stage the shared Web export preset in clean projects. | `scripts/reference/clean_project.py`, `scripts/reference/online_install.py` | Both-pin clean-project Web exports and Chromium load check. |
| 2 | Pin the staged preset and onboarding counts. | `scripts/reference/test_clean_project.py`, `scripts/reference/test_onboarding_smoke.py` | Focused reference tests, `make gate`, `make test-reference`. |
| 3 | Document the clean-project export flow and refresh scorecard and knowledge counts. | `docs/online-example.md`, `docs/package.md`, `docs/integration.md`, `README.md`, `docs/user-journeys.md`, `CHANGELOG.md`, `.llm/knowledge/harness-tooling.md` | `make check-journeys`, `make lint-source`, `make lint-llm`, both-pin onboarding smoke. |

## Prune Ledger

- Retired: the preset-less clean-project assumption in the scorecard and
  harness-tooling knowledge row.
- Fixed at source: one `WEB_EXPORT_PRESET` constant drives both project
  creation paths; the clean-project test compares the staged file with it.
- Verify on touch: `test_clean_project`, `test_onboarding_smoke`; both-pin
  clean-project Web export and `make onboarding-smoke`.

## Outcome

- State: findings-acted
- Follow-ups: #9 and #44 keep the wider onboarding and release gates; server
  setup for browser play remains in `docs/online-example.md`.
