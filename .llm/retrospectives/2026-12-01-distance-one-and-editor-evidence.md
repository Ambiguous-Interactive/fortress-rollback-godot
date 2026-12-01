# Retrospective for distance-one sync-test and editor evidence

Main started at `20d8af52`. Gate 46573035216 and Devcontainer Verify
46573035268 passed. No PRs were open.

| Finding | Evidence | Action |
| --- | --- | --- |
| A one-frame rewind had no original save to compare. | The driver control reported `OK` at frame two and advanced to three even with a corrupted LOAD. Pinned Rust operation 13 also first saved frame two after replay. The added comparison reports `DESYNC` at two under matching checksums. | Capture both sides of the rewind at the boundary. Record the difference in the [archive audit](../../docs/reference/INVENTORY.md#distance-one-comparison) and the [rollback skill](../skills/rollback-fundamentals/SKILL.md#implemented-local-engine). |
| The assembly and independent verification paths checked different editor evidence. | `test_native_receipt_requires_matching_editor_bytes` accepted native receipts with both absent and incorrect editor digests before the repair. | Reuse the verified archive editor probe and require its digest on each native receipt. Record the producer and verifier rule in [infrastructure evidence](../skills/testing/references/infrastructure.md). |
| File qualification must cover case discovery. | Fresh review found the original executable locator was used for case discovery after pin qualification. The case-discovery control replaces the resolved file with identical bytes during listing and requires verification to fail. | Resolve one path and verify its fingerprint through discovery. Use the shared executable fingerprint in the producer and verifier. |
| Moving the fingerprint helper left a test dependency on its old module. | `make test-oracle` failed in `test_executable_fingerprint_checks_that_hashed_file_still_owns_path` because `launch.hashlib` no longer existed. | Patch the shared hashing primitive directly and keep the original file replacement and failure assertions. |

The [oracle contract](../../docs/oracle.md#independent-game-and-controls)
replaces the former three distance and delay pairs. The [session guide](../../docs/session.md#sync-test-behavior-and-verification)
now states when each comparison runs. Outstanding whole-family and release
evidence remains in #13, #15, #27, #28 and #44.

Outcome is `findings-acted`.
