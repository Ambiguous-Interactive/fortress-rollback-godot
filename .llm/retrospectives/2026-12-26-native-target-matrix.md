# Retrospective: 2026-12-26 native target matrix and Mach-O validation

## Work Under Review

- Scope: native archive platform validation and cross-platform runtime LF enforcement, plus fresh hosted qualification of all 12 supported target jobs and receipt audit.
- Trigger: hosted target qualification found real macOS/iOS archive validation failures; a follow-up Windows audit found CRLF runtime drift.
- Evidence base: `progress/session-816-*`, run `51989210824` (red), run `51990545533` (Windows CRLF red, Android adb infrastructure failure), run `51991414095` (12/12 success), `make gate`, `make test-reference`, `make test-oracle`, package and archive controls.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Real x86-64 macOS slices and ARM64 iOS device dylibs use `LC_VERSION_MIN_MACOSX` (0x24) or `LC_VERSION_MIN_IPHONEOS` (0x25), not `LC_BUILD_VERSION` (0x32). The validator accepted only `LC_BUILD_VERSION`, so real target archives failed as format differences. | fact / bug | Hosted run `51989210824` failed both macOS jobs at `_macho_thin_metadata` line 517; old real 4.3/4.7.2 macOS and iOS artifacts confirmed the legacy commands; red test `test_legacy_macho_platform_commands` failed before the fix and passed after (`progress/session-816-red.log`, `progress/session-816-native-archive-final.log`). |
| 2 | `.gitattributes` `* text=auto` left `.uid`, `LICENSE`, `NOTICE.txt`, license and template files CRLF on Windows, and `Path.write_text` wrote CRLF manifests there. Windows archives then failed cross-host runtime validation. | fact / bug | Fresh Windows archive audit on Linux failed `native archive runtime differs` for 54 runtime files; after LF attributes, snapshot CR/BOM/UTF-8 guard and `newline="\n"` manifest writing, all 12 fresh archives validate identically on Linux (`progress/session-816-green2.log`). |
| 3 | Adversarial review found archive gate hardening gaps: zero-address/re-export Mach-O entries, unvalidated CPU subtypes and overlapping fat slices, imported Wasm functions exported as the entry, and pre-extraction writes through symlinked project paths. | rule / security | Fresh-context review findings quoted `native_archive.py:386-392,434-436,531-533,555-568,824-825` and `export.py:59-85`; fixed in the fix round with symtab/export-address, subtype/fat-range, Wasm range and symlink controls; 37 archive tests pass. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Accept legacy Mach-O platform commands while keeping exactly one platform declaration, CPU subtype checks, bounded export-trie traversal, nonzero entry addresses, fat slice bounds and overlapped-slice rejection. | `experiments/gdextension/native_archive.py`, `scripts/reference/test_native_archive.py` | `test_native_archive.py` 37 tests OK; all 12 fresh hosted archives validate on Linux. |
| 2 | Force LF checkout for runtime metadata and attribution, reject BOM/CR/non-UTF-8 runtime inputs, write generated manifests with LF, and reject symlinked package destinations before writes. | `.gitattributes`, `scripts/package_addon.py`, `experiments/gdextension/export.py`, `scripts/reference/test_package_builder.py`, `scripts/reference/test_native_archive.py` | `test_package_builder.py` 4 tests OK; `make gate` exit 0; hosted run `51991414095` Windows archives match Linux bytes. |
| 3 | Qualify all supported hosted targets on both Godot pins and record archive digests and receipts. | `docs/native-launch-contract.md`, `docs/native-backend-migration.md`, `docs/user-journeys.md`, `CHANGELOG.md` | Run `51991414095` 12/12 jobs success; all 12 artifact ZIP digests, `qualification.json` values and `addon.zip` hashes audited locally. |
| 4 | Record durable fixture and encoding lessons. | `.llm/knowledge/harness-tooling.md` | `make lint-llm`, `make test-llm`. |

## Review and Limits

- Fresh-context adversarial review findings were addressed in one fix round: Mach-O entry/subtype/fat-range hardening, Wasm imported-export rejection, pre-write symlink rejection, and realistic legacy command/symtab/LF controls.
- Kept intentionally: validator accepts CRLF/CR manifests because Godot ConfigFile does and previously generated Windows archives may carry them; all newly generated candidate manifests are LF.
- Recorded limits: legacy `LC_VERSION_MIN_IPHONEOS` cannot distinguish an old simulator dylib from a device dylib, but the pinned simulator build uses `LC_BUILD_VERSION` platform 7; physical Android/iOS signing remains #452, physical Safari #457, and cross-compatible ZIP compression relies on each artifact's recorded digest rather than cross-zlib byte equality.

## Prune Ledger

- Retired: the assumption that synthetic `LC_BUILD_VERSION`-only Mach-O fixtures represent target builds; real legacy command controls added.
- Fixed at source: `* text=auto` drift for runtime metadata replaced by explicit `eol=lf` and runtime snapshot guards; manifest writer pinned to LF.
- Kept: per-archive SHA-256 receipts because native binaries and build hosts differ by target/pin.
- Verify on touch: `python3 -m unittest discover -s scripts/reference -p 'test_native_archive.py' -v`; `python3 -m unittest discover -s scripts/reference -p 'test_package_builder.py' -v`; hosted `Qualify Fortress GDExtension (platforms)` dispatch on both pins.

## Outcome

- State: findings-acted
- Follow-ups: #444 remains open for full replacement-gate default switch and physical devices/signing (#452) / Safari (#457); #44 retains the release queue.
