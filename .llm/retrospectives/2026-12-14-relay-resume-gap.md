# Retrospective: 2026-12-14 relay-resume fallback

## Work Under Review

- Scope: issue #762 and the red Nightly mixed suspension room. The slice fixes
  the production fallback, adds deterministic cases, registers them in the
  ownership probe, and verifies the hosted Nightly. Files:
  `addons/fortress_rollback/transport/signalfish_fallback.gd`,
  `tests/unit/test_signalfish_fallback_failure.gd`,
  `scripts/reference/ownership_probes.py`, this artifact and one knowledge row.
- Trigger: Nightly 49205998414 and its rerun failed
  `Nightly SignalFish chromium-firefox WebRTC 4.7.2 mixed`; #762 recorded the
  local reproduction (three passes in ten pre-fix runs).
- Evidence base: local focused runs, `make gate`, the Firefox snapshot
  ownership part-3 probe, Nightly 49230443782 (full success), Nightly
  49234346970 (full success), and PR #764.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | A paused page's buffered direct receipts refresh its receive clock, so it sends the first post-resume originals direct; the other pages never see relay input and restore first. | fact | Instrumented pre-fix runs: pages 1-3 held the paused page in `relay_peers` for 86-98 publications with no relay row from it; ten pre-fix local runs gave three passes. |
| 2 | A local service gap is a suspension only when the previous poll observed the receive path; a blocked/unread gap must restart watches, not count as silence. | fact | `test_signalfish_fallback_recovery_gap` stays green; the first broad rule failed it and was replaced. |
| 3 | Holding the first post-resume output must keep queued originals in the coordinator queue. | harness | OpenAI and CodeRabbit both found the first version dropping pending output; `local_service_gap` now asserts one pending original and its next-window relay delivery. |
| 4 | A peer with no direct channel must enter relay immediately; a waiting set deadlocked across replans and never used the normal fallback. | fact | The first adversarial review reproduced both deadlocks; `_resume_waiting` was removed. |
| 5 | A held original must not restore direct before it leaves relay. | fact | The re-review reproduced a hidden channel reappearing and restoring direct with the original still pending; `_resume_carried` now blocks restoration until the coordinator queue drains. |
| 6 | The ownership probe's expected case list is part of the contract; adding unit cases without registering them fails the part-3 jobs. | harness | Nightly 49226094466 failed four ownership part-3 jobs; `d0d1e908` registered the cases and the local part-3 probes passed on both pins. |
| 7 | One silent-room local run reported a canonical snapshot mismatch after the fix; two immediate reruns and both hosted Nightlies passed. | risk | Local run 13 failed `suspended mesh canonical snapshots differ`; runs 14 and 15 passed. Recorded as a silent-room timing risk, not the open-channel target. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Measure the local service gap, hold the first post-resume output, poll direct once, then relay every peer. | `signalfish_fallback.gd` | `local_service_gap` red on the parent, green after; focused 4.7.2 and 4.3 rooms. |
| 2 | Keep blocked/unread gaps on the watch-restart path. | `signalfish_fallback.gd` | `test_signalfish_fallback_recovery_gap` green. |
| 3 | Apply the hold only while a direct destination remains; relay channel-0 peers immediately; treat direct-inactive polls as unobserved. | `signalfish_fallback.gd` | Adversarial probes: repeated windows, hidden channel, relay plan, direct-inactive first poll. |
| 4 | Block direct restoration until a carried original leaves relay. | `signalfish_fallback.gd` | Re-review probe: held original stays pending, no direct send. |
| 5 | Register the new cases in the ownership probe. | `ownership_probes.py` | Local 4.3 and 4.7.2 part-3 probes pass; hosted ownership part-3 jobs pass. |

## Prune Ledger

- Fixed at source: the resume hold no longer trusts buffered direct receipts,
  drops queued output, waits behind a missing channel, or survives a replan.
- Added: two deterministic cases, the ownership registry entries, this
  retrospective and one knowledge row. No new skill.
- Considered but out of scope: the silent-room canonical mismatch seen once in
  eleven local post-fix runs. Both hosted Nightlies and the two immediate
  reruns pass; #762 stays the open-channel target.
- Verify-on-touch: fallback suites, `make gate`, the ownership part-3 probe,
  and a Nightly dispatch.

## Review

- OpenAI found the dropped queued output on `b194a7af`; fixed in `c7b34798`
  and re-reviewed at zero findings.
- CodeRabbit found the same drop and the channel-0 skip; both fixed and the
  stale changes-request was dismissed with a rationale tied to the addressed
  heads.
- The fresh-context adversarial review found four edge cases; all four were
  fixed in `8bda1f67`. Its delta re-review found the carried-original restore
  race; fixed in `7f532c6d` and verified with its probe.
- Hosted: Nightly 49230443782 full success on `d0d1e908`; Nightly 49234346970
  full success on `8bda1f67`, including the previously red target job.

## Outcome

- State: findings-acted
- PR #764 carries the fix; #762 closes on merge and local `main` follows.
- The same-candidate browser matrix from #761 remains complete and independent.
