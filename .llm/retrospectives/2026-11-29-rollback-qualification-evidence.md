# Retrospective for rollback qualification evidence

The work started at `15ea56c5`. The [P2P guide](../../docs/oracle-p2p.md#first-divergence-shrinking),
[prediction guide](../../docs/oracle.md) and [replay guide](../../docs/oracle-replay.md)
give the runtime commands and acceptance boundaries.

| Finding | Evidence | Action |
| --- | --- | --- |
| A delivery index can remain valid after its intended packet changes. | The [pinned source probe](../../progress/session-296/packet-lineage-live.txt) shows that deleting operations 14 and 16 in the pinned `partition_heal` source run changed a retained delivery from operation 19's quality report to operation 18's input. The new guard reports `operation 18: reduced delivery packet origin changed`. The paired deletion of operations 8 and 10 retains the delivery's origin. | Compare the original producing operation, send position, route and kind before launching Godot and in the final repeated replay. |
| Two equal schedules can carry different retained origins. | `test_rejection_does_not_skip_an_identical_schedule_with_different_origins` failed with `(0, 1, 2, 3) != (0, 2)`. The focused shrink and artifact suite then passed 20 tests. | Include the ordered retained original positions in the rejection key. Keep the same probe budget. |
| A ready batch can perform only recovery. | The previous observer ended at `warm-4-5-match-00: operation 15: (completion PREDICTION_STALL)`. On both pins, `prediction_exhaustive.py` reports `500` schedules and `4` recovery-only batches. Neutralizing the last actual sample fails at `warm-1-2-match-00: operation 6: requests expected`. | Observe begin, completion and frame movement independently. |
| Expected replay bytes can survive a broken observation reader. | Four launcher tests with injected subprocess results accepted same-byte executable replacement or repeated JSON fields before the repair. `python3 -m unittest discover -s scripts/oracle -p 'test_replay*.py'` passed 27 tests after the repair. | Use the shared strict decoder for result and control streams. Check executable identity and bytes before the first probe and before publication. |

The [transport tooling note](../knowledge/transport-tooling.md) now checks the
origin of a renumbered delivery. [Oracle validation](../skills/testing/references/oracle-validation.md)
distinguishes admission, completion and cursor movement. Broader release
qualification, topology and input-value reduction, and additional bounded
models remain tracked by #45, #19 and #20.

Both pinned editors ran `replay_launch.py --offline --godot "$editor" --output "$out"`.
They reported 63 pinned source cases, three portable versions, both interfaces,
and 21 comparison controls. The two case and fixture digests match the prior
known-good bundles.

Using `p2p_launch.py --mesh-only main --case-jobs 2` on both pins kept
73 ordered cases, 219 scenario and trace digests, 900 case controls and 79
shared process controls equal to serial execution. The 4.7.2 case stage took
212.00 seconds compared with 269.55 in the baseline. The unchanged shared
control stage took 62.23 seconds compared with 32.88. The local whole run
therefore does not isolate the change in worker layout. Grouped CI provides
the matched-runner comparison.

Outcome is `findings-acted`.
