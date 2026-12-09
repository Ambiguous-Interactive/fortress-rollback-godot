# Retrospective: 2026-12-08 wide-mesh baseline acceptance

## Work Under Review

- Scope: PR #723 (`Check the wide-room baseline against cumulative relay`).
  Five files, +164/−1: a five-line baseline check in
  `scripts/reference/online_example_probe.py`, a 122-line synthetic receipt
  fixture, one regression test, the fallback guide's route-evidence paragraph,
  and one knowledge entry.
- Trigger: the launch queue head (#685) is blocked on a hosted x64 Nightly, so
  the session replayed the newest Nightly artifacts, which had never been
  analyzed.
- Evidence base: Nightly `47985619933` (checkout `6f977d55`) and `47978536570`
  artifacts replayed through the shipped verifier; 43 eight-seat receipts of the
  93-receipt archive replay (see Review correction for the full scope)
  receipts replayed under both rules; `make gate`, `make test-reference`,
  `make lint-source`, `make lint-llm`; PR-tier Gate and Qualification summary
  on the PR head.

## Findings

| # | Finding | Type | Evidence |
| --- | --- | --- | --- |
| 1 | The newest Nightly contains no new production defect. Its 4.3 healthy failure is the mechanism #719 fixed: all seven activations on slot 2 share one `direct_since_us` (`3,360,259`) while each peer's `last_direct_us` differs (`4.8`, `6.4`, `11.6`, `15.6`, `25.3` s). One stopped receive loop, not seven silent peers. The checkout predates #719. | fact | `git merge-base --is-ancestor a395e3c6 6f977d55` fails; the replay above. |
| 2 | Its 4.7.2 healthy room passed with **zero** relay activations on all eight pages and 403 canonical comparisons. That is the first clean eight-seat healthy receipt in the archive. | fact | `validate_wide_mesh` on `4.7.2-online-mesh-8-mixed-browser-healthy.log` from `47985619933`. |
| 3 | The receipt verifier accepted a room whose links fell back during warmup and restored before the baseline sample. `relay_peers` samples one instant; `relay_peers_seen` is cumulative, and only the restored sample compared against it. | technique | A four-seat fixture with `warmup_relay` returned `172` (accepted) before the change; `relay_peers_seen=[3] expected=[]` after. |
| 4 | The gap is long-standing, not a regression: the pre-#695 verifier also checked `relay_peers_seen` only on the restored stage. Blaming #695 would have sent the fix to the wrong commit. | fact | `git show 4b85bf88^:scripts/reference/online_example_probe.py` line ~1119 and the same accepted mutation. |
| 5 | A verifier change needs a whole-archive sweep, not one red case. Fifty archived rooms replayed under both rules kept **every** verdict; only the intended warmup shape changed. | technique | Old-vs-new verdict diff: `unchanged verdicts: 43, changed verdicts: 0` on receipts carrying a `passed` field. |
| 6 | The `before` sample is a pre-play sample in role rooms (`confirmed: -1` on every page), so "baseline" there means "before the injected fault", not "after gameplay settled". A rule that assumed otherwise rejected four legitimate role rooms. | fact | First broad fix rejected `4.3:chromium` with `before slot 4: relay_peers_seen=[] expected=[2]`; the role path derives `expected_relay` from the fault target and is not empty at the start stage. |
| 7 | A 120 KB browser receipt is the wrong unit for an acceptance test. Deriving the fields the validator reads from the same integer game keeps the regression small and lets a case state the route observation directly. | technique | `scripts/reference/wide_mesh_fixture.py`; clean room `172` comparisons, warmup room rejected. |

## Actions Taken

| # | Action | Where it landed | Verified by |
| --- | --- | --- | --- |
| 1 | Compare the baseline sample against the cumulative relay list. | `scripts/reference/online_example_probe.py` | Mutation returns `relay_peers_seen=[3] expected=[]`; clean room still `172`. |
| 2 | Add a synthetic wide-mesh receipt fixture. | `scripts/reference/wide_mesh_fixture.py` | `validate_wide_mesh(receipt(), 4, role='healthy') == 172`. |
| 3 | Pin the warmup-relay shape with a regression. | `scripts/reference/test_online_example_probe.py` | Test fails twice without the fix; suite passes 38/38 with it. |
| 4 | State the two route lists in the fallback guide. | `docs/signalfish-fallback.md` | `make lint-llm` |
| 5 | Record the acceptance rule and its evidence. | `.llm/knowledge/transport-tooling.md` | `make lint-llm` |
| 6 | Sweep every archived room for verdict changes. | session log | `unchanged verdicts: 43, changed verdicts: 0` |

## Prune Ledger

- Fixed at source: the verifier now reads the cumulative list where the
  contract always said it should, so the gap cannot recur in a new role path.
- Retired: the scratch probes that tested a receive-budget starvation theory.
  Both showed the peer's receipt clock still advanced, so the theory is
  disproved and left no code.
- Considered, kept: the existing `relay_peers` and `relay` carrier checks. They
  catch a live route change and a captured carrier; the cumulative list adds
  the only evidence of a transition that restored before the sample.
- Budget: knowledge stays at nine topic files; `transport-tooling.md` gained one
  row.
- Verify-on-touch: replayed the two newest Nightlies and the local archive
  under the new rule, then ran the full reference and gate suites.

## Outcome

- State: `findings-acted`
- The verifier change is merged and locally synchronized.
- Remaining: #685 keeps its acceptance. The next scheduled Nightly after
  `7abb2489` is the qualifier, and this change makes a warmup fallback in that
  run visible instead of silent.
- Next hypothesis if the healthy arm still fails: the direct adapter's receive
  budget was the recorded follow-up. A deterministic probe did not reproduce
  starvation within the budget (the queued sender's receipt kept advancing), so
  the next investigation should start from the receipt's own activation trace
  rather than that budget.

## Review correction (2026-12-09)

The fresh-context adversarial review found that the committed regression was
theater, and it was right.

`mesh_relay_peers` in `online_bridge.gd` is declared once, only ever inserted
into, and never cleared. `relay_peers_seen` is therefore monotonic. The first
fixture wrote the warmup history into `before` and left `after` empty, a receipt
the producer cannot emit. With a producer-faithful list, the restored-sample
check already rejects a healthy room:

```text
PRE-CHANGE validator on producer-faithful warmup room:
  wide mesh fallback changed an unaffected route: after slot 0: relay_peers_seen=[1, 2, 3] expected=[]
```

So the healthy case was never the gap. The non-redundant case is a role room:
its expected relay target is authorized at the restored sample, so a
target-only warmup history passes there and only the baseline comparison sees
it. Reproduced on an archived passing 4.3 chromium room: the pre-change
verifier accepted the mutated receipt (610 comparisons); the new one rejects it.

Corrected in the follow-up PR:

- The fixture now writes the cumulative list into both samples and names a
  distinct watcher and remote, so it cannot model self-relay.
- The regression is a table test over `wide_mesh_route_checks`: the restored
  sample accepts the target-only history while the baseline rejects it.
  Removing the baseline branch fails the test with
  `None != (['...'], [])`.
- The honest end-to-end test keeps the producer-faithful shape as a regression
  guard; it does not claim the fix is what catches it.
- The claims in the guide and knowledge note were narrowed to the role-room
  case, and the measured replay is 93 archived receipts (50 at four seats, 43 at
  eight seats) with 0 verdict changes.

Lesson: an acceptance test for an accumulating field must reproduce the
producer's accumulation. A fixture that resets a monotonic counter proves
nothing about the check under test.

## Remaining advisories (accepted, not fixed)

The same review raised two further risks. Both were reproduced in the source
below; neither is reachable in the archived evidence, and both are accepted as
advisories with a trigger to revisit them.

| # | Advisory | Evidence | Why it is advisory, not a blocker |
| --- | --- | --- | --- |
| 1 | The stricter baseline can reject a correct room that self-healed. `mesh_relay_peers` also records `plan_revision` activations, and `_sync_plan` moves every remote peer not already on relay to it on a lifetime revision change (`signalfish_fallback.gd:381`). A correct room that took a plan revision during warmup and restored to direct would carry that history into `before` and now fail the baseline check. The live list is empty by then, so the harness wait at `online_wide_mesh.cjs:156-158` does not catch it either. | Replay of 93 archived receipts (50 at four seats, 43 at eight seats) under both rules: 0 verdict changes, and **no room either rule accepts has a non-empty baseline list**. Four room logs that claim `passed: true` do carry one, and both rules already reject every one of them. The case is therefore never accepted, never reproduced. | The check is what the release evidence should assert: a supported room should not need a relay transition to stay healthy. If a real run trips it, the receipt names the phase, slot and peers, so the remediation is a recorded exclusion or a narrower rule, not a silent pass. |
| 2 | `mesh_relay_peers` is never reset per room. `_observe_connection` resets only `scheduling` (`online_bridge.gd:307`), so a page reused for a second room inherits the first room's relay history and the new rule would reject the correct second room. | `mesh_relay_peers` is declared once at `online_bridge.gd:262`, only inserted into at line 444, and published at line 657. No clear exists on this path. | The wide-mesh flow launches one room per browser page, so no archived flow reuses a page. The one-room-per-launch contract keeps it unreachable today. |

Both are filed as follow-ups with their evidence and revisit trigger:
[#727](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/727)
for the `plan_revision` decision and
[#728](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/728)
for the capture reset. Revisit them when a wide-mesh flow reuses a page across
rooms, or when a hosted run first reports a baseline relay history on a room the
operator believes was healthy. At that point the fix is to clear `mesh_relay_peers` in
`_observe_connection` beside `scheduling.reset()` and to decide whether
`plan_revision` belongs in the cumulative history at all.

The self-healing shape is stated in
[docs/signalfish-fallback.md](../../docs/signalfish-fallback.md) so an operator
reading a rejected baseline has the cause and the remedy.

### Integration coverage gap (advisory)

The table test proves the baseline branch catches the role-room history, but no
test proves the shipped validator passes the start stage to it. Mutating the
call site to `start=False` leaves the full probe suite green (39 tests). A
role-room receipt test would close this, but it needs the whole repair-evidence
block (relay carrier, correction, repair acceptance) that the four-seat fixture
does not model. Recorded here so the next change to the call site re-checks it
by mutation rather than trusting the suite.
