# Retrospective for source and lifecycle evidence

The session started at `19df2118`. Main's Gate and Devcontainer Verify runs
were successful, and GitHub listed zero open PRs. The work covered release
coverage, prediction reentry, spectator host loss and one SDK drift observation.

| Finding | Evidence | Action |
| --- | --- | --- |
| A passing filtered run could certify an entire native suite. | The new regression failed with `True != False`. Real ownership-only receipts on both Godot pins verified the exact case and failed the suite claim after the repair. | Use the same engine's independent case listing. Require every suite case in the cited receipt. Bind checkout identity before opening pins and use one manifest snapshot for validation and receipt digests. |
| An empty set of supported claims could yield a release success. | A completed two-family audit with both families excluded and no test evidence reproduced `True is not false`. | Require explicit release mode, a completed audit and at least one supported claim backed by execution. |
| The malformed queue floor control depended on corpus order. | The launcher used the last case by position. | Select the capacity-seven reclaim-delay case by name. Both editor runs compared 712 cases and rejected six malformed controls per runtime. |
| The browser ownership probe maintains a separate case inventory. | `make test-reference` reported `prediction_reentry` absent from the probe's expected set. | Add the case to the native and Web ownership inventory alongside the queue test. |
| A whole-turn log hid the internal phase of a spectator disconnect. | Fresh review found that reading Rust events only after advance would accept a disconnect moved from poll into advance. The initial trace also combined pre-advance counters with post-advance state. | Keep poll and advance events separate and sample counters after the same operation. |
| An upstream commit can change the full repository without changing its published input. | The SDK's two verified source archives each contained 31 identical addon files. The comparator reported zero content changes and the real SDK probes passed on both pins. | Keep the current pin and preserve the two archive coordinates and exact manifest for rechecking the decision. |

The [infrastructure guide](../skills/testing/references/infrastructure.md)
now records the whole-suite negative control, named corpus mutations and
phase-specific observations. The coverage guide replaces the obsolete
inventory-only release command. The existing coverage and spectator launchers
continue to own their verification paths. The host-loss scenario and comparator
have separate files to keep lifecycle evidence out of the shared trace parser.

The focused verifier command
`PYTHONPATH=scripts/reference python3 -m unittest test_coverage test_inventory`
reported `Ran 45 tests` and `OK` after its review fixes.
The queue command
`python3 scripts/oracle/queue_launch.py --offline --godot "$editor" --output "$output"`
reported `712 cases, 8370 operations` and
`6 malformed controls per implementation` on both Godot pins.

[Issue #608](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/608)
tracks producing release bundles from actual launcher receipts. The broader
Fortress applicability audit and spectator release prerequisites stay open.

Outcome is `findings-acted`.
