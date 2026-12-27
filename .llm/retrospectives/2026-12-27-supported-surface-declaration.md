# Retrospective: 2026-12-27 public support declaration

## Work Under Review

- Scope: `docs/supported.md` backend-separated declaration; `README.md` introduction,
  warning and entry points; `docs/user-journeys.md` native evidence; `docs/native-backend-migration.md`
  cross-reference; `CHANGELOG.md`; new `scripts/tests/test_supported_surface.py`.
- Trigger: release checklist item 2 of A5 (#44) and the #820 merge left the public
  support page describing a GDScript-only addon and an old wire-v6 experiment link.
- Evidence base: red run on base `b3e27021`; new check controls; `make gate`; CI
  and review evidence recorded in the session log.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The public support page and README contradicted the qualified native candidate evidence from #816, #819 and #820. | defect | `README.md:3` said `GDScript-only port` and the warning said browser release validation remained planned; `docs/supported.md` said macOS/Windows state-byte equality was not done and linked run `46072793492` instead of the current target qualification. |
| 2 | Declaring the support surface needs a deterministic drift check tied to the source evidence, not another prose promise. | rule | The old page omitted the native candidate section entirely; the new test failed on base `b3e27021` with `supported page omits the native candidate section`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Separate the default GDScript addon from the opt-in native candidate and publish current qualified engines, targets, browser profiles, rooms and limits. | `docs/supported.md`, `README.md`, `docs/native-backend-migration.md`, `CHANGELOG.md` | `make lint-source`, `make check-journeys`, `make lint-llm` |
| 2 | Check public links/anchors plus qualified target and browser profile claims against the launch contract, browser matrix and pins. | `scripts/tests/test_supported_surface.py` | 4 controls pass; real declaration passes |
| 3 | Link the current qualification and browser-matrix evidence from the native journey. | `docs/user-journeys.md` | `python3 scripts/check_user_journeys.py` |

## Review and Limits

- Fresh-context adversarial review found the first check revision could pass with
  missing targets or profiles (substring collisions across table text), accepted
  renamed-evidence vacuity, did not check pinned browser versions or required scope
  rows, and reviewed docs claiming a general installer (desktop/Web only), calling
  Apple Silicon macOS an excluded "Apple device", omitting the natural-expiry
  issue owners, and using ambiguous wire wording. All were fixed in `4932ab3e` with
  controls for longer engine versions, fake browser versions, missing scope rows,
  mixed-profile collisions and empty evidence tables; the link checker now skips
  fenced/inline code and reads titled links.
- CodeRabbit's current-head inline finding asked for exact complete engine-version
  tokens so `4.3.1` cannot satisfy pin `4.3`; `4932ab3e` parses complete tokens and
  compares the declared set to the pinned set, with `test_longer_engine_version_does_not_satisfy_pin`.
- The change is documentation and a documentation check; no runtime behavior changed.

## Prune Ledger

- Retired: the stale GDScript-only README warning and the old wire-v6 native experiment link as the support declaration.
- Fixed at source: support claims now share the launch contract's target table and browser matrix's same-candidate profiles, and the check fails on drift.
- Kept: the default GDScript addon's existing platform/browser boundaries and all explicit exclusions.
- Verify on touch: `python3 -m unittest scripts/tests/test_supported_surface.py -v`; `make check-journeys`; `make gate`.

## Outcome

- State: findings-acted
- Follow-ups: #444, #44.
