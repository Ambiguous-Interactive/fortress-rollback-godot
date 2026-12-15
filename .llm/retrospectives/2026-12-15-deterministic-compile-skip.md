# Retrospective: 2026-12-15 deterministic compile skip

## Work Under Review

- Scope: issue #755. `scripts/gdscript_compile.py` and its tests verify the
  Godot 4.3 skip for `scripts/reference/browser/webrtc_physical.gd` with one
  `--check-only --script` parse instead of three load-and-reload attempts that
  expected a crash. Three files, +43/-25; tooling only.
- Trigger: incident. A docs-only PR (#754) failed Gate 49061219610 attempt 1 on
  the skip check and passed attempt 2 with no code change.
- Evidence base: crash rates on the pinned 4.3 editor, the unit red/green run,
  `make compile-gd`, `make gate`, `make lint-source`, `make lint-llm`,
  `make test-llm` and `make suite-inventory` (session log
  `progress/session-755.md`).

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The crash is in `GDScript::reload`, not in the first load. The direct load alone never crashed; the reload is what makes this script special. | fact | Load-and-reload crashed 8 of 10, then 15 of 20; load-only 0 of 10, exit 0. Loading it as a preload dependency never crashed (0 of 10 main, 0 of 20 probe). `--check-only` 0 of 50. |
| 2 | A check whose red condition is an external nondeterministic event cannot be made reliable by retries. The old probe failed only when three loads all finished, so a rare clean run was a false regression report. | technique | Old unit expectation: `loaded 3 times without a crash and compiles; remove it from SKIPPED`; Gate 49061219610 attempt 1. |
| 3 | The skip needs an independent property to verify, not the crashing operation. Parsing the file as the entry script is deterministic and still catches real breakage. | technique | A seven-fixture differential (syntax, type, unknown function, missing preload, bad override, allowed await, preload cycle) gave the same verdict as load-and-reload for every fixture. |
| 4 | `--check-only --script` runs Godot's parser and analyzer, so the negative control is a real compile check rather than an exit-code formality. | fact | A broken copy reports `Parse Error: Expected parameter name.`; the same mode rejects a type error, a missing function and a missing preload. |
| 5 | The end-to-end check still fails on a broken skipped file: the parse problem is reported as its own line, and the dependent scripts fail separately. | fact | Scratch copy with `func broken(:` appended: exit 1, 15 failed and 7 unexpected, including `webrtc_physical.gd no longer compiles: Parse Error: Expected parameter name.` |
| 6 | The engine crash can stay in the probe's accepted set without hiding a script regression because the accepted signature is the engine's signal-11 handler, not a parse error. | rule | `skip_problems` accepts exit 0, or the crash marker only when no target error was reported; any other nonzero result fails with the reported errors. |
| 7 | A tooling-file change makes `make gate` select the whole unit inventory, because the selector reports `unknown_input` for `scripts/gdscript_compile.py`. The "fast" gate is a full 149-suite run for tooling edits. | harness | `make gate`: `{"reason": "unknown_input", "changed_count": 3, "selected_count": 149}`, all passed. |
| 8 | A known crash must not override error text for the same file. Accept the crash only when the parse reported no target error; otherwise a real parse error before a crash would pass. | rule | Fresh-context review: with both `FAKE_ERRORS` and `FAKE_CRASH` set for the same path, the first version returned no problem; the fix and its subtest now report the parse error. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Replace the three-attempt crash loop with one parse per skipped file, keeping the skip and its reason. | `scripts/gdscript_compile.py` | `make compile-gd` on both pins, 0 unexpected. |
| 2 | Add the clean, parse-error, silent-nonzero, error-before-crash and known-crash cases; keep the sweep crash case; delete `SKIP_ATTEMPTS`. | `scripts/tests/test_gdscript_compile.py` | 6 unit tests pass; the red run before the change failed for the stated stale-skip reason. |
| 3 | Record the reload distinction, the measurements and the new verification rule. | `.llm/knowledge/gdscript-formatter.md` | `make lint-llm`. |
| 4 | Track the engine crash as its own task. | issue #769 | Issue created with the loader and the measured rates. |
| 5 | Review fix round: stop the crash marker from overriding a target error; correct the skip comment; assert the parse path, one invocation and the silent-nonzero fallback. | `scripts/gdscript_compile.py`, `scripts/tests/test_gdscript_compile.py` | Unit tests; `make compile-gd`; the broken-copy negative control still reports the parse error. |

## Prune Ledger

- Fixed at source: the knowledge row said 4.3 "crashes when it loads" the file
  and that `make compile-gd` fails once three loads finish. Both claims are
  replaced with the reload distinction and the check-only verification.
- Considered but not done: a new skill. The fact belongs in the existing
  `gdscript-formatter` knowledge table; a new skill would shadow it.
- Considered but not done: removing the skip. The direct reload still crashes,
  so the sweep still needs the skip until #769 lands.
- Verify-on-touch: the unit test, `make compile-gd`, and issue #769 when the
  engine pin changes.

## Review

- Structural pass: the change deletes the retry loop and one constant, adds one
  helper and one deterministic invocation. The skip list keeps its single
  purpose and the check keeps a negative control. No behavior-preserving
  simplification beyond the deletion was available.
- Fresh-context adversarial review: no blocking findings and five advisory
  findings. Fixed in one round: the crash marker no longer overrides a target
  error; the comment no longer claims the probe skip is parsed directly; the
  test now covers a nonzero exit with no matching error and asserts `--path`
  and one check per skipped file. Recorded as advisory: a valid rewrite can
  keep the skip until #769 lands (the accepted #755 trade-off), and the two
  editor invocations keep their inline subprocess setup because they pass
  different arguments and environment.
- Re-review of the fix delta: pass. The residual advisories are recorded,
  not defects: the probe project's skip is verified through its preloaders
  rather than a second parse; a valid rewrite can keep the skip until #769
  removes it; any signal-11 crash with no target error is accepted as the
  tracked engine bug; the two editor calls keep their inline subprocess setup;
  and the one-check assertion covers `check_only`, not the `skip_problems`
  loop.

## Outcome

- State: findings-acted
- Follow-ups: #769 (engine crash), #13 (remaining B2 scopes), #75 (live
  transport and lifecycle evidence).
