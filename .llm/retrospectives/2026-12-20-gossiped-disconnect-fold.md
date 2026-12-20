# Retrospective: 2026-12-20 gossiped disconnect-fold audit

## Work Under Review

- Scope: test-only audit of the pinned `P2PSession` gossiped remote-disconnect
  fold (`update_player_disconnects`, 15949-16275, with the policy/teardown
  helpers 13765-14392 and the monotone gossip latch in `protocol/mod.rs`) at
  revision `25e8020d1a5fd40c4f16b37f97b5ec5329a8566d`, mapped to the port's
  no-gossip drop surface (own-endpoint observation, roster-bound barrier
  messages, certificate-then-freeze). Adds
  `test_peer_session.gd::gossip_disconnect_fold` (245 assertions per fresh
  shard), the ledger scope `gossiped-disconnect-fold`, one inventory section,
  three documented boundaries (peer-lifecycle third-party-knowledge path,
  peer-session pending-cut ceiling, input-exchange dropped-slot nudge skip),
  one knowledge row and this retrospective. No production change.
- Trigger: the #13 (B2) audit series continues after the launch queue (#44)
  reported no ready launch task; this slice covers the only region between the
  audited step pipeline (6415-7033) and the caller disconnect paths
  (11209-11599) not owned by #48 (coordinated-drop transactions) or hot-join
  machinery.
- Evidence base: focused runs at seed 1701 on 4.3 and 4.7.2 (two fresh
  processes per invocation), the full `test_peer_session.gd` suite (24 cases)
  on both pins at the working candidate, seven targeted production mutants,
  `make lint-source`, `make lint-gd`, `make lint-llm`, `make suite-inventory`,
  `inventory.py` (741 files/401 families), `make gate` (150 suites) and
  `git diff --check`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The pinned fold early-outs on a healthy mesh view (15956-15997, issue #507), mines per-slot connectivity and the minimum confirmed frame over running non-reserved endpoints plus the connected local view (16121-16169), propagates on `!queue_connected && (local_connected \|\| local_min_confirmed > queue_min_confirmed)` (16171-16179), keeps a monotone committed-cut fence (16057-16067), groups the teardown per address with an Emit/Suppress policy (16200-16246) and fail-closes a missing representative on the lazily captured confirmed ceiling (16220-16236, 13921-13932). | fact | Pinned `src/sessions/p2p_session.rs` at `25e8020d`, SHA-256 `5dce451f…92ec4f`; tests 22532-22594, 30027-30102, 34904-35133. |
| 2 | The gossip bit latches monotone per endpoint era (`protocol/mod.rs:1418-1420`, `merge_peer_connect_status` 2908-2910) and only `RemoteDisconnectNotification::UserRequested` ever sends a Goodbye (14004-14011); the teardown path re-adjusts an already-disconnected slot down, re-rolls frozen values and evicts stale checksums (14141-14392). | fact | Same pinned revision; the scope rationale cites each region. |
| 3 | The port has no gossip-driven disconnect fold at all: `_status_code` refuses a `disconnected` or nonzero-`epoch` status with `UNSUPPORTED_KIND` in both directions (`input_endpoint.gd` 406-417) and `_merge_statuses` merges only `last_frame` (476-480). A drop enters only through the survivor's own endpoint event routed into the coordinated barrier, and a prepare that arrives before own observation is buffered (549-555, consumed 305-310) with the 2,000,000 µs link timeout as the backstop. | intentional divergence (documented) | `docs/peer-session.md` 141-143 states the divergence; this audit documents its consequence (third-party knowledge path) in `docs/peer-lifecycle.md`. |
| 4 | The protected obligations survive by different mechanisms: observed disconnect knowledge is never silently dropped (terminal `PROTOCOL_FAILED`, 938-976, versus the pinned `Synchronizing` halt ceiling); frozen cuts and values are monotone by refusal (below-floor cuts refused, `session.gd` 367-384; certified survivors keep their certified frame/value, 575-585; a late lower prepare aborts `MISSING_HISTORY`); a slot freezes only on own observation or an authenticated roster-bound barrier message, and an automatic timeout departure that leaves more than one survivor additionally requires quorum plus witness while the last survivor keeps the one-member freeze without a certificate (244, 245-264, 277-279, 479-485); exactly one departure event set per survivor at one equal cut with certified identical bytes. | intentional divergence set | `gossip_disconnect_fold` pins the observable parity; `pending_drop_holds_gossip_confirmation` pins the pending cut cap (202-209, folded at `peer_session.gd` 978). |
| 5 | While a barrier is pending, its proposed cut caps confirmation (202-209) — the port counterpart of the pinned pending-fold hold — was undocumented; now stated in `docs/peer-session.md`. The nudge check skipping frozen slots (950-952) was undocumented; now stated in `docs/input-exchange.md`. | fixed at source | Both doc paragraphs added; the behaviors were already test-pinned. |
| 6 | The hostile-packet refusal code is `UNSUPPORTED_KIND` (status gate at receive 197-199), not `INVALID_PACKET` as the source-audit outline guessed; identity checks (`WRONG_SOURCE`) and player-set checks run before the status gate, so the hostile carrier must be a captured packet of the attributed sender. | technique | Coordinator correction against the real port surface before writing the case; recorded in `.llm/knowledge/transport-tooling.md`. |
| 7 | Lowering the barrier's initial `cut` to its floor is an equivalent mutant on the reachable path: `_drive_proposer` recomputes the cut from `barrier.upper` and the survivor answers (437, 463) before any consumer reads the initial value. The mutant proposal dropped it in favor of the departed-guard mutant that the case kills. | technique | Mutant analysis recorded here; no run wasted on a knowingly equivalent target. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add the gossip-fold-absent case: equal-cut agreement with the caller reason, fixed post-drop diagnostics view, `UNSUPPORTED_KIND` refusal of hostile `disconnected` and `epoch` gossip on a live attribution, departed-identity immunity, no third-party freeze, post-hostility stability with byte-identical frozen values. | `tests/unit/test_peer_session.gd` | 245 assertions per fresh shard, 0 failures, twice recorded per pin at seed 1701. |
| 2 | Register the case in the ownership inventory. | `scripts/reference/ownership_probes.py` | `make suite-inventory`. |
| 3 | Record the pinned fold contract, the port mapping and the divergence set in the ledger. | `docs/reference/parity-ledger.json` scope `gossiped-disconnect-fold` | `inventory.py` verified 741 files/401 families; `python3 -m json.tool`. |
| 4 | Document the audit with the pinned test-coverage map and the three previously undocumented boundaries. | `docs/reference/INVENTORY.md`, `docs/peer-lifecycle.md`, `docs/peer-session.md`, `docs/input-exchange.md` | `make lint-source`; `make lint-gd`; `git diff --check`. |
| 5 | Add the receive-path-code trap row. | `.llm/knowledge/transport-tooling.md` | `make lint-llm`. |
| 6 | Run seven targeted production mutants across `peer_session.gd`, `input_endpoint.gd` and the `mesh` case; fix one mistabbed target (indentation) and re-run. | `progress/session-793-gossiped-disconnect-fold/mutants.py`, `mutants.log`, `mutants2.log` | `TOTAL 7 KILLED / 0 OTHER`, each by its named assertion, restore byte-clean. |

## Prune Ledger

- Fixed at source: none in production code; the audit found no reachable
  defect. Three documentation gaps (the third-party-knowledge path, the pending
  cut cap, the dropped-slot nudge skip) were corrected in the docs.
- Added: one test case, one ledger scope, one inventory section, three doc
  paragraphs, one knowledge row, one mutant script/log and this retrospective.
- Considered but out of scope: the coordinated-drop transaction internals
  (#48); wire-level Goodbye/Shutdown (the `disconnect-goodbye-shutdown` scope);
  hot-join reactivation machinery (feature-gated upstream, no fixed-membership
  counterpart); the `disconnect_fold_runs` early-out counter (no port
  counterpart; accepted as part of the divergence).
- Verify-on-touch: the focused case and full peer suite on both pins, the
  seven mutants, `make lint-source`, `make lint-gd`, `make lint-llm`,
  `make suite-inventory`, `inventory.py`, `make gate` and `git diff --check`.

## Coordinator notes

- The session ran as a coordinator: a fresh-context read-only source-audit
  subagent produced `progress/session-793-gossiped-disconnect-fold/source-audit.md`
  (15-row contract table), the coordinator verified the load-bearing citations
  at the real port surface, corrected the outline's refusal-code guess and the
  hostile-carrier craft, and wrote the focused case from the corrected outline.
- Selection evidence: main CI green on `4c0738a1` (Gate 50577648713,
  Devcontainer Verify 50577648689), no open PRs, and the milestone's remaining
  items need hosted browsers, physical Apple devices or native relay evidence
  this environment cannot produce, so the queue fallback (continue the #13
  audit series) applied.

## Review

- Fresh-context adversarial review of the working-tree diff found **no
  blockers and four advisories** (`progress/session-793-gossiped-disconnect-fold/adversarial-review.md`).
  It independently re-ran the focused case on both pins (8/8 shards
  `assertions: 244, failures: []` at the pre-fix head), `inventory.py`, all
  four lint gates, `suite-inventory`, the ledger JSON parse, `git diff --check`
  and the pinned SHA-256; verified all 14 pinned citation ranges with fresh
  `sed -n` (12 exact), all 8 ledger markers against the real scanner, all 7
  mutant targets verbatim-unique with mental kill paths plus one end-to-end
  mutant re-run (`disconnected_bit_accepted` KILLED, restore digest-verified),
  all 5 `port_test_ids`, every rationale port citation, the three doc
  paragraphs and the retrospective-vs-receipts consistency.
- Fix round (one, per the review rules), all four advisories applied:
  (A1) the teardown citation `14141-14392` corrected to `14141-14382` in the
  INVENTORY section and the ledger rationale (the old range swept ten lines of
  the unrelated `check_initial_sync` doc comment); (A2) the INVENTORY
  monotone-latch citation retargeted from the `peer_connect_status_has_disconnect`
  getter (1418-1420) to the latch site `merge_peer_connect_status` (2908-2910);
  (A3) the knowledge row's first evidence link relabeled from "Session 793
  inventory audit" to "Session 793 retrospective" (it points at the
  retrospective; the INVENTORY anchor appears later in the same row);
  (A4) the case now filters the captured carrier to `packet.to == 0` (making
  the watcher-bound assumption explicit) and asserts `current_frame` after the
  epoch refusal (coverage symmetry with the `disconnected` refusal block).
- Post-fix verification: focused case re-run on both pins — 245 assertions per
  fresh shard (+1 from the A4 assertion), 0 failures, seed 1701 (receipts
  `focused-fix-4.3.json`, `focused-fix-4.7.2.json`); `make lint-source`,
  `make lint-gd`, `make lint-llm`, `make suite-inventory`, `inventory.py`
  (741 files/401 families) and `git diff --check` re-run green after the fix.
- A final complete feedback scan runs on the pushed head immediately before
  merging; its outcome closes this section.
- Review coverage note: no external automatic review is claimed; the review of
  record is this fresh-context adversarial review plus the complete post-green
  feedback scan.
- External reviews at `701174b8` (published during the scan): the OpenAI review
  reported 0 findings; Cursor Bugbot is billing-blocked ("needs on-demand usage
  enabled") and recorded as unavailable coverage for this head; CodeRabbit
  requested changes with two minor documentation-accuracy findings. Both were
  verified against the real code and fixed in one round: (1) the knowledge
  row's "the checks run in that order" claim replaced with the real guard
  picture (attribution/handshake identity can return `WRONG_SOURCE` before
  decode; the INPUT player-count guard precedes the status gate, so a packet
  failing both returns `INVALID_PACKET`); (2) the automatic-timeout
  quorum/witness requirement qualified with the last-survivor exception
  ("leaves more than one survivor"; the last survivor keeps the one-member
  freeze without a certificate, barrier 244/245-264/277-279/479-485) in the
  INVENTORY section, the ledger rationale and this retrospective's finding 4.
  CodeRabbit's LanguageTool repetition nit at INVENTORY 3055 also applied
  ("the survivor's own endpoint latched the death"). CodeRabbit's own
  additional comments verified the input-exchange nudge sentence and the
  peer-session pending-cut sentence as accurate.

## Outcome

- State: findings-acted (three documentation gaps fixed; the outline's
  refusal-code correction applied before the case was written; one mutant
  target retargeted after a mistabbed first run).
- Focused result: `gossip_disconnect_fold` passes 245 assertions per fresh
  shard with 0 failures in two fresh processes per invocation on Godot 4.3 and
  4.7.2 at seed 1701.
- Full-suite result: 24 cases, 0 failures, both pins at the working candidate.
- Mutation result: seven targeted mutants fail named assertions
  (`TOTAL 7 KILLED / 0 OTHER`), covering the drop-entry route, the pending
  ceiling, the gossip refusal gates, the merge monotonicity and the departed
  guard.
- Limits: the pinned session-level gossip fold and its port divergence only.
  The coordinated-drop agreement machinery stays with #48; wire-level
  Goodbye/Shutdown stays with the `disconnect-goodbye-shutdown` scope; live
  transport and browser qualification stays with #75. No production file
  changed and no production defect was found.
- Retro: findings-acted.
