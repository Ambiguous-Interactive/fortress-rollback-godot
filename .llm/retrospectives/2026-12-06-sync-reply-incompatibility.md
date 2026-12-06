# Verify peer incompatibility on sync replies

The [reply case](../../docs/reference/INVENTORY.md#raw-sync-reply-incompatibility)
uses a reply from an actual responding peer. The first fixture run returned
`WRONG_STATE` until the remote began synchronization. The corrected fixture
drains the remote's initial request before delivering the local request.
It keeps the original reply as a compatible control. Both branches first
receive the same mismatching configuration with an unmatched echo.

On Godot 4.3 and 4.7.2 at seed 1701, both repeats passed 45 assertions.
Suppressing the reply-side incompatibility event exited 1 on both pins
and failed `matched mismatch publishes first reason` along with the
diagnostic assertions. Observing configuration on the unmatched path
also exited 1 on both pins, starting with
`unmatched echo leaves synchronization pending`. Fresh review found no
actionable changes.

The [harness note](../knowledge/harness-tooling.md) now pairs reply
admission with an untouched compatible reply in a fresh fixture.
That control verifies that ignoring the unmatched echo preserves the
outstanding roundtrip. The inventory preflight rejected branch lines
that were absent from the discovered family. The scope uses the pinned
handler and regression declarations.

The first grouped Gate rejected the ownership probe's complete result.
The archived Godot 4.7.2 receipt passed 19 peer-suite cases, while the
exported Chromium verifier expected 18. Adding `reply_mismatch` to its
required inventory accepted that receipt. Removing the case and adjusting
the record count still failed with `missing/incomplete ownership result`.
Fixture changes to this suite need the ownership inventory update as well
as the parity scope.
