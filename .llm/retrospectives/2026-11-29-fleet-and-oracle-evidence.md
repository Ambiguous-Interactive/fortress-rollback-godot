# Retrospective for fleet schedule and oracle evidence

The session started at `5d5d2357`. The scope covered executable provenance,
semantic comparison, and a fixed network-only fleet translation. The
[runtime reproduction commands](../../docs/oracle.md#reproduce) and
[fleet guide](../../docs/reference/p2p-fleet.md) identify the editors, source
pin, scenario, and changed-delivery control.

| Finding | Evidence | Action |
| --- | --- | --- |
| Successful cases can hide executable replacement. | An editor wrapper replaced itself after the version probe. Both baseline launchers wrote `passed: true`. The updated launchers report `evidence identity changed: Godot executable` and leave no success receipt. | Capture file identity and SHA-256 before execution and before publishing. Hash the same open file whose metadata is checked, then verify the pathname still names it. |
| JSON decoding can discard conflicting evidence. | The unchanged readers accepted duplicate `format`, `token` and `request_count` fields. Python equality also accepted `true` in place of Rust's format `1` on the second handshake run. | Decode the runtime and control results with the same strict parser and compare the repeated Rust result by exact types. |
| A duplicate reply control should preserve the field's type and exercise its identity. | Changing the duplicate echo to a distinct outstanding token fails at `operation 3.transitions[0].token` on both Godot pins. | Keep the original disposition and retain the first differing path and mutated trace. |
| A source path assertion pinned the spelling of the old digest call. | `test_engine.ResolvedPathUseTest` reported `'digest(engine)' not found` for both guarded launchers. The control passed after accepting the shared fingerprint call on the same resolved path. | Change the check in an independent commit and retain runtime tests for changed bytes, restored bytes and replacement while hashing. |
| Long gameplay witnesses can fill an observer-only buffer. | The fleet replay was equal through the cut and then reported network backpressure at operation 2108. Draining handshake transition diagnostics after each operation let 3,494 operations match. Five ordinary paired traces per pin also stayed byte-identical. | Drain the bounded observer buffer even when its transitions are outside the witness output. Require the normal trace controls to keep matching. |
| Success needs one publication point. | The fleet review found that malformed CLI arguments could leave a successful secondary receipt. The owned receipt also omitted the planner identity and feature. | Put the translation, editor and both Rust executable identities in one receipt. Publish it after verifying the planner, runtime and source. |
| Packet IDs alone leave payload changes invisible to the first-divergence check. | The [fleet control test](../../scripts/oracle/test_p2p_fleet.py) changes an earlier acknowledgement's payload while retaining its packet ID. The repaired comparison reports operation 0. | Compare each emitted packet's semantic contents with its producing record. |
| A reviewed resource fingerprint must follow its observer. | The observer drain tripped `unresolved_resource` in the changed-suite tests. The old and new files have the same ten parsed resource paths, zero Markdown inputs, and the same dynamic reads. | Refresh only the reviewed fingerprint and keep the fail-closed selector. All eight selector tests pass. |
| A verdict above the five-minute target needs step-level measurements. | The 367-second grouped Gate spent 333 seconds comparing traces in the 4.3 oracle lane. The ordinary P2P launcher took 321.8 seconds. The sample had three groups and no qualified p95. | Record the unchanged sample criteria in #451 and track the measured path in #583. |

The [oracle evidence guidance](../skills/testing/references/oracle-validation.md)
records the executable and duplicate-identity controls. The
[handshake guide](../../docs/oracle-handshake.md) replaces the stale current
wire version and points to the gameplay oracle. `make test-oracle` reports
`24 files, 0 failed`. `make lint-source` checks 666 files with zero violations.

Sixteen native browser relay rooms passed on the starting checkout. The
calibrated loopbacks preserved overlapping clock intervals as unresolved.
One four-player stock room lacked a retained SDK departure callback. No
natural expiry recurred. The phase-specific follow-ups remain open under
the [native relay observation contract](../../docs/native-backend-migration.md).

Outcome is `findings-acted`.
