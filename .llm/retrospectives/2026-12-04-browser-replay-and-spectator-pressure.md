# Browser replay and spectator pressure

Main `96d25cd0` passed Gate 47268210263 and Devcontainer Verify 47268210121.
GitHub listed 55 open issues and zero open PRs.

| Observation | Evidence and action |
| --- | --- |
| The spectator viewer could overflow before accepting its first offer. | The new `control_retry` case measured zero queued packets, zero charged bytes, and `RECEIVE_OVERFLOW` against the old relay. One pending copy now owns 88 bytes. Later offers can still repeat ACCEPT, and a distinct authenticated offer still fails the agreement. Both pinned engines passed 48 relay and host cases in each fresh process. The [transport skill](../skills/networking-transport/SKILL.md) records the retry boundary. |
| Disconnect retires room identity before the replay download. | The Godot 4.3 browser control captured 113 frames after releasing original input. The interrupted room preserved its 105-frame prefix and session ID while reporting code 23 and clearing its room ID. The [replay guide](../../docs/online-example.md#record-and-download-a-replay) describes the exported witness. |
| Cell success and cleanup need independent timing evidence. | `PYTHONPATH=scripts/reference python3 -m unittest test_spectator_failure_receipt` failed with 16 missing timing fields before the cleanup repair. The updated clock measures normal and exceptional resource retirement. An initial Godot 4.3 admission cell took 56.891 seconds, of which 18.275 seconds were input verification. This single local cell does not establish the hosted scheduling result. |
| Fresh projects can generate different metadata bytes. | The pinned SDK archive has 28 scripts and no committed UID files. The [admission comparison](../../docs/reference/jobs.md) matches pre-import authored bytes and proof paths. Each fresh project independently verifies its generated metadata, export bytes, and active resources. |

The existing queue guidance now covers both keepalive and offer retries. The
hosted workflow retains its regular qualification matrix. Paired timing receipts
must agree on the checkout, warm inputs, runner profile and all six verdicts
before comparing wall time.

Outcome is `findings-acted`.
