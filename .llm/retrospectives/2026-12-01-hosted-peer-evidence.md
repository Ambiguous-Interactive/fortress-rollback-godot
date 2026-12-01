# Retrospective for hosted peer evidence

Main began at `e7b7fca2`. Gate and Devcontainer Verify succeeded. GitHub
showed no open PRs.

| Finding | Evidence | Action |
| --- | --- | --- |
| A red job can fail before it reaches the control. | Review found that a malformed engine receipt could raise an exception with the same exit status as the expected divergence. Both genuine replays reported `operation 4: submitted confirmed prefix frame 0 slot 0`. Both stock runs matched on fresh processes. | Reserve a separate status for setup or verification failure. Verify the ZIP and unpacked file digests. The [infrastructure guide](../skills/testing/references/infrastructure.md) now records both rules. |
| A source-inventory gate can outlive the revision it started on. | The first `make gate` started at `316b8333` and its native receipt returned `source_changed` after the review fixes advanced the checkout. | Freeze the checkout before the final gate and replay runs. Keep the existing source-freeze guidance. |
| Matching native totals can hide dropped evidence. | The standalone verifier accepted one fresh run. It also accepted two matching runs with the same case omitted from their recorded inventory. Both controls failed as intended after the verifier and bundle producer began sharing case and shard validation. | Reconcile every shard and any recorded inventory. Document the receipt contract in the [reference guide](../../docs/reference/README.md#coverage-certification). |
| A checksum comparison total can hide a missing peer route. | The three-player witness rejected two missing directions under a sender-specific control. A compare-once control failed all six continued-comparison assertions after stale release. | Check directional comparison counts before and after delayed delivery. The [peer lifecycle guide](../../docs/peer-lifecycle.md) records the limits of this witness. |
| Launcher changes invalidate generated schedule hints. | `make test-oracle` rejected the old launcher fingerprint. All 100 cases rebuilt with validated pinned-source trace prefixes matched the previous operations. Only the launcher fingerprint changed. | Regenerate the hints and leave the existing generation-input check in place. |

The [nightly control procedure](../../docs/oracle-p2p.md#hosted-failure-artifact-control)
reuses the same sealing and upload steps as scheduled qualification. The old
single-layer replay procedure remains sufficient for local artifacts. Hosted
instructions now verify the outer digest too.

Outcome is `findings-acted`.
