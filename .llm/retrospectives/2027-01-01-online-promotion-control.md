# Retrospective: 2027-01-01 online promotion control

## Work Under Review

- Scope: document the lobby mesh promotion decision, add the example control, and
  route the browser promotion witness through the public lobby signal and button;
  harden eligibility and result fencing after adversarial review.
- Trigger: new capability in the online example (browser online room / onboarding
  ease) after the documented `FortressOnlineLobby.mesh_promotion_result` signal
  was found missing.
- Evidence base: `tests/unit/test_online_promotion.gd` red on base `4e8b009d`;
  both-pin focused and changed-suite runs; `make gate`; `make test-reference`;
  exported Chromium `--online-promotion` witness on both pins; adversarial
  review of `56aa990a` and fix review of `e6fe8386`.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The guide told integrations to listen to `FortressOnlineLobby.mesh_promotion_result`, but the lobby had no such signal or eligibility query and the example had no promotion control. | API/documentation gap (fixed) | Base red: `lobby.has_signal("mesh_promotion_result")` and `has_method("can_promote_to_mesh")` both false. |
| 2 | The browser witness connected to the SDK client's signal directly, so it could pass while the documented lobby contract and UI path were absent. | test gap (fixed) | `scripts/reference/browser/online_bridge.gd` now subscribes to the lobby signal and clicks the real **Request mesh** button; both-pin witness passes with 503 canonical comparisons per pin and 12 rejected controls. |
| 3 | `relay_required` is an unsupported-topology fallback, not a relay plan the pinned SDK can promote; enabling on it promised a request the SDK always refuses. | product logic bug (fixed) | Pinned SDK `promote_to_mesh` requires relay topology plus relay transport; `can_promote_to_mesh` now accepts only route `relay`. |
| 4 | Eligibility ignored whether `room_operation_ids` was negotiated, and result forwarding accepted unsolicited/malformed decisions. | contract bug (fixed) | `_promotion_negotiated` requires protocol v3 and the capability; pending fence accepts only RefCounted results while a request is pending. |
| 5 | Server refusal text was copied unbounded into a Label rebuilt every physics tick. | presentation hardening (fixed) | `_promotion_reason_text` bounds to 256 characters and escapes C0/C1 controls and U+2028/U+2029; controls cover explicit codepoints and status line counts. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Add the lobby signal, eligibility query, pending fence and active-room forwarding. | `examples/online/lobby.gd`, `examples/online/callbacks.gd` | 27 promotion-contract assertions per repetition on both pins. |
| 2 | Add the example control and bounded plain-text status messages. | `examples/online/online.gd` | 24 scene-control assertions per repetition on both pins; 503 browser comparisons per pin. |
| 3 | Drive the browser witness through the documented button and signal. | `scripts/reference/browser/online_bridge.gd` | Exported Chromium witness `{"passed": true, "engines": ["4.3", "4.7.2"], "runs": 2}`. |
| 4 | Record the documented-API/witness-seam lesson. | `../knowledge/harness-tooling.md` | `make lint-llm`; `make test-llm` via gate. |

## Prune Ledger

- Retired: the SDK-client-direct promotion subscription in the browser fixture and
  the stale `relay_required` eligibility expectation.
- Fixed at source: the example and documented lobby API now share one promotion
  contract with negotiated capability, pending and bounded-text rules.
- Verify on touch: `tests/unit/test_online_promotion.gd`, `make gate`,
  `signalfish_webrtc_probe.py --online-promotion --offline`.

## Outcome

- State: findings-acted
- Follow-ups: #38/#75 keep the remaining live browser lifecycle cases; #9 and #44
  keep the wider onboarding and release gates.
