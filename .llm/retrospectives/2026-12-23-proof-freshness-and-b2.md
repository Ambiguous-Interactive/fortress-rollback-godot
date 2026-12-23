# Retrospective: 2026-12-23 direct quality-proof freshness and remaining runtime audit

## Work Under Review

- Scope: anchor restored-channel quality-proof freshness at probe dispatch
  (#38), add the delayed-poll regression case, and record 10 remaining
  non-hot-join B2 audit scopes across metrics, telemetry, socket infrastructure,
  prelude, Kani proof vector, historical serialization fixtures, session trait
  and sync primitives (#13); reconcile #44.
- Trigger: Nightly failure incident plus large documentation/ledger change.
- Delivery: branch `session-801-proof-freshness`, commits `a187bc72` (fallback
  freshness fix and regression test) and `7cf7dc97` (B2 audit ledger and
  inventory), pending PR.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | A restored direct channel's quality-proof freshness was anchored at the poll that processed the reply (`confirmed_at = now_us`), so a delayed frame extended a stale proof by the poll delay. | production bug (fixed) | Nightly 51237078849 mixed 4.3 suspension record: last qualifying direct reply `at_us=35,922,589`, promotion `37,277,500` (1.354911 s > 1.2 s); next reply `e126` at `37,286,895` after promotion. Red `quality_proof_age`: `confirmed_at actual=90 expected=0`, `relay_peers actual=[] expected=[uuid]`. |
| 2 | Anchoring `confirmed_at` at `silent.sent_at` restores the contract that the round trip is fresh only for one `direct_silence_us` window from dispatch, and keeps the delayed-poll case pinned without a test-only seam. | fix | `addons/fortress_rollback/transport/signalfish_fallback.gd:541-548`; `quality_proof_age` green 12 assertions per fresh run on both pins, full fallback suite green both pins; local 4.3/4.7.2 mixed suspension rooms green. |
| 3 | The remaining 10 non-hot-join `fortress:src` families contain no unported addon behavior beyond already-scoped behavior; all are either Rust runtime/test infrastructure or represented by an existing intentional divergence. | audit | `docs/reference/parity-ledger.json` 10 scopes, `inventory.py` 741 files/401 families, ledger validation 0 errors/120 scopes; pending `fortress:src` without scopes 11 -> 1 (`sessions/hot_join.rs`, #50). |
| 4 | `docs/reference/parity-ledger.json` edits widen changed-suite selection to every unit suite (`unknown_input`), which makes local `make gate` cover all 150 suites rather than a narrow subset. | tooling fact | `make test-changed`/`make gate` JSON: `"reason":"unknown_input","selected_count":150`; 4.7.2 all 150 suites passed. Focused 4.3 run of 15 mapped suites also passed. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Anchor proof freshness at probe dispatch and explain the rule in the fallback guide, CHANGELOG and transport knowledge row. | `addons/fortress_rollback/transport/signalfish_fallback.gd`, `docs/signalfish-fallback.md`, `CHANGELOG.md`, `.llm/knowledge/transport-tooling.md` | Red/green `quality_proof_age` both pins; `make gate`; local suspension rooms both pins. |
| 2 | Add the delayed-poll freshness regression case and register the suite case. | `tests/unit/test_signalfish_fallback_failure.gd`, `scripts/reference/ownership_probes.py` | `suite-inventory` OK; `quality_proof_age` 12 assertions x2 runs both pins; full fallback failure suite both pins. |
| 3 | Record 10 reviewed scopes and document the remaining infrastructure audit. | `docs/reference/parity-ledger.json`, `docs/reference/INVENTORY.md#scoped-test-and-runtime-infrastructure-audit` | `inventory.py` verified 741 files/401 families; `inventory.validate` 0 errors, 120 scopes; `make test-reference` 57/57; `make test-oracle` 29/29. |

## Prune Ledger

- Updated on touch: `.llm/knowledge/transport-tooling.md` adds the proof
  freshness anchor fact and Nightly evidence; the existing direct-quality-proof
  rows remain accurate.
- Considered but left: no new skill is needed; the fallback guide and knowledge
  row own the procedure/fact.
- Verify-on-touch: `make gate`, `make test-reference`, `make test-oracle`,
  focused suspension rooms on both pins.

## Outcome

- State: findings-acted
- Follow-ups: `fortress:src/sessions/hot_join.rs` stays pending with #50;
  #13 remains open for non-runtime pending families tracked by its issue;
  #38/#39/#44 receive the accepted slice evidence after merge.
