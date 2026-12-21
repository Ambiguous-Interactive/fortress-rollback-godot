# Retrospective: 2026-12-20 convergence, JSON and error surface audit (coordinator, 3 issues)

## Work Under Review

- Scope: test-and-ledger audit of three pinned sources at revision
  `25e8020d1a5fd40c4f16b37f97b5ec5329a8566d` —
  `src/sessions/checksum_basis.rs` (468 lines), `src/json.rs` (214) and
  `src/error.rs` (2,867) — landing the ledger scopes
  `converged-checksum-basis-tracker`, `diagnostic-json-serialization` and
  `typed-failure-taxonomy` and the INVENTORY section "Scoped convergence,
  JSON and error surface audit". No production change. Pending
  `fortress:src/**` decisions without a scope drop 22 → 19.
- Coordinator session addressing three open issues in parallel:
  #13 (audit slice), #44 (launch-queue reconciliation) and #451
  (rollout-window p95/runner-cost measurement).
- Trigger: launch queue #44 reports no ready release task (its remaining
  items need hosted browser rooms, physical Apple devices or native relay
  evidence), so the recorded queue fallback applied with the exact next
  candidates the final #44 comment named.
- PR: #798, heads `8e3f71df` → `8fb09932` (adversarial fix round) →
  `5540ad54` (CodeRabbit fix). Branch `agent/convergence-json-error-audit`.
- Harness close-out: this PR also lands the session retrospective and the
  `devcontainer-tooling` knowledge row, plus the iteration-report jobs-page
  transport fix (commit 1) that unblocks the #451 collection.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The pinned converged checksum-basis tracker (#562 repair: domain-separated per-slot term, monotone boundary rule, order-independent wrapping fold) has no GDScript carrier at all — the port compares raw 16-byte checksums on retained scheduled history with no token map anywhere, and the absence is already pinned negatively. | fact (recorded divergence) | `peer_checksums.gd` 11-12/35-46/105-141 token-free; `protocol_types.gd` Message 72/91-92; `input_endpoint.gd` 638-653; `test_input_endpoint.gd::checksum_report_retention` 2774-2775, 3000-3006. |
| 2 | The pinned fallible exact-reservation JSON serializer has no GDScript carrier; the surviving obligations (style split, determinism, escape-canonical validity) land on `FortressDiagnosticTrace.to_json`, and failure observability moves from typed errors to process-level gates (strict 36-export probe; explicit over-budget empty export). | fact (recorded divergence) | `diagnostic_trace.gd` 19-44; `diagnostic_json.py` 19-24, 39-50; `replay_viewer.gd` 21, 652-681. |
| 3 | The upstream 108-variant typed-failure taxonomy maps to seven numeric `Code` enums in separate numeric spaces; only three of the seven spaces define `reason_text` statics (session, input endpoint, relay transport), and the behavioral families are already dispositioned by twelve home scopes. | fact (recorded divergence) | The three `reason_text` definitions are the only matches repo-wide; scope text names the four spaces without a helper. |
| 4 | The fresh-context adversarial round (0 blockers, 10 advisories) was entirely citation-precision: off-by-one ranges, a truncated class link, a two-number citation ambiguous under the file's own range convention, a claim citing only half its evidence, key-order drift from the canonical byte form, and an over-broad "pinned by codes that exist in only one of the two enums". | technique | Adversarial round 1 findings 1-10, all fixed in `8fb09932`; post-fix re-review PASS with 0 blockers. |
| 5 | CodeRabbit's one minor at `8fb09932` caught a real overstatement both human-style rounds missed: the taxonomy entry implied every `Code` enum carries a `reason_text` static; only three do. | tracker defect (fixed) | `static func reason_text` matches exactly three files; fixed in `5540ad54`; CodeRabbit then hit its own rate limit at the new head (check `neutral` "Review rate limited", run c50ba056), recorded per the GOAL work-style as non-blocking with prior findings addressed and OpenAI 0 findings at the delivered head. |
| 6 | This devcontainer's `gh api`/GraphQL calls fail in bursts (TLS handshake timeout, unexpected EOF, 502) under concurrent API sweeps; process-level restarts lose all progress at a random late point, while per-call patient retries (12 tries, capped backoff) with ≤3 workers survive the same bursts. | technique | Three collection attempts died at PR 778, PR 758, run 47393199999 (7/7 exhausted 502 burst); the patient 3-worker shim completed the same collection. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Three read-only fresh-context source-audit subagents mapped regions, contracts, inline tests, port mappings and proposed scopes; the coordinator re-verified every load-bearing citation at the real pinned and port files before writing scopes (correcting three subagent line numbers and one case name). | subagent reports + session log | Coordinator verification pass; digest-verified pinned tree (`sha256sum` matched ledger digests before launch). |
| 2 | Ledger scopes + INVENTORY section landed; inventory verifier and its self-tests pass. | `docs/reference/parity-ledger.json`, `docs/reference/INVENTORY.md` | `inventory.py` verified 741 files/401 families; `test_inventory.py` 14 tests OK; pending-without-scope 22 → 19. |
| 3 | Every scope-referenced case run on both pins, twice per case, receipts kept. | `progress/session-798-triple-audit/*.json` | All passed: e.g. `checksum_report_retention` 220, `bounded_wire_admission` 419, `real_desync` 618, `owned_window` 51 assertions per repeat on 4.3 and 4.7.2 at seed 1701, 0 failures. |
| 4 | Adversarial fix round + post-fix re-review + bot-review fix, each followed by re-verified tooling. | `8fb09932`, `5540ad54` | inventory/lint/diff-check re-run after each commit; `owned_window` receipts on both pins. |
| 5 | `make gate` at the audited head selected all 150 unit suites (ledger is an untraced input) and passed. | `.cache/tests/latest.json` | Gate exit 0; CI Gate success at both pushed heads. |
| 6 | #451 rollout-window measurement attempted five times; every attempt failed inside GitHub's Actions API (bursty 502/TLS streaks, then the deterministic 100-job-page 502 isolated by direct page probes). The transport fix and a committed per-call retry wrapper ship in this PR; the collection reruns from merged main and the verdict lands on #451. | `scripts/github/iteration_report.py`, `scripts/github/iteration_report_retry.py` | Red/green page probes recorded in the fix commit; the five failure signatures are in the retrospective and session log. |

## Prune Ledger

- Fixed at source: none; the audits found no reachable production defect, so
  no production file changed (verified: the PR diff touches only
  `docs/reference/parity-ledger.json` and `docs/reference/INVENTORY.md`).
- Added: three ledger scopes, one INVENTORY section, one machine-local shim
  script with receipts, this retrospective.
- Considered but out of scope: a `reason_codes` test case pinning the
  seven-space numeric disjointness — the existing
  `test_session_reason_text.gd` already pins the fallback and the two-space
  discrimination the online paths need; a new suite would duplicate it.
- Prune check: no skill or knowledge row became stale from this session —
  the audit series' process guidance (coordinator + read-only subagents,
  citation re-verification) is recorded in `.llm/skills/` and matched what
  this session did; the one new durable fact (gh API burst behavior under
  concurrent sweeps) landed as a `devcontainer-tooling.md` knowledge row
  instead of prose in a skill, because it is an environment fact, not a
  workflow rule. Stale queue text was pruned by posting the refreshed
  "next ready task" paragraph on #44.
- Verify-on-touch: `inventory.py`, `test_inventory.py`, `make lint-source`,
  `make gate`, focused both-pin runs, `git diff --check` after every commit.

## Coordinator notes

- Selection evidence: main CI green on `a39441fa` (Gate 50671249748); no
  open PRs; launch queue #44 with no ready task; release-milestone items
  blocked on hosted/physical evidence; the queue's named next candidates
  (`src/sessions/checksum_basis.rs`, `src/error.rs`, `src/json.rs`) all
  confirmed in the pending-without-scope list before selection.
- Parallel structure: three audit subagents ran concurrently with the #451
  measurement; the coordinator's critical path was citation verification and
  scope writing, not waiting.
- The adversarial subagents were given the diff plus the spec excerpt only
  (no author rationale), and their findings were re-verified line-by-line
  before acting — one advisory (the two-number `peer_checksums.gd` citation)
  was itself ambiguous and was fixed with explicit ranges.

## Outcome

- Merged: PR #798 squash-merged through the merge queue at 2026-12-20T20:44:42Z
  as `0bd4ef6b05eb94cf61bcf41af0385e9a6c38c628`; grouped qualification run
  50676852083 = 72 successful jobs, two conditional skips; local `main`
  ff-only pulled to `0bd4ef6b` == `origin/main`, worktree clean.
- Issue updates: #13 acceptance evidence
  (issuecomment-7894236205); #44 queue reconciliation
  (issuecomment-7894236483) with the next ready task and remaining narrow
  candidates recorded.
- Pending `fortress:src/**` decisions without an audit scope: 19 at the
  merged head (22 at `a39441fa`).
- #451: five full-window collection attempts failed inside GitHub's Actions
  API — bursty 502/TLS-timeout streaks plus a deterministic 502 on 100-job
  pages of the 222-job run 47393199999 (isolated by direct page probes:
  `per_page=100&page=2` always 502, pages 1/3 fine; `per_page=50` fetches
  all five pages). The transport fix
  (`scripts/github/iteration_report.py` jobs pages at 50, guards unchanged)
  ships in this PR's first commit, and the collection reruns from merged
  main immediately after; the verdict and retained JSON are recorded on #451
  as the session's closing step. Session time at the fix merge: ~2h25m of
  the 4h limit; the collection, verdict and this PR's merge fit inside it.
- Limits: telemetry.rs and metrics.rs payload shapes stay with their own
  pending decisions; the barrier-digest basis stays recorded (aligning it is
  a production decision).
