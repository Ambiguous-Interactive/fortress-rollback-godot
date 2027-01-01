# Retrospective: 2026-12-31 clean project starter

## Work Under Review

- Scope: new `scripts/reference/clean_project.py` and tests; shared staging and
  `--archive` support in `scripts/reference/onboarding_smoke.py`; `Makefile`
  `ARCHIVE`; `scripts/changed_suites.py` reference-tool allowlist; README,
  package/offline/integration/peer guides, user-journeys evidence and CHANGELOG.
- Trigger: the journey scorecard's local examples required separate manual copy
  recipes, and the peer guide had no clean-project install path. The release
  checklist also required installing a built addon archive into a clean project.
- Evidence base: `test_clean_project.py` and `test_onboarding_smoke.py` controls;
  archive-backed onboarding smoke on Godot 4.3 and 4.7.2; `make test-reference`
  62 files pass; `make lint-source`, `make check-journeys`, `make lint-llm`,
  `make test-llm` pass.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | A developer could run all local examples in a clean project only by repeating copy recipes, and the peer guide had no clean-project section. | gap | The old `onboarding_smoke.stage_project` was test-only; `docs/peer-example.md` started at running from the repository checkout. |
| 2 | Onboarding smoke verified source files, not the built addon archive the release checklist asks a clean project to install. | gap | `onboarding_smoke.py` called `package_addon.snapshot` directly and had no archive input or digest in its receipt. |
| 3 | Archive staging must fail before writing on any mismatch, extra entry, missing entry, nonregular entry or unreadable tar. | invariant | `test_changed_or_malformed_archive_fails_before_writing` rejects all five cases and requires the destination to remain absent. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add a developer clean-project command for the runtime addon and the offline, integration and peer examples, with `--addon-archive` validation against the checkout snapshot and symlink/safe-destination checks. | `scripts/reference/clean_project.py`, `scripts/reference/test_clean_project.py` | 5 clean-project tests pass; both-pin onboarding smoke passes |
| 2 | Reuse the same staging in onboarding smoke and add `--archive` plus `archive_sha256` receipt evidence; add `make onboarding-smoke ARCHIVE=<tar>`. | `scripts/reference/onboarding_smoke.py`, `Makefile`, `scripts/reference/test_onboarding_smoke.py` | 15 onboarding tests pass (1 skipped real-engine optional); both pins pass with archive SHA-256 `0524b708...` and 132 files |
| 3 | Document the clean-project command and archive-backed verification; update journey evidence and changelog. | `README.md`, `docs/package.md`, `docs/offline-example.md`, `docs/integration.md`, `docs/peer-example.md`, `docs/user-journeys.md`, `CHANGELOG.md` | `make check-journeys`, `make lint-source`, `make lint-llm` |
| 4 | Treat the two reference tools as independent tooling in changed-suite selection. | `scripts/changed_suites.py` | `scripts/tests/test_changed_suites.py` passes; reference controls run on script changes |

## Prune Ledger

- Retired: duplicate project staging inside onboarding smoke and the missing
  clean-project path for the peer example.
- Fixed at source: clean-project creation and onboarding smoke share one staging
  function, and archive validation compares exact tar entries and bytes before
  writing.
- Kept: the explicit manual copy recipes in offline and integration guides as
  minimal examples; both still work without the new helper.
- Verify on touch: `python3 -m unittest test_clean_project test_onboarding_smoke -v` in
  `scripts/reference`; `make onboarding-smoke GODOT=<editor> ARCHIVE=<tar>`;
  `make check-journeys`; `make gate`.

## Review and Limits

- Fresh-context adversarial review found one documentation mismatch
  (`onboarding-smoke.py` was documented with `--addon-archive` instead of
  `--archive`) and advisories for bounded archive reads, example symlink
  rejection, atomic staging and missing test boundaries. All were fixed in the
  one fix round; follow-up tests pass and both pins re-passed archive smoke.
- OpenAI Review found archive digest replacement, corrupt-compression error
  handling, over-strict ancestor symlink rejection (e.g. macOS `/tmp`), and a
  symlinked `examples` parent. Fixed across `c111333a`, `2c560644`, `d9052944`:
  validate and hash the same bounded archive bytes; convert compression/read
  failures to validation errors; resolve destination ancestors while rejecting
  a symlinked final destination and linked examples paths.
- CodeRabbit found five issues: wrong script name in the journey guide,
  unquoted Makefile `ARCHIVE`, unbounded expanded tar size/PAX headers,
  unvalidated compressed stream trailer/truncation, and nested Windows
  junctions in examples. Fixed in `592aece4` with expanded-size bounds,
  complete stream consumption, `_is_link` before directory recursion, and
  controls for corrupt/truncated gzip, expansion bombs, nested junctions,
  system-symlink ancestors, and linked examples parents.
- The feature is a local developer tool and release-receipt path; it changes no
  runtime addon behavior. Browser installation remains the native/online
  installer's responsibility.
- GitHub delivery (PR, CI, merge queue, issue updates) could not run in this
  environment because every configured GitHub credential returned HTTP 401;
  local checks and both-pin smoke evidence are recorded in the session log.

## Outcome

- State: findings-acted
- Follow-ups: #44, #9.
