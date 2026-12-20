# Retrospective: 2026-12-20 caller disconnect request audit

## Work Under Review

- Scope: test-only audit of the pinned `P2PSession` caller-requested
  disconnect/removal request paths (`disconnect_player`, `remove_player`,
  `disconnect_behavior`) at revision `25e8020d1a5fd40c4f16b37f97b5ec5329a8566d`,
  mapped to the port's fixed-membership departure surface. Adds
  `test_peer_session.gd::caller_departure_requests` (474 assertions per fresh
  process), the ledger scope `caller-disconnect-request-paths`, one inventory
  section, two documented boundaries in `docs/peer-lifecycle.md`, one
  transport knowledge row and this retrospective. No production change.
- Trigger: the remaining `p2p_session.rs` request/step candidate named by the
  2026-12-19 player-registry retrospective; the launch queue (#44) has no
  ready launch task after #762.
- Evidence base: focused runs at seed 1701 on 4.3 and 4.7.2 (two fresh
  processes per invocation), the full `test_peer_session.gd` suite on both
  pins (22 cases, 22,896 assertions per fresh process, 0 failures), six
  targeted production mutants, `make lint-source`, `make suite-inventory`,
  `make lint-llm`, `make lint-gd`, `python3 scripts/reference/inventory.py`
  (741 files/401 families) and `git diff --check`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Pinned `remove_player` (11426-11487) refuses a latched confirmed ceiling with `WrongProtocolState{Halted}`, unknown and spectator handles with `DisconnectInvalidHandle`, local handles with `DisconnectLocalPlayer`, an already-removed slot with `PlayerAlreadyRemoved`, and hands the rest to `begin_coordinated_drop`. `disconnect_player` (11542-11599) maps a connected remote to `disconnect_player_with_policy(..., Halt, Suppress, DisconnectAndHalt, UserRequested)` and disconnects spectators at NULL frame. | fact | Pinned `src/sessions/p2p_session.rs` at `25e8020d`, SHA-256 `5dce451f…92ec4f`; inline kick tests 30557-30604, halt-ceiling rejection 23494-23553, reopened-pending taxonomy 40596-40700. |
| 2 | The fixed-membership port has no per-handle disconnect API: whole-session `close(now_us, reason)` is the only caller-initiated departure; a single-peer departure is that peer closing its own endpoints, and survivors observe the Goodbye into the coordinated barrier and agree one frozen frame. | intentional divergence | `peer_session.gd` 755-784 (close), 1056-1061 (`_collect_events` disconnected branch), 1074-1079 (`_drop_peer`); `peer_drop_barrier.gd` 223-312. |
| 3 | The protected obligation survives the API-shape divergence: `caller_departure_requests` pins the close-only method set (with the inherited `Object.disconnect` trap), equal survivor cuts, the caller reason on observed `disconnected` events, late departed-packet immunity (`_receive` early-return 844-848), and the frozen-value continuation where the cut row reads CONFIRMED and only frames past the freeze read `DISCONNECTED`. | fact | `tests/unit/test_peer_session.gd::caller_departure_requests`; `input_queue.gd` 359-362 (`frame > _frozen_frame`). |
| 4 | Two port boundaries were undocumented: the fixed post-departure caller view (`peer_ids()` never shrinks; `diagnostics()` flags the departed row once the agreement commits — `departed` transiently after the Goodbye, then `dropped` with `freeze_frame`) and the teardown's reason-255 shutdown goodbyes. Both are now documented in `docs/peer-lifecycle.md`. | fixed at source | `peer_session.gd` 644-654, 1244-1259; the `close_skips_links` mutant failed `the survivor records the caller reason` with actual 255, proving the 255 path is reachable and observable. |
| 5 | A mutant replacement that rewraps the guarded call instead of removing it is an equivalent mutant: `_endpoint(index).close(now_us, reason) != I.Code.OK and false` still queued the goodbyes and the case passed (SURVIVED); replacing the call with a constant made the same case kill it. | technique | `progress/session-791/mutants2.log` `TOTAL 6 KILLED / 0 OTHER`; first-pass transcript recorded the boolean-expression variant as SURVIVED with no assertion failures. |
| 6 | An initial assertion encoded the frozen-slot boundary wrong: the case expected `DISCONNECTED` at the cut frame, but the queue contract applies `DISCONNECTED` only past the freeze (`frame > _frozen_frame`); the real run corrected it, and the final case pins both sides of the boundary. | technique | First `first-4.7.2.json` failures `the departed slot reads as disconnected` (actual 1, expected 3); final focused runs 474 assertions, 0 failures, both pins. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add the caller-departure case: method set, three-peer CONTINUE mesh, caller goodbye departure, one counted departure event per survivor, fixed caller view, guard-dependent departed-packet replay, frozen-value continuation. | `tests/unit/test_peer_session.gd` | 474 assertions per fresh process, twice per invocation, both pins. |
| 2 | Register the case in the ownership inventory. | `scripts/reference/ownership_probes.py` | `make suite-inventory`. |
| 3 | Record the pinned contract, the port mapping and the divergence in the ledger. | `docs/reference/parity-ledger.json` scope `caller-disconnect-request-paths` | `python3 scripts/reference/inventory.py` verified 741 files/401 families; `python3 -m json.tool`. |
| 4 | Document the audit with the pinned test-coverage map and the two previously undocumented boundaries. | `docs/reference/INVENTORY.md`, `docs/peer-lifecycle.md` | `make lint-source`; `make lint-llm`; `git diff --check`. |
| 5 | Add the mutant-validity technique and the divergence traps. | `.llm/knowledge/transport-tooling.md` | `make lint-llm`. |
| 6 | Run six targeted production mutants; rewrite the broken target and re-run. | `progress/session-791/mutants.py`, `mutants2.log` | `TOTAL 6 KILLED / 0 OTHER`, named assertion failures, restore byte-clean. |

## Prune Ledger

- Fixed at source: none in production code; the audit found no reachable
  defect. Two documentation gaps (fixed caller view, shutdown reason 255)
  were corrected in `docs/peer-lifecycle.md`.
- Added: one test case, one ledger scope, one inventory section, two doc
  paragraphs, one knowledge row, one mutant script/log and this retrospective.
- Considered but out of scope: the coordinated-drop agreement machinery,
  witness and transfer qualification (issue #48); wire-level Goodbye/Shutdown
  and endpoint close (the `disconnect-goodbye-shutdown` scope); the
  `DisconnectBehavior` policy surface (no port counterpart; no caller needs
  it); remaining `p2p_session.rs` families (next audit candidates).
- Verify-on-touch: the focused case and full peer suite on both pins, the six
  mutants, `make lint-source`, `make suite-inventory`, `make lint-llm`,
  `make lint-gd`, `inventory.py` and `git diff --check`.

## Coordinator notes

- The session ran as a coordinator: a fresh-context source-audit subagent
  produced `progress/session-791-source-audit.md` (25-row contract table, no
  production defect), the coordinator wrote the focused case from its
  outline, and a fresh-context adversarial review subagent reviewed the final
  diff. The first review dispatch went to the audit subagent's session by
  mistake and was stood down unperformed; the recorded review is the fresh
  session's, and the mistake itself is recorded here because the review rule
  treats a same-context review as unavailable coverage.
- Review outcome: recorded in the Review section below.

## Review

- Fresh-context adversarial review of the working-tree diff found no blockers
  and two advisories. It re-ran the focused case on both pins
  (`{"passed": true}`, 229 assertions per run), `inventory.py`, the lints,
  `python3 -m json.tool`, the pinned hash and all six mutant targets
  (verbatim-unique), traced the 229-vs-474 question to the runner's
  two-repetition loop (`scenario_runner.gd:69`) and confirmed the receipts,
  and verified the event taxonomy, late-packet early-return, freeze boundary
  and every pinned citation it attacked.
- Advisory 1 (applied): the diagnostics claim was unconditional while a
  departed row carries `departed`, not `dropped`/`freeze_frame`, between
  Goodbye observation and the committed freeze; `docs/peer-lifecycle.md` and
  `docs/reference/INVENTORY.md` now state the transient `departed` window and
  the committed `dropped`/`freeze_frame` shape.
- Advisory 2 (applied): the retrospective is part of the committed change set
  as repository convention requires.
- CodeRabbit review at `27caf7ad` requested changes with five minor findings;
  OpenAI review at the same head reported zero findings. All five were fixed
  in one round: (1) the case now counts `peer_dropped` events per survivor and
  asserts exactly one naming the departed identity; (2) the stale replay was
  replaced with a future-frame replay above the watcher's frontier whose
  assertions depend on the departed-sender guard (`_receive` 844-848) rather
  than ordinary duplicate handling; (3) the ledger rationale qualifies
  survivor agreement with the `CONTINUE` policy and contrasts the default
  `HALT`; (4) the ledger and inventory policy claim now distinguishes the
  pinned getter and per-request tuple from the port's one config-time
  `disconnect_behavior` that the barrier reads; (5) the retrospective
  diagnostics claim states the transient `departed` window.
- A final complete feedback scan runs on the fix head immediately before
  merging; its outcome closes this section.
- The mistaken first review dispatch to the same-context audit subagent was
  stood down before it reviewed anything; the recorded review is the fresh
  session's. That dispatch error is itself recorded in Coordinator notes as
  unavailable same-context coverage, never counted as a review.

## Outcome

- State: findings-acted (both advisories applied in one fix round; the
  fix-delta is the qualified wording and the staged retrospective — no code
  change, so the reviewed case receipts remain the operative evidence).
- Focused result: `caller_departure_requests` passes 474 assertions per fresh
  process in two fresh processes per invocation, twice recorded per pin at
  seed 1701 on Godot 4.3 and 4.7.2.
- Full-suite result: 22 cases, 22,896 assertions per fresh process, 0
  failures, both pins; clean-tree bundles bind the candidate commit.
- Mutation result: six targeted `peer_session.gd` mutants fail named
  assertions (`TOTAL 6 KILLED / 0 OTHER`), including the rewritten
  `close_skips_links` target.
- Limits: pinned caller disconnect/removal entry paths and the port's
  fixed-membership departure mapping only. The coordinated-drop agreement,
  witness and transfer qualification stays with #48; wire-level Goodbye,
  Shutdown and endpoint close stays with the `disconnect-goodbye-shutdown`
  scope; live transport and browser qualification stays with #75. No
  production file changed and no production defect was found.
- Retro: findings-acted.
