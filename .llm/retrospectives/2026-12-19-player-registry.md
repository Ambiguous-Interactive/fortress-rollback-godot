# Retrospective: 2026-12-19 player registry audit

## Work Under Review

- Scope: test-only audit of the pinned `PlayerRegistry` role contract and its
  fixed-roster mapping in `FortressPeerSession._configure`. Adds
  `test_peer_session.gd::role_registry` (59 assertions), the ledger scopes
  `fixed-roster-role-derivation` (covered), `registry-required-handle-helpers`
  and `spectator-handle-registry` (not-applicable), an inventory section, one
  transport knowledge row and this retrospective. No production change.
- Trigger: the remaining B2 semantic audit under #13; the launch queue has no
  ready task after #762, and no ledger scope claimed `player_registry.rs`.
- Evidence base: focused `role_registry` runs on 4.3 and 4.7.2 at seed 1701,
  the full `test_peer_session.gd` suite on both pins, seven targeted mutants,
  `make gate`, `make lint-source`, `make lint-gd`, `make lint-llm`,
  `make suite-inventory`, the ledger check and `git diff --check`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Pinned classifies every handle by `PlayerType`; local handles are registered as `PlayerType::Local`, remote handles map one endpoint per distinct address, multiple handles can share an address, and queries return ascending handles from the sorted map. `num_players` counts local+remote but never spectators. | fact | `player_registry.rs:17-27,87-101,162-176,236-250,254-259,295-315,501-535`; builder `add_player` 319-363 and mesh guard 1586-1650; ported tests 567-1033. |
| 2 | The port derives the same local set by matching the local `sender_id` against roster slots and refuses any declared `local_players` that differs from the ascending derived set; an all-local roster and a sender outside the roster are also refused. | fact | `peer_session.gd:104-115`; `config.gd:71-78`; `input_endpoint.gd:48-56` (defense in depth). |
| 3 | Address grouping survives the port: one endpoint per sorted sender identity, `_slots_by_peer` maps it to ascending slots, `_accept_remote` unpacks one input width per slot, and `peer_ids()` returns owned sorted sender identities. | fact | `peer_session.gd:145-159,982-999,708-713`; `role_registry` live assertions. |
| 4 | Pinned permits zero-local and all-local `P2PSession`s; the fixed-membership peer requires at least one local slot and at least one remote because offline play belongs to the driver/expert engine and confirmed-only playback belongs to `FortressSpectatorSession`. | intentional divergence | `peer_session.gd:114`; `config.gd:71`; session split recorded in the inventory. |
| 5 | Pinned carries spectator handles inside the same session; the port's peer has none, so `num_spectators`/spectator endpoints have no counterpart and hosted viewers use the SignalFish spectator host/viewer surfaces. | not applicable | `player_registry.rs:236-265,393-395`; `spectator_session.gd:50-53`; `docs/spectators.md`. |
| 6 | The Rust single-handle helpers (`local/remote_player_handle_required`), `player_type`, `all_player_handles` and `Debug` view are typed conveniences over the same role table; callers name slots explicitly, so no separate behavioral obligation exists. Unknown-handle classification is observable through typed calls (`input_delay` -1, `INVALID_PLAYER` refusals). | not applicable | `player_registry.rs:99-206,419-535`; `session.gd:133-134,266-273`; `test_input_delay.gd:88,237`; `test_peer_session.gd::scheduled_inputs`. |
| 7 | A zero-local peer cannot crash the port even without the peer gate: the endpoint's roster gate refuses an empty local set before the `_core = core` latch, so the peer gate is a caller-contract pin rather than a crash guard. | fact | `input_endpoint.gd:55-56`; `peer_session.gd:137-160`; probe recorded in `progress/session-790/`. |
| 8 | A test that mutates a tracked file — or a `git commit` that moves `HEAD` — while a suite snapshot runs makes the launcher fail with `source_changed`; the launcher compares the working-tree inventory and `rev-parse HEAD` against the capture, and only the top-level `failure` names the cause. Mutants, commits and suites must never run concurrently in one tree. | technique | `progress/session-790/full-peer-4.7.2.json` first run failed with `failure: "source_changed"` while `mutants.py` was editing `peer_session.gd`; the first `make gate` failed the same way after a mid-run commit (`progress/session-790/gate.log`); both reruns serialized and passed. |
| 9 | Fresh-process equality is what the launcher compares, not case pass state; a concurrent source edit or commit is invisible in the per-case records and only the top-level `failure` names the cause. | technique | failed bundles: both shard results identical and passed, `passed: false` with `failure: "source_changed"`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add the role-registry case with the declaration matrix, grouping and live fan-out. | `tests/unit/test_peer_session.gd` | 59 assertions per fresh process, twice per invocation, both pins. |
| 2 | Register the case in the ownership inventory. | `scripts/reference/ownership_probes.py` | `make suite-inventory`. |
| 3 | Record the pinned contract, the port mapping and the reviewed differences. | `docs/reference/INVENTORY.md`, `docs/reference/parity-ledger.json` | `inventory.py` verified 741 files/401 families; `make lint-llm`. |
| 4 | Record the durable technique. | `.llm/knowledge/transport-tooling.md` | `make lint-llm`. |
| 5 | Write this retrospective. | `.llm/retrospectives/2026-12-19-player-registry.md` | Markdown review; `make lint-llm`. |
| 6 | Address the two current-head OpenAI review findings: assert the stored local set is normalized after an unsorted declaration, and assert a refused configure latched no endpoints before the retry. | `tests/unit/test_peer_session.gd` | Focused 59 assertions x 2 on both pins; all seven mutants still killed. |

## Prune Ledger

- Fixed at source: none. The audit found no reachable defect; the
  zero-local crash path is closed by the endpoint roster gate, so the peer gate
  is contract, not crash protection.
- Added: one case, three ledger scopes, one inventory section, one knowledge
  row and this retrospective.
- Considered but out of scope: porting `player_type`/`all_player_handles` as a
  public query API (no caller needs it); accepting a zero-local or all-local
  peer (the supported surfaces cover those roles elsewhere); spectator handle
  tables (separate surfaces); remaining `p2p_session.rs` request/step paths
  (next audit candidate).
- Verify-on-touch: the focused case and full peer suite on both pins, the
  seven mutants, `make gate`, `make lint-source`, `make lint-gd`,
  `make lint-llm`, `make suite-inventory`, `inventory.py` and
  `git diff --check`.

## Coordinator notes

- The session ran as a coordinator: the implementation and evidence stayed on
  the main thread while a fresh-context source-audit subagent was attempted.
- The fresh-context source-audit subagent became unavailable mid-session
  (provider credit limit while the main session was active). The source audit
  was completed on the main thread from the pinned tree; the findings above are
  its record. The adversarial review of the final diff runs as its own
  fresh-context subagent and its outcome is recorded in the session evidence;
  if that review also becomes unavailable, it is recorded as unavailable
  coverage rather than substituted or claimed clean.
