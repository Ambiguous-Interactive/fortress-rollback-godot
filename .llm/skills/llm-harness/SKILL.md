---
name: llm-harness
description: "How to maintain this repo's AI agent harness: .llm layout, 300-line caps, SKILL.md authoring, index/stub regeneration, pointer files, git hooks, CI. Use when editing .llm/, agent pointer files, or scripts/llm tooling."
metadata:
  category: core
---

# LLM Harness Maintenance

This repo's agentic harness: canonical context + skills in `.llm/`, thin
pointer files per vendor, generated Agent-Skills stubs, and linters enforced
by tests, git hooks, and CI. Inspired by the
[unity-helpers](https://github.com/wallstop/unity-helpers) harness, upgraded
to the [Agent Skills](https://agentskills.io) `SKILL.md` standard.

## Invariants (all enforced by tooling)

1. **Length caps**: 300 lines hard limit for scoped markdown (soft warning at
   270; "at limit" = critical); 180 lines for root `PLAN.md` (soft warning at
   150); 120 lines for root `GOAL.md` (soft warning at 100); 50 lines for
   pointer files. Enforced by `scripts/llm/check_llm_file_lengths.py`.
2. **Generated files are never hand-edited**: `.llm/skills/index.md`,
   `.claude/skills/*/SKILL.md`, `.agents/skills/*/SKILL.md`. CI regenerates
   and fails on drift.
3. **Frontmatter contract**: `name` == directory name, lowercase + single
   hyphens; single-line `description` <= 1024 chars containing concrete
   trigger keywords; `metadata.category` in {core, performance, feature}.
4. **Encoding**: UTF-8, no BOM, LF-only, single trailing newline.
5. **Link integrity**: every relative markdown link inside `.llm/**` must
   resolve to a real file. Links into root `progress/` are explicitly local-only;
   they may be absent in a clean checkout. Keep shared evidence in tracked artifacts.
6. **Pointer delegation**: each pointer file must contain its exact
   delegation link (see `POINTER_FILES` in `scripts/llm/llm_paths.py`).

## Adding a Skill

```sh
cp .llm/templates/SKILL.template.md .llm/skills/<name>/SKILL.md
# edit frontmatter + body (<= 300 lines), then:
make llm-index && make lint-llm && make test-llm
```

Commit regenerated index + stubs together with the new skill.

## Editing `context.md`

- Exactly one H1; keep it under ~270 lines so it does not approach the cap.
- Rules stay one line each and link the owning skill — never duplicate skill
  content here (the skill is the depth; the context is the map).
- After edits: `make llm-index && make lint-llm`.

## Editing `PLAN.md`

The root plan is a map, not a status log. It gets its own 180-line cap
(over = error, at = critical, >150 warns with `--verbose`) enforced by the
same length checker in hooks and CI.

- Keep: purpose, durable product decisions, architecture boundaries, epic
  gates, open-work pointers, the "where truth lives" table and the session loop.
- Move: task status/dependencies to GitHub issues, contracts and evidence to
  `docs/`, past work to git history/CHANGELOG/retrospectives, session narrative
  to machine-local `progress/`, and reusable procedure to skills.
- Delete completed or obsolete entries every session. Do not paste session
  results into an existing section.
- After editing: `make lint-llm`. Rationale and evidence:
  [plan hygiene](../../knowledge/plan-hygiene.md).

## Editing `GOAL.md`

The root goal is the session contract, not a plan or a status log. Keep the
upstream contract at the top (fully green, feedback addressed), then the
repository-specific objective, work style, quality bar, review loop and
progress rules. Procedure lives in skills; the goal links to them. It is
capped at 120 lines by `scripts/llm/check_llm_file_lengths.py`, and
`scripts/tests/test_llm_repo_state.py` pins the upstream, delivery, quality,
evidence and product-outcome phrases so a future edit cannot silently drop
the contract. The outcome contract points at
[developer journeys](../../../docs/user-journeys.md) and the no-audit-fallback
rule in [verification policy](../../../docs/verification-policy.md#product-scorecard-and-session-value).

## Tooling Map

| Script | Role |
| --- | --- |
| `scripts/llm/llm_paths.py` | Single source of truth: paths, caps, pointer list, scope |
| `scripts/llm/check_llm_file_lengths.py` | Length ladder (error/critical/warning) |
| `scripts/llm/generate_llm_index.py` | Deterministic `index.md` generator (`--check`/`--write`) |
| `scripts/llm/generate_skill_stubs.py` | Agent stub generator (`--check`/`--write`/`--prune`) |
| `scripts/llm/lint_llm_instructions.py` | Meta-lint: pointers, context, frontmatter, encoding, links |
| `scripts/tests/` | unittest suite; includes full-repo integration tests |

## Workflows

- **Change .llm content**: edit -> `make llm-index` -> `make lint-llm` ->
  `make test-llm` -> commit everything.
- **Add a vendor pointer**: add the entry to `POINTER_FILES` in
  `llm_paths.py`, create the thin file, extend the research note
  (`.llm/research/agent-instruction-files-2026.md`) with the discovery-path
  evidence.
- **Change tooling**: update tests FIRST (red), then the script (green);
  CI runs the same suite.

## Session Delivery

Guidance changes use [user-copy](../user-copy/SKILL.md). Finish the session with
[ship-session](../ship-session/SKILL.md): green current-head CI, a complete
post-green feedback scan, squash merge, and local Git synchronization.
Editors and formatters use 180-character source lines; run `make lint-source`.
Keep line width separate from the markdown file line-count caps above.

Use [GitHub operations](../github-operations/SKILL.md) for hosted issues, PRs and CI:
authenticated MCP first, then authenticated `gh` for gaps.

## Design Rationale

Why 300 lines? Instruction files compete for attention; long files get
skimmed or truncated by front-ends. The cap is deliberately checked in three
layers (tests, hooks, CI) so a local misconfiguration cannot silently merge
oversized context. Why generated stubs? Vendors each demand their own
directory; stubs keep a single canonical body while satisfying every
discovery path. Evidence and the vendor matrix live in
`.llm/research/agent-instruction-files-2026.md`.
