# Retrospective: 2026-12-20 replay session wrapper audit

## Work Under Review

- Scope: test-only audit of the pinned `src/sessions/replay_session.rs`
  `ReplaySession` playback wrapper (1,430 lines, 30 inline tests) at revision
  `25e8020d1a5fd40c4f16b37f97b5ec5329a8566d`, mapped to the port's standalone
  `FortressReplayPlayer` in `addons/fortress_rollback/core/replay_player.gd`.
  Adds `test_replay_expert.gd::exhaustion_boundaries` (41 assertions per fresh
  shard), the ledger scope `replay-session-playback`, one INVENTORY section,
  one ownership-inventory case registration, one sentence in
  `docs/integration.md`, one harness knowledge row and this retrospective. No
  production change.
- Trigger: the launch queue (#44) reports no ready release task (its remaining
  items need hosted browser rooms, physical Apple devices or native relay
  evidence), and the #13 audit series is the recorded fallback. The previous
  session named `src/sessions/replay_session.rs` as the next narrow candidate;
  `semantic_audit_complete` is still false with 45 pending `fortress:src/**`
  decisions, 27 of them without an audit scope.
- Evidence base: focused runs at seed 1701 on 4.3 and 4.7.2 (two fresh
  processes per invocation), the full `test_replay_expert.gd` suite (7 cases,
  3,644 assertions across the shard pair) on both pins, three targeted
  production mutants in `replay_player.gd`, `make lint-source`,
  `make lint-gd`, `make lint-llm`, `make suite-inventory`, `inventory.py`
  (741 files/401 families) and `git diff --check`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Upstream `ReplaySession` emits exactly one event kind — `ReplayDesync` (replay_session.rs:311-315); there is no seek/navigation event in the file. Port navigation (`restore_before`, the viewer) is a port-side superset with no upstream counterpart in this scope. | fact | Pinned file regions 301-319, 609-654; port `replay_player.gd` 364-426. |
| 2 | The port replaces the generic request-vector session with a standalone player: `configure`/`configure_expert` carry the Config obligations (INCOMPATIBLE_RECORDING refusal, 65-66, 114-115), the ordered batch protocol replaces the RequestVec (163-278), and latch-and-stop with pull-based failure evidence replaces the bounded event queue (303-311, 597-601). Six divergences are deliberate and were each already pinned port-side: SAVE-only-on-checksum-rows vs SAVE-per-advance; first-failure latch vs accumulating events; synchronous comparison vs one-frame latency; wrong-length checksum DESYNC vs None-muted comparison; terminal-validation-gated completion vs positional; next-frame-from-0 vs last-frame-from-NULL. | intentional divergence (documented) | Ledger scope `replay-session-playback`; port tests `canonical_parity`, `paused_parity`, `snapshot_failures`, `terminal_validation`, `request_lifetime`, `detects_changed_rules`, viewer `stops_at_divergence`. |
| 3 | Exhaustion cleanliness was unpinned in expert mode: the callback suite pins repeated refusal, the stop and the failed frame for callback `step` (`snapshot_failures`), and the expert suites pin single exhausted calls (`canonical_parity` line 124, `expert_terminal`), but no port assertion covered the expert post-exhaustion diagnostic surface (`failure_code` OK, `failure_frame` −1, empty comparison), repeated expert refusal, the preserved boundary, validation availability after exhaustion, or reconfiguration after exhaustion. | fixed at source (test gap) | New `exhaustion_boundaries` case; three mutants killed by named assertions. |
| 4 | PR #793's `Fixes #13` auto-closed the B2 parent at 2026-12-20T05:28:17Z while the ledger keeps `semantic_audit_complete: false` and pending `fortress:src/**` decisions with no audit scope; session 794 posted further audit evidence to the closed issue. Tracker status did not reflect actual evidence. | tracker defect (reconciled) | Timeline event on #13; reopen comment 7890777107 with the evidence. |
| 5 | The `replay_session.rs` selection had a premise correction: the audit outline initially ranked "empty-recording expert exhaustion" as unpinned, but coordinator verification found `canonical_parity` already asserts the exhausted `begin_advance` code (line 124) and empty `is_complete` (line 123). The genuine gap narrowed to latch cleanliness, repeatability and usability — asserted in the new case without duplicating those pins. | technique | `test_replay_expert.gd` 81-125; new case asserts the same code only inside its diagnostic context. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add the exhaustion-boundaries case: empty validation-budget recording and played-out terminal recording, repeated `FRAME_EXHAUSTED` with clean latch evidence, preserved boundary, the terminal save gate, post-exhaustion validation that actually opens and completes a batch, and exhaustion never blocking reconfiguration. | `tests/unit/test_replay_expert.gd` | 41 assertions per fresh shard, 0 failures, two fresh processes per invocation on 4.3 and 4.7.2 at seed 1701. |
| 2 | Register the case in the ownership inventory. | `scripts/reference/ownership_probes.py` | `make suite-inventory`. |
| 3 | Record the pinned wrapper contract, port mapping and the six divergences in the ledger. | `docs/reference/parity-ledger.json` scope `replay-session-playback` | `inventory.py` verified 741 files/401 families; `python3 -m json.tool`. |
| 4 | Document the audit with the pinned citation map and the divergence narrative. | `docs/reference/INVENTORY.md` "Scoped replay session audit" | `make lint-source`; `git diff --check`. |
| 5 | State the exhaustion-is-not-a-failure boundary in the integration guide. | `docs/integration.md` replay playback section | `make lint-source`. |
| 6 | Run three targeted production mutants across `replay_player.gd` (latched exhaustion, blind terminal gate, unconditional validation save). | `progress/session-796-replay-session-audit/mutants.py`, receipts `mutants/*.json` | `TOTAL 3 KILLED / 0 OTHER`, each by its named assertion, restore byte-clean. |
| 7 | Reopen #13 with the reconciliation evidence and add the auto-close lesson to harness knowledge. | GitHub #13 comment 7890777107; `.llm/knowledge/harness-tooling.md` | `make lint-llm` (harness valid, index/stubs fresh). |

## Prune Ledger

- Fixed at source: none in production code; the audit found no reachable
  defect. One test gap (post-exhaustion latch cleanliness, repeatability and
  usability in expert mode) was closed.
- Added: one test case, one ledger scope, one INVENTORY section, one
  ownership-inventory case, one integration sentence, one knowledge row, one
  mutant script with receipts and this retrospective.
- Considered but out of scope: pinning the pending-files audit state for the
  remaining `fortress:src/**` audit decisions without a scope — 26 at this
  head, 45 pending in total (separate slices under #13); the
  serialization-utility files (`src/checksum.rs` + `src/hash.rs`,
  `src/rle.rs`) stay the named next candidates.
- Verify-on-touch: the focused case and full expert suite on both pins, the
  three mutants, `make lint-source`, `make lint-gd`, `make lint-llm`,
  `make suite-inventory`, `inventory.py`, `make gate` and `git diff --check`.

## Coordinator notes

- The session ran as a coordinator: a fresh-context read-only source-audit
  subagent produced the region map, `advance_frame` contract, inline-test
  inventory and port-mapping candidates for `src/sessions/replay_session.rs`;
  the coordinator verified the load-bearing citations at the real pinned and
  port surfaces (advance_frame 709-755, check_pending_validation 301-319,
  is_complete 505-520, exhaustion tests 885-902 and 1397-1418), corrected the
  outline's U1 ranking against the actual `canonical_parity` assertions, and
  wrote the focused case from the corrected findings.
- Selection evidence: main CI green on `d2279388` (Gate 50593745089), no open
  PRs, launch queue #44 with no ready task ("No ready launch task remains
  after #762"), release milestone items blocked on hosted/physical evidence,
  so the queue fallback (continue the #13 audit series) applied with the
  named next candidate. The #13 closure defect (finding 4) was reconciled
  before selection was recorded.

## Review

- Fresh-context adversarial review of the pushed diff (head `07a1a88f`):
  **three blockers and one advisory, all applied in one fix round**. It
  independently re-ran the focused case on both pins (then 36 assertions per
  shard, 0 failures, two shards per pin), re-summed the full-suite receipts
  (then 3,644 assertions across the shard pair, both pins), re-ran the three
  mutants (`TOTAL 3 KILLED / 0 OTHER`, each by its named assertion, restore
  byte-clean), verified all six divergences in both directions, checked
  every upstream and port citation region against the head tree, the ledger
  mechanics (`inventory.py`, all ten `port_test_ids` against the real
  multi-line `cases()` lists) and the gates.
  - Blocker B1: the knowledge row and this retrospective claimed session 795
    posted audit evidence to the closed #13; only session 794 did (PR #795
    never references #13). Corrected in both records and in the reopen
    comment on GitHub.
  - Blocker B2: the knowledge row's "27 pending `src/**` decisions" dropped
    the "no audit scope" filter and fails its own verification (45 pending
    without the filter; 27 with it at reopen, 26 at this head). Corrected
    with the explicit filter.
  - Blocker B3: this retrospective cited `test_replay_expert.gd` at
    parent-commit line numbers (119/120, 78-121) — the PR's own +4-line
    insertion moved them to 123/124 and 81-125; exactly the citation-drift
    class recorded in the harness knowledge. Corrected to head-tree numbers.
  - Advisory A1: finding 3 overstated the gap ("no port assertion covered
    repeated refused advances, state preservation") — the callback suite
    already pins both for callback `step`. Scoped to expert mode and named
    the existing pins.
- External review of the pushed head `07a1a88f` and `aeadbaa9`: the OpenAI
  review reported 0 findings on `07a1a88f` and one minor finding on
  `aeadbaa9` — after `begin_validate_current_frame()` returns OK the case
  never completes a validation batch, so a regression returning OK with no
  usable validation would pass. Verified against the port semantics (OK
  without a batch is correct when no save is needed, `replay_player.gd`
  180-197) and applied: the played-out branch now uses a v6 terminal
  recording, and after exhaustion the revalidation opens a READY
  validation-only batch that the case completes, keeping the terminal state
  validated (41 assertions per fresh shard, 0 failures on both pins). The
  same review round corrected two further count anchors the post-fix
  re-review caught (28 at the close commit `4670b620`, 27 at the reopen,
  26 at this head): the knowledge row now pins the count to the reopen, and
  this retrospective's remaining pending counts carry the filter.
- Post-fix re-review (fresh context, one round): confirmed B1/B3/A1 applied
  and found the two remaining count anchors (this section's trigger
  paragraph and the knowledge row's close anchor) — both corrected above;
  no further review round.
- CodeRabbit: reviewed and approved head `07a1a88f` with no findings; its
  check reports `skipping` on `aeadbaa9` — recorded as unavailable coverage
  for that exact head with its prior approval clean, covered instead by the
  adversarial rounds above and the complete feedback scan.

## Outcome

- State: findings-acted (one adversarial round; three blockers and one
  advisory applied in this fix round; no production defect found and no
  production file changed).
- Focused result: `exhaustion_boundaries` passes 41 assertions per fresh
  shard with 0 failures in two fresh processes per invocation on Godot 4.3
  and 4.7.2 at seed 1701.
- Full-suite result: `test_replay_expert.gd` 7 cases, 0 failures on both
  pins (full counts in the session receipts).
- Mutation result: three targeted `replay_player.gd` mutants fail named
  assertions (`TOTAL 3 KILLED / 0 OTHER`, restore digest-verified).
- Limits: the pinned replay playback wrapper and its port divergence only;
  the record-side recorder scopes stay under `replay-container-bounds`; the
  remaining `fortress:src/**` audit decisions without a scope — 26 at this
  head, 45 pending in total — stay under #13.
- Retro: findings-acted.
