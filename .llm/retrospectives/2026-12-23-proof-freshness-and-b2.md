# Retrospective: 2026-12-23 direct quality-proof freshness and remaining runtime audit

## Work Under Review

- Scope: anchor restored-channel quality-proof freshness at the last drained
  direct poll before a reply (#38), add the delayed-poll regression case, and record 10 remaining
  non-hot-join B2 audit scopes across metrics, telemetry, socket infrastructure,
  prelude, Kani proof vector, historical serialization fixtures, session trait
  and sync primitives (#13); reconcile #44.
- Trigger: Nightly failure incident plus large documentation/ledger change.
- Delivery: PR #801 on branch `session-801-proof-freshness`; commits include
  the fallback freshness fix and regression test and the B2 audit ledger and
  inventory.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | A restored direct channel's quality-proof freshness was anchored at the poll that processed the reply (`confirmed_at = now_us`), so a delayed frame extended a stale proof by the poll delay past the reply-receipt window. | production bug (fixed) | Nightly 51237078849 mixed 4.3 suspension record: last qualifying direct reply `at_us=35,922,589`, promotion `37,277,500` (1.354911 s > 1.2 s); next reply `e126` at `37,286,895` after promotion. Red against pre-session code: `quality_proof_age` delayed-poll mode promoted (`relay_peers=[]`) when it had to remain `[uuid]`. |
| 2 | A dispatch-only anchor (`confirmed_at = sent_at`) fixed the stale delay but rejected an oracle-accepted reply; the verifier allows reply age from dispatch < W and promotion age from reply receipt < W independently, while dispatch anchoring required their sum < W. | design correction (fixed) | Adversarial finding 1 quoted `online_mesh_suspension.py:49-50` and `test_online_example_probe.py:273`; dispatch-anchor run failed `quality_proof_age::within_window` (expected `[]`, actual `[uuid]`). Final anchor is `max(last drained direct poll, sent_at)` using `receive_drained()`. |
| 3 | Godot multiplayer transports expose no per-packet receive timestamp, so a conservative drained-poll lower bound can still reject an oracle-accepted proof that lands near window end across a long poll gap. | accepted liveness limit (documented) | Re-review finding 1: `signalfish_fallback.gd:552` uses the lower bound, and the verifier's independent limits (`online_mesh_suspension.py:49-50`) can accept a reply whose receipt occurred later inside that gap. The fallback guide and transport knowledge record the one-poll conservatism; no per-packet timestamp exists in `MultiplayerPeer`/`WebRTCDataChannel`. |
| 4 | The first regression test bypassed `poll()` and private-injected probe/reply state, and later did not cover capped polls or expired probes. | test quality (fixed) | Adversarial findings 2; `quality_proof_age` now drives `fallback.poll()` with `probe_silent_channels=true` over a scripted direct transport in four modes (`within_window`, `delayed_poll`, `backed_up`, `expired_probe`), 96 assertions per fresh run on both pins; real Direct test pins capped versus drained polls and invalid-poll reset. |
| 5 | The first draft's docs/knowledge said freshness started at dispatch and INVENTORY said no production behavior changed in an audit slice; the CHANGELOG omitted the `sent_at` floor. | documentation (fixed) | Adversarial finding 3 and re-review finding 3; fallback guide, CHANGELOG, transport knowledge and INVENTORY scope wording now match `max(observed_clear_us, sent_at)`. |
| 6 | The remaining 10 non-hot-join `fortress:src` families contain no unported addon behavior beyond already-scoped behavior; all are either Rust runtime/test infrastructure or represented by an existing intentional divergence. | audit | `docs/reference/parity-ledger.json` 10 scopes, `inventory.py` 741 files/401 families, ledger validation 0 errors/120 scopes; pending `fortress:src` without scopes 11 -> 1 (`sessions/hot_join.rs`, #50). |
| 7 | `docs/reference/parity-ledger.json` edits widen changed-suite selection to every unit suite (`unknown_input`), which makes local `make gate` cover all 150 suites rather than a narrow subset. | tooling fact | `make test-changed`/`make gate` JSON: `"reason":"unknown_input","selected_count":150`; 4.7.2 all 150 suites passed. Focused 4.3 run of 15 mapped suites also passed. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Anchor proof freshness at the later of probe dispatch and the last direct poll that drained the socket before the reply; record initial pre-fix red, dispatch-anchor red, then final green. | `addons/fortress_rollback/transport/signalfish_fallback.gd`, `addons/fortress_rollback/transport/signalfish_webrtc.gd`, `docs/signalfish-fallback.md`, `CHANGELOG.md`, `.llm/knowledge/transport-tooling.md` | `quality_proof_age` red old (promoted at 330) and red dispatch (rejected at 250), green 96 assertions x2 runs both pins; fallback/WebRTC/mesh/recovery/pressure suites both pins; local suspension rooms both pins. |
| 2 | Add the delayed-poll freshness regression case through `poll()` with a scripted direct transport and register the suite case. | `tests/unit/test_signalfish_fallback_failure.gd`, `tests/unit/test_signalfish_webrtc.gd`, `scripts/reference/ownership_probes.py` | `suite-inventory` OK; `quality_proof_age` covers within-window promotion, delayed promotion rejection, backed-up poll guard and expired-probe rejection; real Direct test pins cap saturation versus drained and invalid-poll reset. |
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
