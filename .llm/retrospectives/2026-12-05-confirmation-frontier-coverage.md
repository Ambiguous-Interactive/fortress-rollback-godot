# Bind confirmation-frontier publication to coverage

The confirmed-frontier regression was already registered and the documented
coverage recipe already selected its suite. The pending P2P source family
listed the case, but the coverage verifier selects supported decisions.
The reviewed source scope now makes the result part of the verified set.

[The original reproduction](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/373)
found stale confirmation immediately after a successful delay raise. Keep
that differential as the behavioral evidence. Remove the case result from
a copy of the new bundle and recompute its result digest to isolate the
coverage verifier's missing-result check.

The [harness tooling note](../knowledge/harness-tooling.md) now covers both
requirements for a port mapping. The old coverage note only checked suite
selection. The ledger removes the duplicate case pointer from the pending
family. The plan retains the broader source audit and release gates.
