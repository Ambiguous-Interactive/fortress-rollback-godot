# Retrospective: 2026-12-20 replay container audit

## Work Under Review

- Scope: test-only audit of the pinned `src/replay.rs` replay container
  (1,567 lines: `Replay<I>` container, `ReplayDecodeConfig`, the
  `decode_replay` bounded reader, `validate`, `ReplayMetadata`,
  `ReplayRecorder`) at revision
  `25e8020d1a5fd40c4f16b37f97b5ec5329a8566d`, mapped to the port's fixed
  bounded FRRP container in `addons/fortress_rollback/core/replay.gd` and the
  session recorder. Adds `test_replay.gd::checksum_settlement_and_boundaries`
  (11 assertions per fresh shard), the ledger scope
  `replay-container-bounds`, one INVENTORY section, the ownership-inventory
  registration and this retrospective. No production change.
- Trigger: the #13 (B2) audit series continues after the launch queue (#44)
  reported no ready launch task; this slice covers the largest product-core
  file with no scoped parity decision after the `p2p_session.rs` regions were
  exhausted by sessions 791-793.
- Evidence base: focused runs at seed 1701 on 4.3 and 4.7.2 (two fresh
  processes per invocation), the full `test_replay.gd` suite (11 cases, 1,332
  assertions per fresh shard) on both pins, two scratch probes (16 real-match
  configurations across the record-side skip path), five targeted production
  mutants in `replay.gd`, `make lint-source`, `make lint-gd`, `make lint-llm`,
  `make suite-inventory`, `inventory.py` (741 files/401 families), `make gate`
  (150 suites) and `git diff --check`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The port replaces the generic serde replay container with a fixed bounded FRRP layout (magic, version 4/5/6, fixed header, bounded printable-ASCII metadata, per-row 16-byte input digests, per-frame flags/statuses, optional state checksums, v6 terminal evidence) and is deliberately stricter on three axes: a hard 256 MiB decode ceiling where upstream `ReplayDecodeConfig` defaults to no caller cap (`replay.rs:137,151`, gate 439-447); the 2-8 player domain where upstream only bounds above `u16::MAX` (313-327) and admits 0-player replays; and per-row input digests upstream lacks entirely. | intentional divergence (documented) | Pinned `src/replay.rs` at `25e8020d`, SHA-256 `6764540c…f73fa7`; `replay.gd` 31, 57-64, 140-231, 374-402; `docs/integration.md` recording guide. |
| 2 | The pinned decode discipline (policy byte gate first; every byte-carrying reservation bounded against unread bytes via `reserve_replay_vec` 414-433 with the 377-391 min-footprint constants, zero-sized elements exempt from that byte bound because they allocate no storage and bounded instead by `MAX_ZERO_SIZED_INPUTS` (146), a separate CPU-work limit whose header-level product check 459-466 rejects only counts above it; per-frame width and checksum-count equality 479-483, 527-532; closed option-tag domain 543-555; optional `skipped_frames` 562-566; trailing-byte refusal 574-579; post-decode `validate` 587-591 with shape invariants 652-680) survives in the port by different mechanisms: the declared-frame-count check before allocation (`replay.gd` 133-134, 172-175) inside the `valid_shape` ceilings (57-64), structural row layout, the flag/status/neutral-row refusals (156-157, 186-197), the skipped ceiling and skipped/flag agreement (213-214, `is_valid` 69-106), and validation folded into admission because the port stores one header copy. | fact | `rejects_malformed_files` pins the truncation sweep and per-field bombs; `protects_input_rows`/`incomplete_prefix_digests`/`status_integrity` pin the digest strengthening. |
| 3 | Upstream `set_checksum` replaces any in-range slot (794-803); the port narrows settlement to flag-0 slots only (`_fill_input_checksum` 473-479), matching the documented omit-rather-than-copy behavior after corrections. The no-overwrite guard, the free-slot fill and its one-slot scope were unpinned; now pinned. The inclusive caller-byte-limit, `MAX_FRAMES` and width-65536 boundaries were also unpinned; now pinned. | fixed at source (test gap) | `checksum_settlement_and_boundaries`; five mutants killed by named assertions. |
| 4 | The record-side skipped-frame branch (`session.gd` `_record_replay` defensive neutral row, 767-769) is unreachable through normal play: sixteen real-match probe configurations (capacity down to 2, prediction down to 0, lag bursts, input delay, sync-test) never fired it (skipped counter 0 everywhere) because the incremental recorder plus the reclaim-floor protection (`session.gd` 155, 187 passing `_floor()`) keep the recording window inside queue retention. Upstream's counterpart is reachable (`record_skipped_frame` 805-825 driven from `p2p_session.rs:12652-12709` over possibly-pruned confirmed inputs). Recorded as a cited-only defensive path. | technique | Probe receipts in the session record (probe/probe2/probe3/probe2b JSON). |
| 5 | Every recorded row carries a state checksum after any of the six `records_corrected_match` match shapes (probe: 60/60 filled in all six) — settlement reaches every row, so "checksums > frames/2" is a weak lower bound in practice. Not strengthened: the existing case's bound stays valid for its own configurations. | fact | Probe `probe2b.json`; `records_corrected_match` 200. |
| 6 | Exported replays embed `UPSTREAM_REVISION` `d124c89080004d96971a629bb0427056ee1805e3` (`replay.gd` 24, pinned by `records_metadata`) while the current reviewed pin is `25e8020d…` and `pins.json` records `advanced_from` `d124c890…`. Left unchanged: bumping it would rewrite the golden fixtures and replay provenance is reviewed at the revision whose semantics it names. | observation (out of scope) | `replay.gd` 24; `docs/reference/pins.json`; `NOTICE.md`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add the settlement/boundary case: occupied-slot no-overwrite on a real corrected match export, synthetic free-slot fill and one-slot scope, decoded settlement round-trip, inclusive caller byte limit, `MAX_FRAMES` and width-65536 config acceptance. | `tests/unit/test_replay.gd` | 11 assertions per fresh shard, 0 failures, two fresh processes per invocation on 4.3 and 4.7.2 at seed 1701. |
| 2 | Register the case in the ownership inventory. | `scripts/reference/ownership_probes.py` | `make suite-inventory`. |
| 3 | Record the pinned container contract, the port mapping and the divergence set in the ledger. | `docs/reference/parity-ledger.json` scope `replay-container-bounds` | `inventory.py` verified 741 files/401 families; `python3 -m json.tool`. |
| 4 | Document the audit with the pinned citation map and the divergence/strengthening narrative. | `docs/reference/INVENTORY.md` "Scoped replay container audit" | `make lint-source`; `make lint-gd`; `git diff --check`. |
| 5 | Run five targeted production mutants across `replay.gd` (guard removal, flag omission, exclusive decode limit, exclusive frame ceiling, exclusive width ceiling). | `progress/session-794-replay-container-bounds/mutants.py`, receipts `mutants/*.json` | `TOTAL 5 KILLED / 0 OTHER`, each by its named assertion, restore byte-clean. |

## Prune Ledger

- Fixed at source: none in production code; the audit found no reachable
  defect. One test gap (the settlement guard and inclusive boundaries) was
  closed; the record-side skip branch was measured instead of asserted.
- Added: one test case, one ledger scope, one INVENTORY section, one
  ownership-inventory row, one mutant script with receipts and this
  retrospective.
- Considered but out of scope: bumping `UPSTREAM_REVISION` in exported replays
  (finding 6; would rewrite goldens — recorded for the tracker); the absolute
  `MAX_BYTES+1` decode probe (impractical 256 MiB input; the ceiling is
  enforced by `mini(max_bytes, MAX_BYTES)` and pinned via the caller limit);
  `ReplaySession` (upstream `src/sessions/replay_session.rs` remains a
  separate pending file for a later audit slice).
- Verify-on-touch: the focused case and full replay suite on both pins, the
  five mutants, `make lint-source`, `make lint-gd`, `make lint-llm`,
  `make suite-inventory`, `inventory.py`, `make gate` and `git diff --check`.

## Coordinator notes

- The session ran as a coordinator: a fresh-context read-only source-audit
  subagent produced the region map, decode-admission contract, inline-test
  inventory and port-mapping candidates for `src/replay.rs`; the coordinator
  verified the load-bearing citations at the real port and pinned surfaces,
  measured the record-side skip path with scratch probes instead of trusting
  the outline's "reachable" claim, and wrote the focused case from the
  corrected findings.
- Selection evidence: main CI green on `4670b620` (Gate 50586071731,
  Devcontainer Verify 50586071724), no open PRs, launch queue #44 with no
  ready task and the release milestone's remaining items blocked on hosted
  browsers, physical Apple devices or native relay evidence (#457 Safari
  rooms, #612 browser ICE, #75 live mixed path re-verified open this
  session), so the queue fallback (continue the #13 audit series) applied.

## Review

- Fresh-context adversarial review of the pushed diff (head `fd9be0c3`):
  **one blocker and three advisories, all applied in one fix round**. It
  independently re-ran the focused case on both pins (2 shards x 11
  assertions, 0 failures per pin), spot-checked three mutants on 4.3 (each
  killed by exactly its named assertion, restore byte-clean), `inventory.py`,
  the ledger mechanics (status pairing, markers, hashes, all 10 port test
  IDs against the real `cases()` lists), the registration consistency,
  `lint-source`/`lint-llm` and the link/anchor resolution.
  - Blocker: six stale port-test line citations in the ledger rationale
    (pre-commit numbering, shifted +3 by this PR's own insertion);
    corrected to the head-tree numbers (sweep 287-289, bombs 299-326,
    MAX_FRAMES bomb 312, trailing 337-339, caller limit 340, golden 270 and
    313-314, bounds 418-427).
  - Advisory A1: upstream inline-test count 33 → 35 (re-counted `#[test]`).
  - Advisory A2: the omit-rather-than-copy settlement sentence lives under
    `docs/integration.md#replay-file-format` (line 620), not the terminal
    capture section; anchor corrected.
  - Advisory A3: the explicit "replay files are not interchangeable"
    sentence lives under `docs/integration.md#coming-from-rust` (line 716);
    citation strengthened to that anchor.
- External reviews at the pre-fix head `fd9be0c3`: the OpenAI review reported
  0 findings (twice); Cursor Bugbot is billing-blocked ("needs on-demand
  usage enabled") and recorded as unavailable coverage for this head;
  CodeRabbit requested changes with one minor documentation finding. It was
  verified against the pinned decoder and applied in the same fix round: the
  audit now states that zero-sized elements are exempt from
  `reserve_replay_vec`'s unread-byte bound because they allocate no storage,
  and that the header-level product check (459-466) rejects only counts above
  `MAX_ZERO_SIZED_INPUTS` (146), a separate CPU-work limit. The
  pre-push citation self-correction (`fd9be0c3`, Replay struct 103-120,
  ReplayMetadata 731-760) was caught by the coordinator before external
  review.
- Post-fix verification: `inventory.py` (741 files/401 families), ledger JSON
  parse and the stale-citation grep (0 remaining) re-run green after the fix;
  Gate runs 50590038411 (head `8b0289ea`) and 50590654254 (head `5a711346`)
  completed with every applicable check passing; the two `skipping` entries
  are the merge-group-only Qualification matrix and CodeRabbit, which did not
  re-run on `5a711346` after reviewing earlier heads — recorded as skipped
  coverage for that exact head with both of its findings already fixed and
  pushed, never as a clean result.
- Complete pre-merge feedback scan on head
  `5a7113465bbf77919cd2c9dedce68d0d42104ca7` (`pr_feedback.py`, coverage
  complete, pagination complete, head rechecked): 2 inline comments, both
  dispositioned — the zero-sized exception (fixed in `8b0289ea`, GraphQL
  thread resolved) and the ledger anchor residue (fixed in `5a711346`,
  found independently by the OpenAI review at 06:15 and CodeRabbit's pass on
  `8b0289ea`); 0 check-run annotations; conversation comments are the
  Bugbot billing notice (twice) and the CodeRabbit summary. The final OpenAI
  review on the scanned head reported 0 findings (06:22). The stale
  CodeRabbit `CHANGES_REQUESTED` covers findings fixed in `8b0289ea` and
  `5a711346`; the review of record is the adversarial review plus this scan.
- Review coverage note: no external automatic review is claimed as clean; the
  review of record is the fresh-context adversarial review plus the complete
  post-green feedback scan. Bugbot's unavailability is recorded, not counted
  as a clean result.

## Outcome

- State: findings-acted (one adversarial blocker and three advisories, one
  CodeRabbit minor and one OpenAI/CodeRabbit anchor residue — all fixed
  across `fd9be0c3`, `8b0289ea` and `5a711346`; no production defect found
  and no production file changed).
- Focused result: `checksum_settlement_and_boundaries` passes 11 assertions
  per fresh shard with 0 failures in two fresh processes per invocation on
  Godot 4.3 and 4.7.2 at seed 1701.
- Full-suite result: `test_replay.gd` 11 cases, 1,332 assertions per fresh
  shard, 0 failures on both pins.
- Mutation result: five targeted `replay.gd` mutants fail named assertions
  (`TOTAL 5 KILLED / 0 OTHER`, restore digest-verified).
- Limits: the pinned replay container and its port divergence only.
  `src/sessions/replay_session.rs` remains a separate pending file; the
  record-side skipped branch stays a cited-only defensive path; the exported
  `UPSTREAM_REVISION` observation is recorded for the tracker.
- Retro: findings-acted.
