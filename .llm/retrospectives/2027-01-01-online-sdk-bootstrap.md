# Retrospective: 2027-01-01 online SDK bootstrap

## Work Under Review

- Scope: add `--fetch-sdk` to `scripts/reference/online_install.py`, validate
  and extract the pinned SDK archive before project writes, derive online
  lobby startup guidance from installed SDK files, update docs/scorecard and
  changelog, and pin installer and scene controls.
- Trigger: new capability plus security hardening after two fresh-context
  adversarial reviews and one PR review finding.
- Evidence base: `scripts/reference/test_online_install.py` (16 tests, archive
  corruption/limit/alias controls), `scripts/reference/test_fetch.py`
  (streaming download limit control), `tests/unit/test_online_example.gd`
  (`startup_guidance` and scene controls, both pins), clean online installs
  with cached archive SHA-256
  `734462a4e5cee617a3ebf039d3bfe16a7137820532205dbf5c321073659bf488`,
  `ONLINE_SDK_CHECK` on Godot 4.3 and 4.7.2, `make onboarding-smoke` both pins.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Manual SDK download/verify/extract and a hardcoded missing-SDK lobby prompt were duplicate setup friction. | feature gap (fixed) | Red `test_online_install` AttributeError and GDScript parse error `startup_message() not found`; green `Ran 16 tests ... OK` and `ONLINE_SDK_CHECK` `passed: true` on both pins. |
| 2 | Raw-name archive checks missed case/Unicode alias collisions and Windows trailing-dot/space collisions. | security defect (fixed) | `_canonical_name` plus NFC casefold duplicate keys; tests `case-alias`, `trailing-space`, `hardlink`, `fifo`, `sparse-entry`, `sparse-map`. |
| 3 | `tarfile` iteration/extraction accepted corrupt tar headers, trailing garbage, truncated gzip trailers, sparse/PAX size bombs and reopened mutable paths. | security defect (fixed) | `_validate_tar_layout` validates the full 512-byte header stream and zero blocks at the end, rejects trailing data and sparse/PAX `size`, bounds archive/decompressed/member/metadata/count sizes, decompresses with gzip EOF+CRC validation, and verifies/parses immutable bytes once. Tests `bad-end`, `truncated-gzip`, `trailing-gzip`, `sparse-map`, and all four limit controls. |
| 4 | Startup guidance test depended on ambient checkout SDK absence, and a dynamic `ResourceLoader.exists(variable)` made `changed_suites` mark the lobby opaque. | test/selection defect (fixed) | `Lobby.startup_message(missing_files)` and `missing_count(Array[bool])` test every availability combination; `Lobby.missing_sdk_files()` calls constants directly. `test_changed_suites` passes 9 tests and only the edited test file's reviewed-reader digest needed refresh. |
| 5 | PR review found a cache-miss download could fill temporary disk before the archive byte limit or digest check ran. | security defect (fixed) | `fetch.fetch(..., max_bytes=...)` bounds streaming reads and removes the partial temp file; `online_install` passes `MAX_ARCHIVE_BYTES`. `test_download_limit_rejects_oversized_stream_before_completion` confirms one bounded read, no retry and no leftover file. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add one-command pinned SDK fetch/verify/install with bounded download and safe extraction. | `scripts/reference/online_install.py`, `scripts/reference/fetch.py` | `test_online_install` 16 tests and `test_fetch` pass, real `--fetch-sdk` on both pins. |
| 2 | Derive lobby startup text from the observed SDK file count. | `examples/online/lobby.gd`, `tests/unit/test_online_example.gd` | Full suite green on both pins; `startup_guidance` deterministic. |
| 3 | Document verified SDK/server setup and refresh the browser journey evidence. | `docs/online-example.md`, `experiments/gdextension/README.md`, `docs/user-journeys.md`, `CHANGELOG.md` | `make lint-source`, `make check-journeys`, `make lint-gd`. |
| 4 | Record archive validation and ambient-test lessons. | `.llm/knowledge/harness-tooling.md` | `make lint-llm`, `make test-llm`. |

## Prune Ledger

- Retired: the manual SDK `curl`/`sha256sum`/`tar` recipe and the static
  missing-SDK lobby prompt.
- Fixed at source: pinned archive bytes are verified and parsed once from
  immutable memory; archive limits and corruption checks live in the installer
  and its tests; lobby guidance is a pure decision over a counted file list.
- Verify on touch: `test_online_install`, `test_online_example.gd`,
  `test_changed_suites.py`; both-pin clean online install and onboarding smoke.

## Outcome

- State: findings-acted
- Follow-ups: #9 and #44 keep the wider onboarding and browser-release gates.
