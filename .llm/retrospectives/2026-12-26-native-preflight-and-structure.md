# Retrospective: 2026-12-26 native package preflight and structural checks

## Work Under Review

- Scope: follow-up to PR #816 closing issue #817: reject symlinked/junction project roots before package writes, preflight destinations before staging tool outputs, make Windows fixtures portable, and range-check Mach-O/Wasm entry symbols.
- Trigger: post-merge delta adversarial review found remaining correctness/security defects.
- Evidence base: `progress/session-817-archive.log`, `progress/session-817-hardening.md`, old real macOS/iOS/Web archives under `.cache/scratch/session-223-platform-receipts` and `.cache/native-browser-audit/`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | `Path.is_symlink()` misses Windows junctions; destination preflight must check the project root with `_is_link` and every destination component before creating injectable sibling paths. | fact / security | `experiments/gdextension/export.py::install_package`; `_check_symlink_components` now checks root; test rejects symlinked root/addons and asserts `lipo` is not called. |
| 2 | Declared Mach-O entry symbols need real executable ranges and existing sections, not just nonzero values; Wasm exports need bounds and duplicate checks for every export, with imported function indices excluded from defined function range. | rule / security | `helpers/_validate_library_content` plus real old macOS/iOS/Web artifacts pass; negative controls cover unmapped export/symtab addresses, missing sections, imported entries, invalid other exports and duplicate names (37 archive tests OK). |
| 3 | Windows test fixtures need `target_is_directory=True`, POSIX relative comparisons and preserved newline bytes for CRLF manifest fixtures. | fact | `scripts/reference/test_native_archive.py`, `scripts/reference/test_package_builder.py`; package builder 4 tests OK. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Move all package destination checks ahead of writes and stage lipo/xcframework outputs in a temporary directory after preflight. | `experiments/gdextension/export.py` | reproducible archive test + symlink/macOS no-write control. |
| 2 | Add Mach-O executable-segment/section and Wasm export index/duplicate validation. | `experiments/gdextension/native_archive.py` | 37 archive tests OK; real old macOS/iOS/Web addon artifacts validate. |
| 3 | Fix Windows test portability and add range/duplicate negative controls. | `scripts/reference/test_native_archive.py`, `scripts/reference/test_package_builder.py` | targeted tests and `make gate`. |

## Prune Ledger

- Retired: declaration-only Mach-O entry checks and per-entry-only Wasm export checks.
- Fixed at source: preflight now precedes all filesystem writes (including lipo/mobile staging); outputs staged outside project before copying.
- Kept: old real artifact validation evidence confirms range checks accept real linker outputs.
- Verify on touch: `test_native_archive.py`, `test_package_builder.py`, `test_fetch.py`, `make gate`.

## Outcome

- State: findings-acted
- Follow-ups: none beyond normal release gates (#444/#44).
