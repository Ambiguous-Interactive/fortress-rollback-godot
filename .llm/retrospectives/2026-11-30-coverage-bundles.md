# Retrospective for coverage bundle production

The session started at `c3a0b0d9`. Main's Gate and Devcontainer Verify
succeeded. The open PR list was empty. Issue #608 needed a producer for
the verifier added by the previous session.

| Finding | Evidence | Action |
| --- | --- | --- |
| A green filtered receipt can be assembled by hand into a bundle for the whole suite. | The previous session's ownership-only receipt passed one case. Its manual producer still wrote a whole-suite bundle. | Assemble the receipts in a private directory and verify them before publishing. Both fresh runs and their emitted completion records must agree. |
| A pre-publication existence check leaves a race for an empty destination. | The regression reported `AssertionError: FileExistsError not raised` using plain rename. | Use Linux no-replace rename. The regression checks that the existing directory survives and the staged bundle remains available. |
| A reconstructed command can look like an executed command in a receipt index. | Fresh review found that native provenance omitted the second process, while Python and model commands carried the assembler's interpreter and input paths. | Preserve both native command sequences. Mark regenerated Python and model commands as reproductions. |

`PYTHONPATH=scripts/reference python3 -m unittest test_coverage_bundle`
reported `Ran 7 tests` and `OK` after the publication fix. Incremental
review accepted both fixes. The
[infrastructure guide](../skills/testing/references/infrastructure.md)
records the publication and command provenance contracts. The
[coverage guide](../../docs/reference/README.md#coverage-certification)
replaces the hand-built bundle instructions with the launcher and producer
commands. The full source audit remains in #13.

Outcome is `findings-acted`.
