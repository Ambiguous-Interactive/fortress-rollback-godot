# Retrospective: 2027-01-01 clean-project Web export preset

## Work Under Review

- Scope: stage the shared Web export preset in `clean_project.py`, add an
  explicit `--main-scene` selector, share the preset constant through a small
  module with `online_install.py`, update docs, counts and tests.
- Trigger: queue item 4 (journey ease and onboarding, #9) after the clean
  project included the online example but could not export it to Web.
- Evidence base: base clean-project export failed with `ERROR: This project
  doesn't have an export_presets.cfg file at its root.`; fresh-context
  adversarial review found the exported build still started the offline scene
  and the guide reused a populated directory; fixed clean projects exported Web
  with `main_scene=res://examples/online/online.tscn` on Godot 4.3 and 4.7.2,
  and both exported pages loaded in Chromium with no errors; focused reference
  tests, `make gate`, `make test-reference`, `make test-oracle`,
  `make onboarding-smoke`, `make lint-source`, `make check-journeys` and
  `make lint-llm` passed.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The clean-project starter staged the online example without an export preset, so the documented Web export stopped before exporting. | onboarding gap (fixed) | Base command exited 1 with `ERROR: This project doesn't have an export_presets.cfg file at its root.`; fixed exports contained `index.html`, `index.js`, `index.pck` and `index.wasm` on both pins. |
| 2 | Adding only the preset still exported the offline scene because the clean project's main scene is the offline sync-test; the documented online flow would open the wrong screen. | usability defect (fixed) | Fresh-context adversarial review reproduced `run/main_scene="res://examples/offline/offline.tscn"` with the new preset; `--main-scene res://examples/online/online.tscn` now writes the online scene and both exports loaded in Chromium. |
| 3 | The new guide block reused `$EXAMPLE_DIR` after the prior flow populated it, so copying the block sequentially failed the empty-directory check. | documentation defect (fixed) | Adversarial review cited `clean_project.py` refusing a nonempty destination; the guide now creates fresh `CLEAN_DIR` and `WEB_DIR` temp directories. |
| 4 | Duplicating the preset text in the two project creators would drift, and importing `clean_project` from `online_install` loaded staging side effects. | structural simplification | `scripts/reference/web_export_preset.py` owns the single constant imported by both tools. |
| 5 | Onboarding smoke counts and the knowledge row still described the preset-less project. | stale evidence | `test_onboarding_smoke` now requires 157 files; source and archive smokes on both pins reported `files: 157`; `docs/user-journeys.md` and `.llm/knowledge/harness-tooling.md` were refreshed. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Stage the shared Web export preset and support an explicit main scene in clean projects. | `scripts/reference/clean_project.py`, `scripts/reference/web_export_preset.py`, `scripts/reference/online_install.py` | Both-pin clean-project Web exports with online main scene and Chromium load checks. |
| 2 | Pin preset staging, online main-scene selection, invalid-scene refusal and onboarding counts. | `scripts/reference/test_clean_project.py`, `scripts/reference/test_onboarding_smoke.py` | 37 focused tests pass; `make gate`, `make test-reference`. |
| 3 | Document the fresh clean-project export flow and refresh scorecard and knowledge counts. | `docs/online-example.md`, `docs/package.md`, `docs/integration.md`, `README.md`, `docs/user-journeys.md`, `CHANGELOG.md`, `.llm/knowledge/harness-tooling.md` | `make check-journeys`, `make lint-source`, `make lint-llm`, both-pin onboarding smoke. |

## Prune Ledger

- Retired: the preset-less clean-project assumption and the implicit offline
  main scene for online Web exports in the guide and scorecard.
- Fixed at source: one `WEB_EXPORT_PRESET` constant drives both project
  creation paths; `clean_project.py` validates the selected staged scene before
  writing.
- Verify on touch: `test_clean_project`, `test_onboarding_smoke`; both-pin
  clean-project Web export and `make onboarding-smoke`.

## Outcome

- State: findings-acted
- Follow-ups: #9 and #44 keep the wider onboarding and release gates; server
  setup for browser play remains in `docs/online-example.md`.
