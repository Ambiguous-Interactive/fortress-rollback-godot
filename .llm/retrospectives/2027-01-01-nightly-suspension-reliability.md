# Retrospective: 2027-01-01 nightly suspension reliability

## Work Under Review

- Scope: anchor restored WebRTC direct quality-proof freshness at probe
  dispatch in `signalfish_fallback.gd`; remove the superseded
  `_observed_clear_us`/`receive_drained` machinery from the fallback and
  WebRTC transports; add dispatch freshness and delayed-exposure regression
  controls; retry UDP STUN Binding readiness during Coturn startup and add a
  delayed-UDP control; update docs, knowledge and changelog.
- Trigger: red `Nightly Axes` on main `45b99a02`: run `52441415642` failed
  `Nightly SignalFish chromium-firefox WebRTC 4.3 mixed` with
  `original channel lacks a fresh direct quality round trip before first
  promotion`; run `52893547018` failed both 4.3 mixed jobs in
  `local_stun.verify_stun_binding` with `local listener did not answer a STUN
  Binding request`.
- Evidence base: downloaded artifacts
  `progress/session-823-nightly-mixed` and
  `progress/session-823-nightly-stun`; focused red/green unit controls;
  both-pin focused fallback/WebRTC suites; both-pin
  `--online-wide-mixed-browser --wide-mixed-suspension-only` witness;
  `make test-reference`, `make test-llm`, `make lint-source`,
  `make lint-gd`, `make check-journeys`, `make lint-llm`, `make gate`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | A received direct quality reply can remain hidden from GDScript polling across a later drained poll. The old anchor `max(observed_clear_us, sent_at)` then made a reply older than one silence window look fresh and promoted direct service. | production bug (fixed) | Artifact `4.3-online-mesh-4-mixed-browser-suspended.log`: last raw reply for slot 3->2 at `34,515,439 us`, promotion at `35,915,795 us` (1.400 s > 1.2 s), next reply only at `35,919,939 us`. `quality_proof_age` red on the old anchor: `dispatch_boundary` and `delayed_exposure` expected `[V]` actual `[]`. |
| 2 | Coturn accepts TCP before it answers UDP STUN Binding requests. `wait_ready` only proved TCP, so the fixture sent one UDP probe into an unbound port and timed out after 2 s. | test-fixture bug (fixed) | Artifact `stun.log` stopped before the SQLite/ready lines; local turnserver trials showed TCP ready at 6.6-10.0 ms and first UDP STUN reply at 16.5-22.9 ms. `test_stun_readiness_requires_a_udp_binding::delayed-udp` red with `ConnectionRefusedError`, then green with bounded retry. |
| 3 | The #801 dispatch-only rationale rejected a theoretical oracle-accepted round trip when RTT plus poll delay exceeded the window. The 2026-12-29 nightly showed the replacement drained-poll anchor could exceed the true receipt; dispatch anchoring is strict but safe, and a later probe supplies a fresh proof. | design correction | `.llm/knowledge/transport-tooling.md` updates the fact; `quality_proof_age` pins the fresh-dispatch boundary plus stale/expired rejection; both-pin suspension rooms restore after dispatch-safe probes. |
| 4 | `receive_drained()` was added only to support the unsafe anchor. After dispatch anchoring it has no production caller or public documentation. | simplification (fixed) | Removed `_receive_drained`, its resets and `receive_drained()`; focused WebRTC suite passes with its stale assertions removed. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Anchor direct proof freshness at `silent.sent_at` and delete the received-drained tracking/query. | `addons/fortress_rollback/transport/signalfish_fallback.gd`, `addons/fortress_rollback/transport/signalfish_webrtc.gd` | `quality_proof_age` green twice; 65 focused fallback/WebRTC cases passed twice per pin on 4.3 and 4.7.2; `make gate`. |
| 2 | Pin dispatch freshness boundary, hidden-receipt delayed-exposure rejection, expired-probe rejection and proof refresh across a realistic readiness grace through the real fallback poll. | `tests/unit/test_signalfish_fallback_failure.gd`, `tests/unit/test_signalfish_webrtc.gd` | Red on old anchor at `dispatch_boundary` and `delayed_exposure`; green 126 assertions per repeat on both pins. |
| 3 | Resend the STUN Binding request until the two-second deadline, retrying startup OSErrors while keeping the existing mapped-address validation. | `scripts/reference/browser/local_stun.py` | `test_stun_readiness_requires_a_udp_binding` passes tcp-only, empty/wrong mapping, valid, delayed-udp and silent-udp cases. |
| 4 | Add delayed-UDP and silent-UDP socket controls. | `scripts/reference/test_fetch.py` | Red with `ConnectionRefusedError` on the old single probe, green after retry; silent-udp covers the bounded timeout path. |
| 5 | Document dispatch freshness, UDP STUN readiness wait, changelog and knowledge rows. | `docs/signalfish-fallback.md`, `docs/signalfish-webrtc.md`, `CHANGELOG.md`, `.llm/knowledge/transport-tooling.md` | `make lint-source`, `make lint-llm`, `make check-journeys`. |

## Prune Ledger

- Retired: the `_observed_clear_us` anchor, `_receive_drained` field,
  `receive_drained()` query and invalid-poll reset; no production caller
  needs them.
- Fixed at source: both nightly failure classes have deterministic red/green
  controls through the real polling and socket seams.
- Kept for history: `.llm/retrospectives/2026-12-23-proof-freshness-and-b2.md`
  records the earlier decision that is superseded here; the current
  operational fact lives in `.llm/knowledge/transport-tooling.md`.
- Verify on touch: `quality_proof_age` focused red/green,
  `test_stun_readiness_requires_a_udp_binding`, focused fallback/WebRTC
  suites on both pins, both-pin suspension witness, `make gate`.

## Outcome

- State: findings-acted
- Follow-ups: #38/#75 maintain the remaining live mixed-path lifecycle cases;
  #44 tracks the release candidate. No weakened witness or acceptance check
  was used.
