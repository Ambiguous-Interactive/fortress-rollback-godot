# Verify the public peer synchronization timeout

The [fixed-roster case](../../docs/reference/INVENTORY.md#raw-peer-synchronization-timeout)
checks the exclusive timeout boundary and drains the public diagnostic while
the remote is silent. It then brings up that remote and completes the real
encoded handshake. The public driver retains its separate timeout policy.

The first fixture used 37,500 μs and polled one microsecond late. Both the
configured timeout and the measured time truncate to 37 ms. Fresh review
identified that reporting the configuration could pass the test. The
37,999 μs case preserves the one-microsecond margin and expects 38 ms.
Review also identified that checking only after the full exchange could
accept completion on request receipt. The test now drains between packet
batches and waits for the encoded reply before observing completion.

The [harness note](../knowledge/harness-tooling.md) replaces its general
field-distinction reminder with a check that values remain distinct after
conversion. The parity inventory preflight verified 741 files and 401
source families using the pinned drain and dispatcher declarations.

[Issue #685](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/685)
tracks the next launch investigation. Its evidence identifies affected
browser pairs and phases. A reproducing x64 room needs a time-ordered
trace to establish the first unintended relay transition.
