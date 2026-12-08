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
| 10 | The reformat also moved an `or` inside an `await` in `spectator_browser_host.gd`. Neither the structure check nor the compile check saw it: the formatter's parser misreads `await` the same way on both sides, and the script was on the known-failure list, which accepted any dependency error. A review bot found it after the PR opened. | fact | Godot rejected the reformatted line in a probe-style project. gdtoolkit parse trees and a precedence check of the 87 added parenthesis pairs found no other change. |
| 11 | A known-failure list hides a script's own errors. Staging the layout a probe really runs in turned 20 of 22 listed scripts into ones the check compiles. | technique | `make compile-gd` compiles all 20 on both pins; with the broken line restored, it fails. |
| 12 | A second adversarial review still found the compile check too lenient. A known failure passed with any dependency error, the parse-error fixture only had to fail, 19 staged probe scripts loaded only as dependencies, and nothing showed the 4.3 skip was still needed. Every check that accepts a failure must name the failure it accepts. | technique | Each of the reviewer's mutations passed before and fails now. Compiling every staged script found the 4.3 crash in the probe project too. |
| 13 | One shared probe project cannot show that each probe stages every file it uses: a script there can preload a sibling its own probe never copies. The check now claims only that each script compiles, and leaves staging to the probe's own run. | fact | A `preload("res://webrtc_game.gd")` added to `signalfish_probe_relay_controls.gd` still passed `make compile-gd`, though `signalfish_probe.py:113-117` stages five scripts and not `webrtc_game.gd`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Recorded the structure-check gap, the compile sweep against an unchanged-tree baseline, the first-error limit, the 4.3 crash on `webrtc_physical.gd`, and the formatter's layout and lint facts. | `../knowledge/gdscript-formatter.md` | `make lint-llm` |
| 2 | Told the style skill how to avoid the lambda breakage and to compile every script after a large rewrite. | `../skills/gdscript-style/SKILL.md` | `make lint-llm`; `make llm-index` |
| 3 | Corrected the `godot-check` description. | `Makefile` | The planted-error run above. |
| 4 | Made the benchmark reader accept both layouts, with a test that fails against the old regex. | `scripts/reference/session_benchmark.py`, `test_session_benchmark.py` | `python3 -m unittest test_session_benchmark` before and after the mutation. |
| 5 | Recorded that `post-create.sh` reads no arguments. | `../knowledge/devcontainer-tooling.md` | Script header and argument search. |
| 6 | Added `make compile-gd` to the Gate: it compiles every script under both pins and holds each known failure to its exact errors. | `scripts/gdscript_compile.py`, `.github/workflows/gate.yml` | Restored broken files fail it; `test_gdscript_compile.py` fails for each mutated verdict. |
| 7 | Put the awaited value in a local, made `make lint-gd` reject `await (`, and compiled the probe scripts in a staged probe project inside a disposable copy that keeps Godot out of the working tree. Recorded the `await` precedence fact and the parse-tree audit. | `scripts/reference/spectator_browser_host.gd`, `scripts/gdscript_format.py`, `scripts/gdscript_compile.py`, `../knowledge/gdscript-formatter.md`, `../skills/gdscript-style/SKILL.md` | Each guard's test fails when the guard is removed; the restored line fails `make compile-gd`. |
| 8 | Held each known failure to its exact errors, compiled every staged probe script, made the check prove the 4.3 skip is still needed, named the script a crash stops on, and let the `await (` scan follow a string past a backslash and newline. | `scripts/gdscript_compile.py`, `scripts/gdscript_format.py`, `../knowledge/gdscript-formatter.md` | Eight mutations of the compile verdicts and the old string pattern each fail a test; three full `make compile-gd` runs pass. |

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
- Declined: upstream reports to GDQuest and the Godot Format extension.
  The user chose not to file outside this organization; the facts stay in
  `../knowledge/gdscript-formatter.md`.
- Follow-ups, done after #717 merged:
  - `.git-blame-ignore-revs` lists its squash commit, `b1acb640`;
  - the 24 `.gd.uid` files that every local Godot import regenerated are
    tracked. A fresh import of a project copy now creates no file.
