# Retrospective: 2026-12-17 connect-status convergence and epoch rejection

## Work Under Review

- Scope: the pinned connect-status gossip merge and epoch behavior in
  `src/network/protocol/mod.rs` and `src/network/messages.rs` versus the local
  `FortressInputEndpoint` status surfaces. Adds
  `tests/unit/test_input_endpoint.gd::connect_status_convergence`, registers the
  case in the ownership inventory, adds the `connect-status-convergence` ledger
  scope, documents the pinned and local contracts in `docs/input-exchange.md`
  and `docs/reference/INVENTORY.md`, and records one transport knowledge row.
  This is a test-only audit with no production change.
- Trigger: the #13 B2 follow-up after #778 targeted the remaining connect-status
  merge and epoch surfaces named by the previous session.
- Evidence base: pinned `src/network/protocol/mod.rs` SHA-256
  `0e9f53032736ac9823f2ce22b59b3056ac8cc0f8667aef68c3f2cc3cd14d9e49`,
  26 production mutants in `progress/session-779-mutants.log`, focused runs at
  225 assertions per repeat on both pins, `make gate`, and both-pin coverage at
  seed 1701.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | Pinned `merge_peer_connect_status` is directionally asymmetric by connection state. Both connected slots take maximum `last_frame`; both disconnected take minimum (`min`) to converge the freeze frame downward; a local-connected view adopts a remote-disconnected freeze frame exactly (higher or lower); a local-disconnected view keeps its frame and stays disconnected against stale connected gossip; every disconnected path sets `disconnected = true`. `peer_connect_status_has_disconnect` (1418-1420) is monotone true once any cached slot disconnects and folds at 2858, 2908 and 2910. The cache starts connected at `Frame::NULL` (943-949) and `peer_connect_status` (1468-1473) returns it. | fact | Pinned `mod.rs` 2855-2911, 1412-1420, 1468-1473, 943-949, 1017; tests 5703, 5722, 5735, 5755, 5775 and 5789. |
| 2 | Pinned epoch is carried on the wire and ignored by the player-mesh merge: `ConnectionStatus` (messages.rs 13-59, `WIRE_LEN = 7`, default `{false, NULL, 0}`) documents the spectator session as its only consumer; `merge_peer_connect_status` never reads or copies epoch, so the cached epoch stays zero. The codec round-trip test `decode_message_roundtrips_every_body_variant` (codec.rs 2615-2709) carries `epoch: 513` and `7` fixtures (2635-2647) and asserts generic/manual round-trips at 2700-2708 (2705-2706). `hot-join` only: reactivation floor filtering at 2873-2880 is feature-gated and not part of the default contract. | fact | Pinned `messages.rs:13-59`; `codec.rs:660-668,2615-2709`; `mod.rs:2855-2911,2873-2880,3813-3826`; `Cargo.toml` features. |
| 3 | Pinned `on_input` (2929-3160) classifies its piggybacked ACK, rejects a wrong status count (2940-2949) and invalid start frame (2951-2959) before changing state, then merges gossip at 2970 before both decode-skip paths: gap-too-large (2979-2988) and the missing decode-reference branch (2999-3159). A later body decode failure (3023-3031) keeps merged gossip; `Event::Input` carries the sender's raw packet status snapshot (3121-3134, helper 2913-2927), not the merged cache. | fact | Pinned `mod.rs:2855-2911,2929-3160`; tests 6538, 6592, 6676, 6718 and 8771. |
| 4 | Local `_status_code` (402-410) rejects caller status vectors with `INVALID_ARGUMENT` for wrong list shape/length, non-`T.Status` entries, invalid nullable frames or epochs outside `0..65535`; after that check it scans slots in order and returns `UNSUPPORTED_KIND` on the first valid-shaped `disconnected = true` or nonzero-epoch slot. Per-slot range validation beats that slot's kind check, and an earlier slot's kind failure beats a later slot's range failure. `submit`/`submit_frames` require exact roster length (empty list rejected); `poll` validates only non-empty lists, accepts empty `[]` as its no-status default, and ignores valid connected statuses before `running` while still rejecting invalid non-empty lists before its handshake branch. | fact | `input_endpoint.gd:122-141,219-267,402-410,472-474`; `connect_status_convergence` invalid table, mixed-slot precedence and synchronizing fixtures. |
| 5 | Local implemented merge is connected maximum only (`_merge_statuses` 472-474 updates only `last_frame` via `maxi` in `connect_statuses` for submit/poll/duplicate/submit_frames and `peer_statuses` for received progress, duplicate, gap and missing-reference packets). Local `receive` decodes the whole packet first, so malformed wire shape/count/frame/start/ACK/players returns `INVALID_PACKET` before any status merge; a decoded INPUT with disconnected or nonzero epoch returns `UNSUPPORTED_KIND` atomically before handshake-state handling and before any slot merges. `_receive_frames:480` repeats the status gate after `receive:193` and after building an uncommitted plan at line 204; `CONFLICT` returns before merging at 488-489, capacity refusal discards planned gossip at 529-531, and sink refusal assigns planned state (including merged gossip) with `terminated = true` at 533-548 while publishing no ACK and emitting non-`inputs_received` planned events before `input_failed`. `_send_input` copies only `last_frame` from `connect_statuses`, so outgoing statuses always have `disconnected=false`, `epoch=0`. | fact | `input_endpoint.gd:84-102,162-216,443-562`; pinned `mod.rs:2855-2911,2929-3160`; `protocol_codec.gd:292-318`; `protocol_validation.gd:74-95`; ledger scope `connect-status-convergence`. |
| 6 | Reviewed divergence: pinned implements connected max, both-disconnected freeze min, first-disconnect freeze adoption, sticky non-resurrect disconnected state and merge-before-skip ordering; local implements only connected max on separate observable caches and rejects disconnect/nonzero-epoch statuses atomically with `UNSUPPORTED_KIND`. Local has no disconnected cache/flag/fold, no freeze adoption/min, no epoch ordering, and no feature-gated reactivation floor. The scope is `intentional-divergence`/`divergent`; disconnect convergence and epoch ordering remain roadmap work (#48, #50). | fact | `docs/input-exchange.md` connect-status subsection; `docs/reference/INVENTORY.md` scoped audit; `parity-ledger.json` scope. |
| 7 | Fresh-context adversarial review found six actionable audit defects: the distinct-object assertion was vacuous because `status()` deep-copies; the docs claimed all five status-validation call sites fail independent mutants and none is equivalent even though `receive:193` and `_receive_frames:480` were redundant on public paths; range-before-kind precedence was stated globally though `_status_code` stops at the first failing slot; `poll` pre-running status ignoring and empty-list acceptance were undocumented/untested; wire INPUT malformed fields cannot return `INVALID_ARGUMENT`; and the pinned codec round-trip citation pointed at fixtures rather than assertions. All six were fixed in one round: the case rose from 200 to 225 assertions, the isolated `receive` gate mutant was added and killed by synchronizing-state tests, the `_receive_frames:480` equivalence was recorded with the combined gate mutant, mixed-slot/empty-list/synchronizing boundaries were added, and claims/citations were corrected. | fix | First review findings 1-6; `progress/session-779-fix-spec.md`; `tests/unit/test_input_endpoint.gd`; `progress/session-779-mutants.log` (`TOTAL 26 SURVIVED/0`). |
| 8 | Fix-delta re-review verified all six findings resolved and approved the delta with one advisory lifecycle sink-refusal wording item: a lifecycle endpoint can retain `network_resumed` alongside `input_failed`, so "only `input_failed`" was too broad. The wording was narrowed before merge to non-`inputs_received` planned events preceding `input_failed`. | fix | Fix-delta re-review on `progress/review-779-fix.diff`; `docs/input-exchange.md`, `docs/reference/INVENTORY.md`, `parity-ledger.json`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add `connect_status_convergence`: default per-slot cache shape, observable cache independence, submit/submit_frames/poll maximum merge, stale-lower non-rewind, duplicate equal/conflict behavior, caller/view mutation isolation, multi-slot receive/gap/missing-reference merge, synchronizing poll/receive boundaries, explicit poll/submit/submit_frames empty-list boundaries, 15-entry invalid status table over three surfaces, same-slot and mixed-slot precedence rows, four-slot cache separation, five encoded wire rejections with epoch 513 wire bytes and valid follow-up. | `tests/unit/test_input_endpoint.gd` | 225 assertions per repeat, two fresh-process repeats per invocation, both pins at seed 1701. |
| 2 | Register the case in the ownership inventory expectation. | `scripts/reference/ownership_probes.py` | `make suite-inventory`; coverage recipe. |
| 3 | Record the reviewed intentional divergence with pinned markers, exact rationale and review evidence. | `docs/reference/parity-ledger.json` | `python3 scripts/reference/inventory.py`; both-pin coverage verification. |
| 4 | Document the pinned merge/epoch contract, per-slot precedence, poll boundaries, wire/caller error split, ordering differences and reviewed divergence. | `docs/input-exchange.md`, `docs/reference/INVENTORY.md` | `make lint-source`; `make gate`. |
| 5 | Record the connect-status audit technique and equivalence rule. | `.llm/knowledge/transport-tooling.md` | `make lint-llm`; `make test-llm`. |
| 6 | Address all six adversarial findings in one fix round and the re-review advisory wording item; update mutation run to 26 killed mutants. | `tests/unit/test_input_endpoint.gd`, docs, ledger, knowledge, `progress/session-779-mutants.*` | 225 assertions; `TOTAL 26 SURVIVED/0`; fix-delta re-review approved; `make gate`. |
| 7 | Record this retrospective. | `.llm/retrospectives/2026-12-17-connect-status-convergence.md` | `make lint-llm`; PR review. |

## Prune Ledger

- Fixed at source: connect-status gossip merge, epoch handling, status cache
  separation, per-slot validation precedence and `poll` status boundaries now
  have one scoped parity decision, one contract subsection and one assertion
  inventory instead of being covered incidentally by input admission and byte
  shape cases.
- Added: one test case, one ledger scope, one inventory section, one
  input-exchange subsection, one transport knowledge row, one mutation run and
  this retrospective.
- Considered but out of scope: any production change; implementing disconnected
  freeze-frame convergence or epoch ordering; feature-gated `hot-join`
  reactivation floors (#50); session-level `update_player_disconnects` fold
  (#48); malformed wire field status paths already covered by
  `input_ack_admission`/`input_batch_shape`.
- Verify-on-touch: focused `connect_status_convergence` plus mapped
  `input_ack_admission` on both pins, `make gate`, `make lint-source`,
  `python3 scripts/reference/inventory.py`, both-pin coverage and release-mode
  expected rejection.

## Review

- Fresh-context adversarial review on the first full diff found six actionable
  FIXABLE findings, recorded as finding 7; all were fixed in one round. The
  fix-delta re-review on `progress/review-779-fix.diff` verified all six
  resolved and approved the delta with one advisory lifecycle sink-refusal
  wording item, which was applied before merge. Per the one-fix-round rule no
  further reviewer round was run.
- OpenAI Review on final head `bc5e3a4f` posted one false-positive inline
  finding: it said `tests/unit/test_input_endpoint.gd` line 1943 exceeded the
  180-column cap. Line 1943 is 71 columns and the longest line in the file is
  178 columns at line 1702; `make lint-source` reported `768 files checked; 0
  violations (maximum 180)` and CI `Harness checks` passed. The thread was
  replied to with that evidence and resolved.
- CodeRabbit approved final head `bc5e3a4f` with no actionable comments. Cursor
  Bugbot was unavailable because its team on-demand usage is not enabled; that
  is unavailable external coverage under #307, not a clean review result. A
  complete paginated four-surface scan at `bc5e3a4f` found no unresolved thread
  and only two `.github` `app-id` deprecation annotations on `review / dispatch`.
- No production file changed and no production defect was found.

## Outcome

- State: findings-acted.
- Focused result: `connect_status_convergence` passes 225 assertions per repeat
  in two fresh processes, run twice per pin at seed 1701 on Godot 4.3 and 4.7.2;
  mapped `input_ack_admission` 236 assertions, full suite 15 cases pass.
- Mutation result: 26 targeted production mutants across `_status_code`
  branches/codes, the four independent call sites plus combined
  receive/_receive_frames gate, `_merge_statuses`, `_send_input`, configure
  defaults and receive snapshot-omit-merge paths all fail named assertions;
  `TOTAL 26 SURVIVED/0`. An isolated `_receive_frames:480` removal is equivalent
  on reachable paths because `receive:193` validates the same statuses first;
  the combined mutant covers the shared gate and the equivalence argument is
  recorded.
- Coverage at seed 1701 on clean head
  `bc5e3a4f87e42d26efd8dc11104b97896ceaade4`: both pins printed
  `coverage verified: 84/84 supported identities` (4.3 bundle SHA-256
  `192e583b596362d3a11109b2c404ecbba1b28cf11ea2dec0e4a8c6fb7bec30f1`;
  4.7.2 bundle SHA-256
  `98e4707707a8e8e6c995f5a36cfc2593e0e9cb095e9a565c8a3318836a59b973`).
  Each native receipt records `connect_status_convergence` at 225 assertions in
  both fresh-process repeats per pin; native P2P printed
  `6/6 cases in 2 fresh installations`; Python coverage printed `18/18 cases
  passed`; the spectator model verified; `coverage.py --release` exited 1 on
  both bundles with `incomplete semantic audit blocks release coverage
  certification` (expected). The supported identity total stays 84/84 because
  this scope is a reviewed intentional divergence.
- `make gate` exited 0 with 25 harness test files, 150 selected unit suites,
  source widths at 768 files/0 violations, formatting 313 files and both-engine
  compilation (`9 failed; 0 unexpected` per pin); inventory verification printed
  `Inventory verified: 741 files; 401 source families; revision
  25e8020d1a5fd40c4f16b37f97b5ec5329a8566d`.
- Delivery: PR #779 final grouped qualification and local sync are recorded in
  the machine-local session log and issue comments.
- Limits: the scope claims connect-status merge/epoch and local endpoint status
  validation behavior only. Disconnected freeze convergence, epoch ordering and
  feature-gated hot-join reactivation floors remain pending under #13/#48/#50.
