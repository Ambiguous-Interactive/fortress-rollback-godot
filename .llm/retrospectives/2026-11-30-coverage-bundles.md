# Retrospective for coverage and recovery evidence

The session started at `c3a0b0d9`. Main's Gate and Devcontainer Verify
succeeded. The open PR list was empty. Issue #608 needed a producer for
the verifier added by the previous session.

| Finding | Evidence | Action |
| --- | --- | --- |
| A green filtered receipt can be assembled by hand into a bundle for the whole suite. | The previous session's ownership-only receipt passed one case. Its manual producer still wrote a whole-suite bundle. | Assemble the receipts in a private directory and verify them before publishing. Both fresh runs and their emitted completion records must agree. |
| A pre-publication existence check leaves a race for an empty destination. | The regression reported `AssertionError: FileExistsError not raised` using plain rename. | Use Linux no-replace rename. The regression checks that the existing directory survives and the staged bundle remains available. |
| A reconstructed command can look like an executed command in a receipt index. | Fresh review found that native provenance omitted the second process, while Python and model commands carried the assembler's interpreter and input paths. | Preserve both native command sequences. Mark regenerated Python and model commands as reproductions. |
| Relay gameplay masks missing direct restoration. | The opt-out control reached frame 16 and confirmed through 15 on real relay, then failed the restoration deadline. | Correlate physical close, addressed relay delivery and unaffected direct traffic before matching original input through fresh reciprocal channels. |
| A new witness can pass while its receipt describes the old capability. | The completed `mixed-restore` receipt still disclaimed channel replacement. | Give the relay-only and replacement labels separate scope statements. Verify both statements in the emitted receipt. |
| An optional sampler can change a default timing measurement. | Review identified the branch added inside both timed frame loops. | Keep the original loops and use a separate memory entry point that calls the same workload. |
| A worktree edit invalidates an in-flight runner snapshot. | An overlapping retrospective edit produced `source_changed` instead of the expected malformed-version diagnostic during `make test-reference`. | Freeze the worktree for the entire verification wave, including documentation edits. |

`PYTHONPATH=scripts/reference python3 -m unittest test_coverage_bundle`
reported `Ran 7 tests` and `OK` after the publication fix. Incremental
review accepted both fixes. The
[infrastructure guide](../skills/testing/references/infrastructure.md)
records the publication and command provenance contracts. The
[coverage guide](../../docs/reference/README.md#coverage-certification)
replaces the hand-built bundle instructions with the launcher and producer
commands. The full source audit remains in #13.

The [browser integration guide](../skills/testing/references/browser-integration.md)
records the direct restoration evidence boundaries. [Issue #610](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/610)
tracks the archived upstream repeat-last property case. The three new P2P
profiles at windows 9, 64 and 127 retained all 97 previous schedules.

Outcome is `findings-acted`.
