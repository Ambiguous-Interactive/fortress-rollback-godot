# Retrospective: 2026-12-27 native addon clean-project install

## Work Under Review

- Scope: `--native-addon` (and `--sdk` during fresh project creation) in
  `scripts/reference/online_install.py`; shared install path with
  `scripts/reference/native_online_probe.py`; optional preserved modes in
  `experiments/gdextension/native_archive.py`; guide updates; seven new installer
  controls.
- Trigger: launch queue #44/#444 native onboarding ease and the release checklist
  requirement to install a prebuilt archive in a clean project without Rust tooling.
- Evidence base: red CLI output, `scripts/reference/test_online_install.py`,
  `make test-reference`, `make test-oracle`, `make gate`, both-pin clean-project
  `qualify_native_offline.gd` runs, and both-pin Web exports of the installed project.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Clean native onboarding required manual archive extraction and Web preset editing; the installer only copied GDScript runtime and wrote `extensions_support=false`. | gap | Pre-fix command exited 2 with `unrecognized arguments: --native-addon`; `export_presets.cfg:9` was `variant/extensions_support=false` and no `addons/fortress_native` existed. |
| 2 | The shared archive validator already owns runtime, attribution, library, target and host checks, so the installer should call it rather than unpack archives itself. | technique | `validate_native_addon` reuses `validate_archive` and `_validate_target_libraries`; Windows cross-build archives include a host library tag plus `windows.x86_64`, so target inference must accept that manifest shape. |
| 3 | Metadata writes after addon extraction bypassed the safe staging path and could follow a symlink swapped after preflight or lose existing POSIX modes. | rule | First adversarial review found post-extraction writes; re-review found `extract_files` staged files defaulted to `0644` (`test_existing_metadata_modes_are_preserved` failed at mode `0o600`). Staging extension list and preset bytes inside `extract_files` with optional `modes` fixes both. |
| 4 | Fresh installs must validate the destination path and SDK destination before creating or replacing files; updates must not mutate addons before detecting an existing SDK. | invariant | Adversarial reproduction rejected a symlinked project path only after writing; repeat `--native-addon --sdk` replaced addons before `FileExistsError`. Preflights plus regression tests preserve the old project state on failure. |
| 5 | Clean native install and browser-export presets work without Rust tooling on both pinned editors. | fact | Fresh local Web archive SHA-256 `b3c23d20...` installed with cached SDK d285d384; both pins printed `native frames=64 rollbacks=61 depth=2 resimulated=122 pulses=8 state=0100...0000`, `GDScript control frames=1`, `pass`; both Web exports emitted `fortress_gdextension_experiment.wasm` and `index.side.wasm`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add validated `--native-addon`/`--native-target`/`--sdk` project creation and update paths; stage config metadata through `extract_files`; preflight project, SDK and metadata constraints before mutation. | `scripts/reference/online_install.py`, `experiments/gdextension/native_archive.py` | `test_online_install` 8 OK; `test_native_archive`/`test_fetch` 64 OK; `make gate` green. |
| 2 | Share the installer path with the native browser witness and keep its Web-target and absent-directory contract. | `scripts/reference/native_online_probe.py` | Existing `test_fetch.py::test_native_online_installs_complete_addon_from_archive` and qualification controls pass. |
| 3 | Document the one-command native install and update the scorecard evidence and changelog. | `docs/online-example.md`, `experiments/gdextension/README.md`, `docs/user-journeys.md`, `CHANGELOG.md` | `make lint-source`, `make check-journeys`, `make lint-llm`. |
| 4 | Record the mode-preservation rule for staged metadata. | `.llm/knowledge/harness-tooling.md` | `make lint-llm`. |

## Review and Limits

- Adversarial review round 1 found three actionable defects: unsafe post-extraction
  metadata writes, update mutation before SDK destination conflict, and fresh writes
  before rejecting a symlinked project path. All three were fixed with controls.
- The single re-review of the fix delta found one further defect: staged metadata
  replacement dropped restrictive file modes. It was fixed with staged `modes` and a
  regression that failed at `420 != 384` (`0644` vs `0600`) before the repair.
- OpenAI Review on head `bce74c12` reported two findings. The Web preset check
  was fixed by parsing Web preset sections so another enabled preset cannot mask a
  disabled Web preset (`test_other_enabled_preset_does_not_mask_disabled_web_preset`
  failed before the parser change). The desktop host-tag finding was declined with
  evidence: `native_archive._validate_target_libraries('macos')` requires exactly
  `{'macos'}` and rejects a `macos` archive carrying `linux.x86_64` with
  `native archive macos library set differs`; only Windows cross-build archives
  legitimately carry a host library tag.
- The second OpenAI review on `788d5c6f` found that a Web preset with thread
  support enabled stayed threaded and that SDK copy followed a symlinked
  destination directory. Web preset installation now forces thread support off
  too, SDK destination components reject symlinks, and both paths have controls.
  The README now tells upgrades to omit `--sdk` when the SDK already exists.
- The third OpenAI review on `8f0c9d77` found that `--sdk` followed a
  symlinked project root and then a symlinked ancestor. `_sdk_destination` now
  uses the shared `_check_symlink_components` preflight for every existing
  project component split by `addons/signal_fish`, and
  `test_sdk_refuses_symlinked_project_root_and_ancestors` proves both targets
  stay empty.
- Local evidence covers the Web archive on Linux ARM64. Hosted qualification matrix
  and physical devices/signing remain #444/#452; default switch and Safari remain
  #444/#457; release candidate packaging remains #44.

## Prune Ledger

- Retired: manual extraction and preset editing as the primary documented native
  onboarding path; retained as a fallback.
- Fixed at source: metadata replacement now shares the no-follow staged extraction
  path and preserves existing POSIX modes; project, SDK and preset conflicts are
  preflighted before mutation.
- Kept: native archive validation rules unchanged except the optional staged-mode map.
- Verify on touch: `python3 -m unittest discover -s scripts/reference -p 'test_online_install.py' -v`;
  both-pin clean install with `qualify_native_offline.gd`; `make gate`; `make test-reference`.

## Outcome

- State: findings-acted
- Follow-ups: #444, #44, #452, #457.
