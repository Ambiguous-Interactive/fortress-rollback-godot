# Retrospective: 2026-12-08 Rust GDScript formatter

## Work Under Review

- Scope: PR #716 pinned GDQuest's `gdscript-formatter` 0.28.0, added
  `scripts/gdscript_format.py`, `make format-gd` and `make lint-gd`, and
  removed gdtoolkit. PR B reformatted 266 of 309 GDScript files, cleared
  every lint finding, re-reviewed eleven selector digests and added the
  check to the git hook, `make pre-commit` and the Gate.
- Trigger: large change, harness change, external knowledge (formatter and
  editor extension behavior) and an incident (the first reformat broke
  eight scripts).
- Evidence base: `make test-godot`, `make test-reference`, `make test-oracle`,
  `make pre-commit`, a Godot compile sweep of every script on both engine
  pins, the Python literal and regex anchor sweeps, the selector reader
  comparison, and PR #716 review feedback.

## Findings

| # | Finding | Type | Evidence (file:line / command / measurement) |
| --- | --- | --- | --- |
| 1 | `--verify-structure` was treated as proof that a reformat is safe. It accepted eight rewrites Godot cannot parse. Every check run before committing read GDScript from Python, and none compiled it. Only the full `make test-godot`, run after four more commits were stacked on the reformat, found the breakage, and the branch was rebuilt. | technique | 74 suite errors traced to `diagnostic_trace_reader.gd:53` and `test_signalfish_relay.gd:914`; the `Callable` locals such as `later_state` in `diagnostic_trace_reader.gd`. |
| 2 | `make godot-check` was described as parsing scripts. It does not: it exits 0 with a deliberate syntax error, and it passed the broken tree. | fact | Planted `func broken(:`; `make godot-check` exit 0, no `Parse Error`. |
| 3 | Godot reports only the first syntax error in a file. A compile sweep alone needed a second round for `webrtc_asymmetric.gd`, while a source search for the pattern found every site at once. | fact | Sweep one named line 33; lines 53 and 87 surfaced after it was fixed. |
| 4 | The anchor sweep matched Python literals against GDScript text, so a regex reader slipped: `session_benchmark.source_dictionary` required a dictionary layout the formatter changes. | technique | `test_session_benchmark.py`, all six controls failing with `expected a literal native SESSION_PROFILES dictionary`. |
| 5 | Lint findings go to stdout. A script that read only stderr added none of the 31 ignores, and the rerun caught it at once. | fact | `constant-name ignores added: 0` and then `31 in 18 files`. |
| 6 | Mutation-checking each new guard paid off: the excluded-file staleness check, the no-fetch early return, the dictionary reader and the reader-site comparison each failed when broken. One sanity test was itself wrong (offsets from the comment-stripped text) and was rebuilt before being trusted. | technique (reinforce) | `detects mutated argument: False` from the faulty test, then `True` for three mutations once fixed. |
| 7 | `git checkout -q -- .` during an experiment discarded uncommitted `FORMAT_PASSES` edits, which were redone. | none: common practice | `format_until_stable` in `scripts/gdscript_format.py`, from #716. |
| 8 | `post-create.sh --help` ran the whole setup, because the script takes no arguments. | fact | Stopped the run; every step is idempotent and no tracked file changed. |
| 9 | A review bot said pruning would leave the editor's formatter link dangling. Pruning never removes `.cache/reference/tools`, so the finding was declined with evidence. | none | `PRUNABLE_REFERENCE = ('results',)`; the planner with every age threshold at zero planned 2,747 deletions, none there. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Recorded the structure-check gap, the compile sweep against an unchanged-tree baseline, the first-error limit, the 4.3 crash on `webrtc_physical.gd`, and the formatter's layout and lint facts. | `../knowledge/gdscript-formatter.md` | `make lint-llm` |
| 2 | Told the style skill how to avoid the lambda breakage and to compile every script after a large rewrite. | `../skills/gdscript-style/SKILL.md` | `make lint-llm`; `make llm-index` |
| 3 | Corrected the `godot-check` description. | `Makefile` | The planted-error run above. |
| 4 | Made the benchmark reader accept both layouts, with a test that fails against the old regex. | `scripts/reference/session_benchmark.py`, `test_session_benchmark.py` | `python3 -m unittest test_session_benchmark` before and after the mutation. |
| 5 | Recorded that `post-create.sh` reads no arguments. | `../knowledge/devcontainer-tooling.md` | Script header and argument search. |
| 6 | Added `make compile-gd` to the Gate: it compiles every script under both pins and holds each known failure to a dependency error. | `scripts/gdscript_compile.py`, `.github/workflows/gate.yml` | Restored broken files fail it; `test_gdscript_compile.py` fails for each mutated verdict. |

## Prune Ledger

- Fixed at source: the Makefile's "parse scripts" claim; the style
  skill's transitional advice to pass only changed files until the tree
  was reformatted.
- Retired: gdtoolkit's `gdformatrc` and `gdlintrc` and every
  `# gdlint: disable=` comment, which the new linter ignores.
- Considered, kept: `../research/agent-instruction-files-2026.md` still
  names gdtoolkit as the reason Python is the companion runtime. It is a
  dated research note, and the stdlib-only conclusion still holds.
- Budget: knowledge now has nine topic files, one short of the ~10
  consolidation budget; the next retrospective should consider merging
  `editor-tooling.md` and this note.
- Verify-on-touch: re-ran the exclusion probes (exit 1 and 2), the lint
  stdout probe, both inline-ignore forms, the extension `linterArgs` search
  and the prune planner.

## Outcome

- State: `findings-acted`
- Follow-ups, each awaiting a decision:
  - upstream reports to GDQuest (lambda breakage, multi-pass settling,
    joins past the width) and to the Godot Format extension (`argsLinter`);
  - `.git-blame-ignore-revs` with the reformat's squash commit;
  - committing the 24 `.gd.uid` files that every local Godot import
    regenerates.
