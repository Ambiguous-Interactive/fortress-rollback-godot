# Retrospective: 2026-12-26 native addon archive validation

## Work Under Review

- Scope: native addon archive validation, deterministic archive writing, negative controls, and fresh Linux/Web candidate qualification across both Godot pins.
- Trigger: new packaging gate and release-gate evidence for #444/#44.
- Evidence base: `progress/session-815-*`, `make gate`, `make test-reference`, `make test-llm`, `make lint-source`, `make check-journeys`, fresh Linux/Web archive digests and qualification receipts.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The native addon archive had no validation gate for leaked development files, stale attribution, missing libraries or unsafe entries; only the GDScript addon had a package audit. | harness | `experiments/gdextension/native_archive.py`; `scripts/reference/test_native_archive.py`; `scripts/reference/test_fetch.py::test_native_online_installs_complete_addon_from_archive` |
| 2 | Native archives were written with host file timestamps and permissions, so identical inputs produced different ZIP bytes. Fixed ZIP metadata makes candidate identity reproducible. | technique | `experiments/gdextension/export.py::_write_archive`; `NativePackageBuilderTests::test_archive_is_reproducible_and_rejects_extra_native_files` |
| 3 | The cached native addon archives predated the current runtime and Web sync-test binding; fresh archives must be built and qualified on both pins before claiming the shipped package. | fact | fresh Linux `f92572af...` and Web `b3c23d20...` archives; `progress/session-815-native-driver-{4.3,4.7.2}.json`; `progress/session-815-web-sync-{4.3,4.7.2}/native-sync-web.json`; `progress/session-815-native-online-{4.3,4.7.2}/native-online.json` |
| 4 | A second hand-rolled ZIP parser (EOCD/ZIP64 precheck) diverged from Python's `zipfile` on comments, trailing bytes and ZIP64 locators. One open stream, `ZipFile` as the single parser, raw member reads with independent size/CRC checks, and a 16 MiB archive cap removed the whole class. | technique | `experiments/gdextension/native_archive.py`; `scripts/reference/test_native_archive.py`; five adversarial review rounds and the final simplification |
| 5 | PR feedback and final delta review found manifest-tag checks alone accepted wrong-architecture/platform binaries, header-only or threaded Wasm, symlinked/junction extraction paths and mismatched ZIP headers. Validation now checks ELF/PE/Mach-O/Wasm loadable structure, exported `gdext_rust_init` symbols, Wasm section/entry-index/code-count consistency, ELF OS/Android notes with a note budget, Mach-O build-version platforms and XCFramework plist metadata; extraction uses no-follow directory descriptors on POSIX and rejects junctions; unsupported ZIP flags (including data descriptors) and contradictory local headers fail closed; Web/Android host tags must match the validating host OS and architecture. | technique | `experiments/gdextension/native_archive.py`; `test_native_archive.py`; PR #815 feedback rounds and final delta review |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add shared native archive validation and wire it into packaging, Linux driver qualification, Web sync qualification, benchmark and live native room installation. | `experiments/gdextension/native_archive.py`, `export.py`, `platform_test.py`, `benchmark.py`, `qualify_sync_web.py`, `scripts/reference/native_online_probe.py` | `test_native_archive.py`; `test_fetch.py`; `make gate` |
| 2 | Write deterministic native archives and reject extra native files before extraction. | `experiments/gdextension/export.py` | reproducibility and rejection controls |
| 3 | Document the archive contract and record the durable fact. | `experiments/gdextension/README.md`, `docs/native-launch-contract.md`, `docs/native-backend-migration.md`, `docs/user-journeys.md`, `.llm/knowledge/harness-tooling.md`, `CHANGELOG.md` | `make lint-llm`, `make check-journeys`, `make lint-source` |

## Prune Ledger

- Retired: the ad-hoc EOCD/ZIP64 precheck; `ZipFile` is the single parser.
- Fixed at source: native archive validation now lives in one shared module instead of ad hoc checks in the Web installer.
- Kept: hosted/physical native target gates remain under #444/#44; local Linux/Web qualification does not claim them.
- Verify on touch: `python3 -m unittest discover -s scripts/reference -p 'test_native_archive.py' -v`; fresh archive qualification commands.

## Outcome

- State: findings-acted
- Follow-ups: #444 and #44 continue to own hosted target matrix, physical devices/signing and the default switch.
