# Retrospective: 2027-01-01 wide-mesh long capture

## Work Under Review

- Scope: keep bounded wide-mesh browser observation past the dense 256-frame
  window, retain long input history, and validate long-room acknowledgements
  and status frames. Changes cover the development observer, the receipt
  validator, a synthetic fixture, unit and reference regressions, docs and
  knowledge.
- Trigger: queue item 1 (browser online room reliability, #75/#38) reproduced a
  deterministic local failure of `signalfish_webrtc_probe.py --online-wide-mesh`
  on main `d6449e85`; the 8-seat room reached frame 380–410 while replacement
  signaling retried and gameplay continued over relay.
- Evidence base: pre-fix red browser receipts in
  `/tmp/online-wide-mesh-lfBc` and `/tmp/online-wide-mesh-47Np`; post-fix green
  receipts on both pins; focused Python and GDScript tests; `make gate`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | `online_bridge.gd` capped input history at 256 frames and canonical snapshots at frame 255; the validator rejected any confirmed frontier at or above the captured history, so a slow host whose replacement took ~20 s failed the wide-mesh acceptance check even though relay gameplay and replacement channels were correct. | test harness defect (fixed) | Red: `validate_wide_mesh` raised `wide mesh gameplay changed identity or lost a confirmed frontier` with `confirmed=372, inputs=256`; after raising history capture and sparse checkpoints both pins passed all three rooms. |
| 2 | Raising only history exposed two more hardcoded 256 limits in `validate_held_input`: `ack` and per-peer status `received` frames were bounded to `255`, rejecting valid long-room input packets with `online example delayed packet differs from original submitted inputs`. | test harness defect (fixed) | Red on the intermediate run: packet `start=418 ack=420`; changing the bounds to the observed-frame cap passed the same receipt (`2386` comparisons in the 8-seat room). |
| 3 | Keeping every snapshot beyond frame 255 would grow the JSON receipt without bound; sparse every-16-frame checkpoints retain post-recovery canonical evidence while keeping room observation bounded to 8,192 frames. | technique | `online_bridge.gd` `MAX_OBSERVED_FRAMES=8192`, `DENSE_SNAPSHOT_FRAMES=256`, `SPARSE_SNAPSHOT_INTERVAL=16`; 8-seat after sample had 266 snapshots (256 dense + 10 sparse) and 416 inputs. |
| 4 | Constant drift between the GDScript observer and Python validator would recreate the same mismatch; a source-shape test pins all three constants. | rule | `test_bridge_wide_capture_constants_match_the_probe`; `wide_capture` unit case fails on old caps (`inputs.size()` 256, checkpoint 256 missing). |
| 5 | Bounding long-room acknowledgement and status frames by the global 8,192 cap still let a malformed receipt claim an unobserved frame within that cap. Review found `ack=8191` passed with 302 captured inputs. | review finding (fixed) | `validate_held_input` bounds `ack` by the receiving peer's captured history and each status slot by that slot's history; fixture controls setting a short receiver or slot reject the same packet. |
| 6 | The initial long-room validator accepted missing post-256 checkpoints, rejected a valid sparse-only stage (255→300), inflated the fixture at the 8,191 boundary, and widened non-wide validators whose producer still caps at 256. | review finding (fixed) | Sparse cadence is required, stage sampling uses available producer checkpoints, fixture history caps at 8,192 and switches to dense sampling at 256, and wide callers pass `MAX_OBSERVED_FRAMES` while non-wide defaults stay 256; long-fixture controls cover each case. |
| 7 | A fresh adversarial pass found earlier stage packets and histories could still be validated against the final history instead of that stage's captured history, and ack/status bounds collapsed all peer histories into one global maximum. | review finding (fixed) | Wide and turn stages require every phase history to be a prefix of the final history beyond its confirmed frontier; direct packets bind to phase histories and acknowledgements/statuses use per-slot histories. Suspension direct packets use phase histories; its asynchronous relay packets bind their start to the phase history and other fields to per-slot histories. |
| 8 | Dense canonical checkpoints through frame 255 and the previous confirmed boundary were not required, negative/null snapshot keys could inflate comparisons, and a pending rollback could suppress checkpoints without a receipt horizon. | review finding (fixed) | The bridge publishes `snapshot_ceiling` from the same helper that gates stored snapshots; the shared validator requires every producer-retained dense/sparse key through that ceiling, rejects non-canonical or diverged keys, and the fixture matches producer retention. |
| 9 | Turn and suspension validators widened to long histories still demanded unsaved dense frames in repair windows or four checkpoints in sparse post-fence stages, while omitting required sparse keys could pass. | review finding (fixed) | Both validators use the shared snapshot retention helper; repair windows select only producer-retained frames, suspension stages require `min(4, retained)` new checkpoints, and the suspension witness capacity matches the 8,192-frame observer. |
| 10 | Suspension relay packets could extend past the sender page's independently captured `during` history, so a later history could cover their tail. | review finding (fixed) | The suspension witness refreshes all pages' local input histories together after the per-page `during` samples settle, and the validator again requires every relay packet tail to match its phase history. |
| 11 | A failed TURN `watch-disabled` end sample publishes no safe snapshots (ceiling -1), long sparse repair windows can contain no retained frame, suspension sparse stages can carry inputs whose boundary checkpoint is unsaved, and stage histories could grow backwards between phases. | adversarial finding (fixed) | The snapshot validator accepts empty failed stages, repair windows require only retained frames, suspension post-fence coverage accepts any input used by a retained snapshot, and wide/turn/suspension phases require non-decreasing prefix histories. |
| 12 | The fixture's adjacent confirmation boundary (`before_confirmed = after_confirmed - 1`) emitted an after packet ending at the old frontier and failed its own freshness check. | adversarial finding (fixed) | The fixture advances the direct packet window across the previous frontier and both adjacent cases validate; failure recovery tests still reject stale windows. |
| 13 | Validation trusted `snapshot_ceiling`, so a playing receipt could claim a lower ceiling to omit checkpoints; phase packet samples could also precede the histories used to validate them; and TURN repair windows could select no retained checkpoint or start packets against stale histories. | review finding (fixed) | Receipts publish `pending_rollback_frame` with `frame` and `confirmed`; validators recompute the exact ceiling. Wide and suspension phase histories refresh together after sampling, TURN initial packets use the final history, and TURN requires the first retained checkpoint after the missing frame. |
| 14 | Suspension `_covers_snapshot` accepted packets when no post-fence checkpoint existed; a failed/corrupt peer also lost its confirmed snapshot coverage after termination. | review finding (fixed) | Suspension waits for the first retained post-fence checkpoint and rejects missing post-fence snapshots; the bridge keeps its last valid ceiling for terminated rooms, restoring corrupt-control coverage. |
| 15 | TURN start packets validated against the later history could pass acknowledgements the start sample never observed, while validating against the stale first sample could reject a packet that arrived after it. | review finding (fixed) | TURN refreshes before/after phase histories across all pages after sampling and validates start packets against the refreshed start histories and final packets against the refreshed final histories. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Retain wide-room input history to 8,192 frames and sparse checkpoints beyond frame 255; keep normal runs dense-only. | `scripts/reference/browser/online_bridge.gd` | `wide_capture` GDScript test; both-pin browser receipts. |
| 2 | Extend receipt validation to long histories, per-slot acknowledgements/status frames, stage captured histories, producer-retained dense/sparse checkpoints, and the effective snapshot ceiling; keep negative controls rejecting truncated stages, malformed keys, unobserved bounds and changed checkpoints. | `scripts/reference/online_example_probe.py`, `scripts/reference/test_online_example_probe.py` | `test_online_example_probe` 45 tests; both-pin `--online-wide-mesh` with 3,953 and 3,746 comparisons; replay of archived wide/suspension/turn receipts and controls. |
| 3 | Parameterize the wide-mesh fixture for long rooms with producer-density snapshots and prefix-length stage histories; record the long-history regression. | `scripts/reference/wide_mesh_fixture.py` | Long fixture yields 1,044 comparisons and rejects truncated/changed/malformed controls. |
| 4 | Document the long-room observation window and record the durable transport fact. | `docs/signalfish-fallback.md`, `../knowledge/transport-tooling.md` | `make lint-source`, `make lint-llm`, `make check-journeys`. |
| 5 | Align turn and suspension long-room witnesses and validators with producer retention and expose the pending-rollback ceiling. | `online_turn_mesh.py`, `online_mesh_suspension.py`, `online_mesh_suspension.cjs`, `online_bridge.gd`, `online_mesh_suspension.test.cjs` | Node suspension tests, archived receipts/controls replay, `make test-reference`, `make gate`. |

## Prune Ledger

- Retired: the assumption that the wide-mesh room always restores before frame 256.
- Fixed at source: observer caps, sparse checkpoints and validator bounds share one
  8,192-frame observation horizon; constants are pinned to the Python mirror.
- Verify on touch: `tests/unit/test_online_callbacks.gd::wide_capture`,
  `scripts/reference/test_online_example_probe.py` long-room test, both-pin
  `signalfish_webrtc_probe.py --online-wide-mesh`.

## Outcome

- State: findings-acted
- Follow-ups: #75/#38 keep the remaining live mixed-path cases; #9/#44 keep the
  wider release gates.
