# Retrospective: 2026-12-20 serialization utilities audit

## Work Under Review

- Scope: test-and-ledger audit of the pinned serialization utilities at
  revision `25e8020d1a5fd40c4f16b37f97b5ec5329a8566d` — `src/checksum.rs`
  (758 lines), `src/hash.rs` (663), `src/rle.rs` (1,964) and
  `src/rle/varint.rs` (266). Adds
  `test_peer_drop_barrier.gd::digest_derivation` (29 assertions per fresh
  shard), the ledger scopes `barrier-digest-derivation`,
  `state-checksum-surface` and `input-wire-compression`, the whole-file
  exclusion of `rle/varint.rs`, and the "Scoped serialization utilities
  audit" INVENTORY section. No production change.
- Trigger: the launch queue (#44) reports no ready release task (its
  remaining items need hosted browser rooms, physical Apple devices or
  native relay evidence), so the #13 audit series continued with the
  candidate the last retrospective named. Pending `fortress:src/**`
  decisions without a scope drop 26 → 22.
- Evidence base: focused runs at seed 1701 on 4.3 and 4.7.2 (two fresh
  processes per invocation), the full `test_peer_drop_barrier.gd` suite
  (24 cases, 275,228 assertions per shard pair) on both pins, three
  targeted mutants in `peer_drop_barrier.gd`, `make lint-source`,
  `make lint-gd`, `make lint-llm`, `make suite-inventory`, `inventory.py`
  (741 files/401 families) and `git diff --check`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The addon's coordinated-drop digest basis `0x14650fb0739d0383` differs from the pinned FNV-1a basis `0xcbf29ce484222325` (hash.rs 68) — the decimal basis missing its final digit. The digest is a 62-bit-masked variant with a never-zero remap whose zero marks the final-candidate prepare. | intentional divergence (recorded) | peer_drop_barrier.gd 70-72, 1199-1205; ledger scope `barrier-digest-derivation`; receivers re-derive targets/eras/roster/coordinator (793-824), so the digests never cross to upstream peers and the fixed basis carries no compatibility weight. |
| 2 | The pinned `hash.rs`/`checksum.rs` semantics survive in the port at game-owned seams, not in the addon: the sample hasher pinned against Rust known-answer vectors (test_integer_encoding.gd::checksum), true FNV-1a 64 in the oracle games (reference_game.gd 92-97), MD5 and FNV-32 lanes in the examples. The 16-byte checksum domain is preserved with the recipe delegated to the game. | fact | Ledger scope `state-checksum-surface`; peer_session.gd 332-343, snapshot_history.gd 109-121, peer_checksums.gd 29-75, input_endpoint.gd 640-651. |
| 3 | Fletcher-16 has no GDScript implementation anywhere in the port, and nothing dispatches on the negotiated `checksum_algorithm` value (protocol_types.gd 48). | fact (excluded surface) | Repo-wide grep; ledger scope `state-checksum-surface` records it outside the advertised surface. |
| 4 | The GDScript fixed-roster wire has no RLE/varint codec by design, and the absence is already pinned: a zero-run header byte is retained literally and an RLE-shaped body is refused (test_input_endpoint.gd::input_send_retransmission 1775-1826). | fact (excluded) | Ledger scope `input-wire-compression` with the existing case as its port binding. |
| 5 | The prior session logs recorded the next candidate as `src/checksum.rs` + `src/hash.rs`, `src/rle.rs`; the actual audit also had to disposition `src/rle/varint.rs` (266 lines, codec-only varint) or it would have stayed pending without a scope forever. Whole-file exclusion follows the loom-tests precedent. | technique | Whole-file `not-applicable` decisions exist for `loom-tests/*` and `src/test_config.rs`. |
| 6 | CodeRabbit (head `94be2ee7`, CHANGES_REQUESTED, one minor): the audit overstated the non-zero digest coverage — no test input digests to zero, so removing the zero-to-one remap would pass every assertion. The reviewer's add-a-zero-vector remedy is infeasible (digest zero requires the pre-last running state to equal the next byte, so no known answer is constructible), so the recorded remedy is the narrowing: the ledger and INVENTORY now state the case pins the listed vectors' non-zero in-domain results and that the remap itself has no direct test. | tracker defect (fixed) | `parity-ledger.json` barrier scope; INVENTORY digest-derivation paragraph; preimage argument: P is odd, so `(s ^ b) * P ≡ 0 (mod 2^62)` forces `s = b`. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add the digest-derivation case: nine known-answer `_digest` vectors with a non-zero/62-bit bound loop, empty-at-basis, the single-byte formula, byte-order sensitivity, repeat determinism, four target-packing vectors and three roster vectors. | `tests/unit/test_peer_drop_barrier.gd` | 29 assertions per fresh shard, 0 failures, two fresh processes per invocation on 4.3 and 4.7.2 at seed 1701. |
| 2 | Record the three scopes and the varint exclusion in the ledger. | `docs/reference/parity-ledger.json` | `inventory.py` verified 741 files/401 families; `python3 -m json.tool`. |
| 3 | Document the audit with the pinned citation map and the divergence narrative. | `docs/reference/INVENTORY.md` "Scoped serialization utilities audit" | `make lint-source`; `git diff --check`. |
| 4 | Run three targeted mutants across `peer_drop_barrier.gd` (FNV-1 order, 63-bit mask, big-endian era packing). | `progress/session-797-serialization-utilities-audit/mutants.py`, receipts `mutants/*.json` | `TOTAL 3 KILLED / 0 OTHER`, each by a named assertion, restore byte-clean. |

## Prune Ledger

- Fixed at source: none; the audit found no reachable defect. The basis
  divergence (finding 1) is recorded, not rewritten — aligning it would be a
  production behavior change outside an audit slice.
- Added: one test case, three ledger scopes, one whole-file exclusion, one
  INVENTORY section, one mutant script with receipts and this retrospective.
- Considered but out of scope: pinning the game-side sample hasher again (it
  is already pinned by `test_integer_encoding.gd::checksum` against Rust
  vectors); re-pinning `digest_row` (already covered by `replay-container-bounds`
  golden evidence).
- Verify-on-touch: the focused case and full barrier suite on both pins, the
  three mutants, `make lint-source`, `make lint-gd`, `make lint-llm`,
  `make suite-inventory`, `inventory.py`, `make gate` and `git diff --check`.

## Coordinator notes

- The session ran as a coordinator: a fresh-context read-only source-audit
  subagent produced the region map, public contracts, inline-test inventory
  and port-mapping candidates for the four pinned files; the coordinator
  verified the load-bearing citations at the real pinned and port surfaces
  before writing the ledger scopes (peer_drop_barrier.gd 70-72 and 1150-1205;
  hash.rs 67-71 and 95-235; checksum.rs 140-266; the seam files
  peer_session.gd 332-343, snapshot_history.gd 109-121, peer_checksums.gd
  29-47, input_endpoint.gd 638-652; the recipe sites reference_game.gd 90-97,
  integration game.gd 55-66, offline simulation.gd 160-171;
  test_input_endpoint.gd 1770-1826; compression.rs 112-121).
- The known-answer vectors were computed with an independent Python model of
  the GDScript semantics (64-bit signed multiply wraparound, per-step mask,
  XOR-then-multiply, zero remap) before the case was written; the focused runs
  then confirmed the model on both engines.
- Selection evidence: main CI green on `2a0a2260` (Gate 50660483129), no open
  PRs, launch queue #44 with no ready task, release milestone items blocked
  on hosted/physical evidence (spot-checked #612, #75, #444, #451), so the
  queue fallback (continue the #13 audit series) applied with the named next
  candidate.

## Review

- Adversarial round 1 (head `94be2ee7`, fresh context): **0 blockers, 3
  advisories** — the known-answer vectors, ledger mechanics, editor runs and
  the divergence rationale verified independently (Python model, sha256sum,
  marker re-derivation, fresh 4.3/4.7.2 runs): A1 the never-zero comment
  cited at 70 instead of 69; A2 the re-derivation citation `793-824`
  under-covered identity/target/eras/roster/gate; A3 an adjacent verbatim
  re-assertion. All three fixed in `7e2c04e6`.
- CodeRabbit review of `94be2ee7` (CHANGES_REQUESTED, one minor inline): the
  audit overstated the non-zero digest domain — no test input digests to
  zero, so removing the zero-to-one remap would pass every assertion. The
  add-a-zero-vector remedy is infeasible (P is odd, so `(s ^ b) * P ≡ 0
  (mod 2^62)` forces the pre-last running state to equal that byte; no
  constructible known answer exists), so the reviewer's narrowing remedy was
  applied: the ledger and INVENTORY now state the case pins the listed
  vectors' non-zero in-domain results and that the remap itself has no
  direct test (finding 6). Fixed in the final commit of this series.
- Fix-round verification: focused case re-run on both pins (29 assertions per
  shard, 0 failures), mutants re-run `TOTAL 3 KILLED / 0 OTHER`,
  `inventory.py` verified 741 files/401 families.
- Post-fix re-review (fresh context, one round) of `94be2ee7..7e2c04e6`:
  **0 blockers, 0 advisories**. All fixes verified against the real files;
  the committed head verified in isolation. One below-advisory boundary nit
  (the eras range 798-810 includes one adjacent comment line) recorded in
  the session log, not acted on.
- External review: OpenAI review reported 0 findings on `94be2ee7` and on the
  `7e2c04e6` dispatch (run 50666247395).
- Feedback scan: completed at the final head before merge; the CodeRabbit
  inline thread is answered with the narrowing fix.

## Outcome

- State: findings-acted (one adversarial round plus the bot review; every
  finding fixed in one round; post-fix re-review clean; no production defect
  found and no production file changed).
- Focused result: `digest_derivation` passes 29 assertions per fresh shard
  with 0 failures in two fresh processes per invocation on Godot 4.3 and
  4.7.2 at seed 1701.
- Full-suite result: `test_peer_drop_barrier.gd` 24 cases, 275,228 assertions
  per shard pair, 0 failures on both pins.
- Mutation result: three targeted `peer_drop_barrier.gd` mutants fail named
  assertions (`TOTAL 3 KILLED / 0 OTHER`, restore byte-clean).
- Limits: the four pinned serialization files and their port mappings only.
  The never-zero remap stays unpinned (no constructible known answer); the
  remaining `fortress:src/**` audit decisions without a scope — 22 at this
  head — stay under #13. The barrier digest basis divergence is recorded,
  not rewritten; aligning it is a production decision outside this slice.
- Retro: findings-acted.
