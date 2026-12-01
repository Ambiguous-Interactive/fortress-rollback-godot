# Measuring development feedback

| Loop | Target | Timed interval |
| --- | --- | --- |
| Linux-volume local edit | p95 under 1 second for each command | Invoke a focused regression or small changed suite after editing through its verified result |
| PR | p95 under 300 seconds ideal, under 420 seconds acceptable | Head ref update through the last required check on that head |
| Merge queue | p95 under 300 seconds ideal, under 420 seconds acceptable | Candidate ref creation through the last required check on that candidate |

Run `make test-focus SUITE=res://tests/unit/test_online_startup.gd` for a named suite. Add
`FILTER=<case substring>` for a single regression or `make test-changed` for the affected unit suites.
The broader local pre-push check is `make gate`. Shared changes can reach the whole inventory.
Use a Linux-volume checkout for the subsecond targets. The local report gives each command its own p95 and counts lease waits.

For a paired study, run this command in the checkout you want to measure with Godot 4.7.2 on PATH.
It creates temporary worktrees on the same filesystem, alternates which revision runs first and records timing, source digests and result digests for both runs in each JSONL row.

```sh
python3 scripts/measure_local_iteration.py --compare-revision ce384c3 --revision HEAD --count 100 --output .cache/scratch/paired.jsonl
```

The study alternates expected failures and passes in a shared addon, the online example and unit tests.
It verifies edited bytes, case identity, both fresh processes, both in-process repeats and the expected
assertion outcome. Cold samples clear runner timing history. Warm samples seed it. Both use the host's ordinary filesystem cache.

## Measured local edits

On a container-local Linux checkout, 100 alternating pairs compared `ce384c3` with `4370614`.
Each pair used the same edit, Godot 4.7.2 executable, case identities, result digest and timing-history condition.
Both revisions reproduced all 50 expected failures. Neither waited for a lease.

| Verified command | Edits | Control p95 | Candidate p95 |
| --- | ---: | ---: | ---: |
| Single case by suite and filter | 80 | 0.852 s | 0.740 s |
| Changed suite with eight cases | 20 | 1.892 s | 0.925 s |
| Both commands | 100 | 1.785 s | 0.840 s |

The first candidate edit took 0.535 s. With empty timing history the candidate p95 was 0.925 s,
and with seeded timing history it was 0.839 s. The slowest of the 100 edits took 0.938 s.
The selector checks the current files on every invocation. Source verification and engine hashing overlap.
On the host mount, a separate ten-edit candidate sample took 2.385 seconds at the median and 2.676 seconds at maximum.
The preceding ten-edit control took 4.923 seconds at the median and 8.171 seconds at maximum.

Two 100-edit runs used Godot 4.7.2 on the development host. Each included 50 intentional failures,
50 passing edits, 80 single-case commands and 20 eight-case changed-suite commands.

| Revision | Median | p95 | Maximum |
| --- | ---: | ---: | ---: |
| `025dfc9` | 3.78 s | 6.29 s | 10.01 s |
| `0144540` | 3.43 s | 5.97 s | 8.22 s |

On the second run, single-case p95 was 5.41 s and changed-suite p95 was 7.26 s. Neither run
waited for another host lease. A separate trial that overlapped full qualification waited over five
minutes for the lease and was interrupted. These distributions describe an available development host.
The first five paired edits on each revision matched the control's edited bytes, engine and result
digests. Their median time difference changed sign between runs, so these small pairs establish
workload equivalence and do not establish a consistent speedup.

A further 100-edit run on `ef16395` finished at p95 4.24 s on the same development host. During
a later period of high host I/O pressure, 14 of the first 23 edits on the host-mounted checkout took
at least 10 s without waiting for a host lease. Even 77 subsequent passes could not meet the
100-sample p95, so that trial stopped. Record the workspace filesystem along with host load.
On Docker Desktop a container volume avoids the host bind mount. Use **Dev Containers: Clone
Repository in Container Volume** and repeat the same study to compare both locations.
A paired study on `5aba6b7` alternated execution order over 100 edits with the same engine, commit,
changed bytes and result digests. The host mount produced median 3.39 s, p95 8.05 s and a maximum
of 11.74 s. The container-local Linux filesystem produced median 0.88 s, p95 2.05 s and a maximum
of 3.04 s. It finished first on all 100 pairs.
[VS Code disk performance guide](https://code.visualstudio.com/remote/advancedcontainers/improve-performance)

## Hosted baseline and comparison

The November 18–22, 2026 baseline uses repository activity and all five required check contexts.
143 completed PR heads took 627 seconds at p95. Another 46 heads were cancelled.
44 completed merge candidates took 823 seconds at p95. One more candidate lacked successful evidence for its skipped controls.
Both distributions include failed verdicts.
Successful merge candidates used a mean of 169.0 runner-minutes across the required workflows.
The [baseline](iteration-baseline.json) includes the sample counts and cost by change mix.

The first four PR revisions in the rollout trial completed in 231, 224, 229 and 236 seconds.
Together they used 54.07 runner-minutes against a matched baseline of 54.91. The first real merge
candidate passed all required checks in 353 s using 183.50 runner-minutes. Its Godot 4.3 positive
ownership part took 336 s, including 179 s in browser batches. The PR left the queue for further
tuning. [First merge-candidate qualification](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45095685122)

With authenticated `gh`, collect one rollout window after the new Gate went live. Supply UTC timestamps
within the past month. Use a separate window for a change in workflow design or required checks.

```sh
python3 scripts/github/iteration_report.py --since "$ROLLOUT_UTC" \
  --baseline docs/reference/iteration-baseline.json --output .cache/tests/iteration.json
```

The report starts with queue ref creations and PR head revisions observed while each PR targeting main was open.
Opening, reopening or retargeting an open PR onto main starts a sample at its current revision. The report joins Actions jobs by event, head repository, ref and SHA.
Base repository activity cannot establish fork head history. An overlapping fork PR leaves an incomplete sample.
A candidate with zero workflow runs also remains incomplete.
It includes pickup, steps, upload, peak simultaneous runners, summed allocation, first failed step, and
elapsed time through a successful retry. Missing ref timestamps or required contexts leave an incomplete row.
Superseded heads are counted separately. A job step that emits the test failure before finishing provides
an upper bound on time to the first diagnostic. The nearest-rank p95 needs at least 40 completed heads
of each event. Runner cost is compared at the observed mix of event, tooling controls and outcome.
A missing baseline stratum leaves cost unverified. The accepted tolerance is 5%. The summary counts individual verdicts at or above 420 seconds, even before the window has 40 completed heads.

### November 23 partition trials

The five PR heads of #453 each selected all 142 unit suites. The first unknown input was
`experiments/gdextension/benchmark.py`. The required verdicts took 213–233 seconds. Together they
used 79.38 runner-minutes against 68.64 matched. The two merge candidates in the same window took
287 and 805 seconds. The latter spent 785 seconds in Godot 4.3 positive ownership part 2.

Five replays of that part on `ce384c3` took 136–210 seconds each. Native execution took 35–63 seconds
and browser execution took 46–86 seconds. The original took 153 and 282 seconds respectively.
Dependency installation took 107 seconds on the original and 16–29 seconds on replay.
From the last native log to the export log, artifact timestamps span about 78 seconds on the original
and 6–10 seconds on replay, including template preparation. Uploads took four seconds and one second respectively.
All five reproduced the original 217 records on both runtimes. Continue measuring runner variance.

On PR head `7392465`, three unit partitions used 574 runner-seconds, with the longest job taking
217 seconds. Four used 614 runner-seconds, with a longest job of 187 seconds. Both produced identical
results for all 869 cases. Applying the measured three-job cost to the five observed PRs gives
72.02 projected runner-minutes (4.9% above matched). A natural rollout window measures actual cost
and the complete verdict. The tracker requires 40 completed heads of each event under the same layout.
[Hosted trial and receipts](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45115694355) ·
[Rollout tracker](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/451)

### November 27 hosted sample

The rollout report through 03:04:17 UTC counted 87 completed PR heads at p95
276 seconds and 52 completed merge candidates at p95 490 seconds. It found
all five required check contexts for each candidate. Matched runner-minute
ratios were 0.8869 for PR heads and 0.9377 for merge candidates.

Before the pinned server source selection changed, 41 merge candidates
reached p95 490 seconds. In one 505-second candidate, the minimum-engine
oracle lane spent 456 seconds on the ordinary P2P corpus and 169 seconds
on the concurrent wrap corpus. After that change, the 11 candidates
observed so far took at most 353 seconds. The source-path change kept the
oracle workload intact. The new window needs 40 candidates for a p95
verdict. [Slow oracle job](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45483064387/job/138761060282)

In the 326-second November 27 candidate, the server build step took 83
seconds before dependent browser jobs could start. The last browser job
spent 21 seconds installing dependencies and 156 seconds running the
transport witness. It finished 14 seconds before the final required
verdict. Measure the shared build plus the last dependent browser job
from their absolute timestamps. Per-job pickup and duration omit time
spent waiting for prerequisite jobs. [Candidate jobs](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/45930154643)

### November 28 P2P schedule cache

The rollout report through 05:11:22 UTC counted 112 completed PR heads at p95
269 seconds and 68 completed merge candidates at p95 498 seconds. Matched
runner-minute ratios were 0.8691 and 0.9440. The aggregate spans layout changes.
The five-minute merge-candidate target still requires a stable 40-candidate window.

In candidate 46107745858, the relay producer started at 04:29:09 UTC. Its last
dependent browser job finished at 04:33:36 UTC, 267 seconds later. The Godot 4.3
ordinary P2P launcher took 454.0 seconds. Its job finished at 04:37:07 UTC, and
the required verdict finished at 04:37:21 UTC. The source and observer changes
invalidated the schedule fingerprint, so the launcher bypassed all 67 recipes
and generated packet schedules in live processes.
[Candidate job timings](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46107745858)

Regeneration reproduced all 67 recipes on the pinned source. Building the
same recipes used 3,724 observer subprocesses with an empty cache and 67
with the refreshed bundle. On Godot 4.3, the clean before and after
`p2p_launch.py --offline --mesh-only` receipts contain identical scenarios,
source and Godot trace digests, 572 record controls and 59 process controls.

### November 29 ordinary P2P lane split

The two longest eight-player mixed-fault cases move from oracle lane 1 to
lane 3 beside replay. One warm A/B pair per pin used the same checkout,
pinned source and four CPUs per lane. The measured interval ends after both
affected lanes write their results.

| Godot | Previous elapsed | Split elapsed | Previous lane sum | Split lane sum |
| --- | ---: | ---: | ---: | ---: |
| 4.3 | 342.6 s | 298.6 s | 476.4 s | 445.8 s |
| 4.7.2 | 341.8 s | 336.0 s | 481.1 s | 499.3 s |

Each layout compared the same 74 ordinary cases, including 44,759 operations,
35,576 packets, 922 case controls, and 73 process controls. The case records
and schedule and trace digests match, as do the parallel wrap and replay
receipts. A cold 4.3 wave included first-use Cargo build and test work.
The table uses its warm repeat. The hosted verdict and cost observation
continues under [#451](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/451).

### November 29 wrap and lifecycle case workers

Lane 2 uses two case workers for P2P wrap and lifecycle replays beside
drop-history. One serial and one two-worker run per pin used the same checkout
and four CPUs per lane. Source setup includes archive verification, tool
checks and Cargo build and tests. Wrap fixture loading and lifecycle schedule
construction took 0.021–0.034 and 6.4–6.8 seconds per run, respectively.

Times paired in one column are for serial and two-worker runs, respectively.

| Godot | Source setup | Serial wrap replays | Serial lifecycle replays | Shared controls | All case replays | Lane elapsed |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 4.3 | 18.1 / 23.6 s | 59.1 s | 120.3 s | 60.0 / 53.2 s | 179.4 / 92.5 s | 280.3 / 192.3 s |
| 4.7.2 | 47.2 / 15.0 s | 55.8 s | 114.1 s | 55.9 / 61.2 s | 169.9 / 87.7 s | 301.0 / 182.2 s |

Both 4.3 runs used warm Cargo builds. The 4.7.2 serial run compiled the oracle
and its tests. Its two-worker run used a warm build. The case replay column
isolates worker time for that pin.

Both layouts produced identical case records and scenario and trace digests
across 23 cases, 38,288 operations, 31,334 packets, 197 case controls and
210 process controls. On each pin the per-case artifacts included
byte-identical logs for both fresh Rust and Godot repeats. With injected
disagreements in two cases, both layouts reported the first case in corpus
order and saved the same minimized report.
[Lifecycle measurement issue](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/587)

### November 29 wide-input candidate

The rollout report through 20:56:10 UTC counted 136 completed PR heads at p95
269 seconds and 84 completed merge candidates at p95 498 seconds. Matched
runner-minute ratios were 0.8816 and 0.9514. These counts span several layouts.

The first grouped candidate that included eight-peer wide-input pressure reached
its final verdict in 587 seconds. In the Godot 4.3 third oracle lane, the wide
pressure launcher took 537.9 seconds. The other three launchers took 155.1,
193.9 and 209.2 seconds in the same job. Its final artifact upload took 13
seconds. The archive includes the separate shaped, omitted-delivery and unlimited
observations. After the other launchers completed, the unlimited phase alone
still ran through the end of the job. The latency target remains open in #451.
[Qualification job](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46302527658/job/141470442993)

### Wide-input qualification case workers

Run the shaped and unlimited profiles with two independent workers in lane 3.
Both workers use the same verified tools. Each writes its own planner,
replay and raw packet evidence before the launcher compares the shared
confirmed prefix. The shaped worker also runs the omitted-delivery control.

```sh
time python3 scripts/oracle/p2p_launch.py --offline --wide-pressure \
  --case-jobs "$workers" --godot "$editor" --output "$out"
```

The local Linux ARM64 comparison used baseline `da98c6a9` with one worker
and `6fd4d735` with two. Each pin ran with the same verified upstream
archive and warm Cargo tools.

| Godot | Serial | Two workers | Planner total | Rust replay total | Raw validation total | Godot observer total | Full-profile Python comparison |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 4.3 | 326.3 s | 208.4 s | 34.0 s | 40.0 s | 7.0 s | 193.8 s | 13.9 s |
| 4.7.2 | 308.0 s | 177.8 s | 34.6 s | 41.3 s | 6.8 s | 168.1 s | 14.0 s |

The phase columns are sums from the serial runs. They include the control
except for the full-profile Python comparison column. The original grouped
lane 3 uploaded its full artifact in 12 seconds on 4.3 and 9 seconds on
4.7.2. [Baseline grouped Gate](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46312990046)

Each serial and parallel pair has identical case records and 32 identical
case files. The shaped and unlimited profiles each confirmed 154 rows.
The shaped link queued eight datagrams and dropped eight at the tail.
It repaired row 144 in 64,000 microseconds. The omitted delivery changed
confirmation at operation 17,212. The confirmed-history SHA-256 on both
engines is `eb252f79f0b194068fb35fb98b7c4c7e9b2789ce984759688f6ddf69dbc11178`.
[Wide-input qualification issue](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/594)

### Wide-input trace comparison

The Python comparator now copies the record and packet fields it projects.
Both implementations validated and compared the same saved Rust and Godot
traces. The table shows median process CPU time from five alternating pairs
on Linux ARM64, with trace decoding outside the measurement.

| Godot | Profile | Full copy | Selective copy |
| --- | --- | ---: | ---: |
| 4.3 | Shaped | 3.292 s | 0.988 s |
| 4.3 | Unlimited | 3.693 s | 0.981 s |
| 4.7.2 | Shaped | 3.017 s | 1.057 s |
| 4.7.2 | Unlimited | 3.605 s | 1.008 s |

The comparisons preserved the saved scenario, replay and confirmed-history
digests on both pins. The omitted-delivery control first changed confirmation
at operation 17,212 on both pins.

The prior grouped Gate took 478 seconds. It spent 10,647 runner-seconds
against an unrounded ceiling of 10,646.784615 seconds. Measure the new
candidate on the same grouped lanes, verify both pressure artifacts and
check the matched cost in the iteration report. The rollout p95 still
requires 40 natural revisions per event.
[Prior grouped Gate](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46319782439)

### Wide-input timing observations

The lifecycle observer reads three endpoint timing values and the peer's
frame advantage. It previously copied the complete endpoint diagnostics on
each operation. Three alternating warm pairs per pin replayed the same
shaped scenario on Linux ARM64 CPUs 10–13 at `7d773c85` and `81f63de2`.

| Godot | Median observer wall time, before → after | Median paired CPU change |
| --- | ---: | ---: |
| 4.3 | 33.626 → 25.675 s | −23.71% |
| 4.7.2 | 24.765 → 18.697 s | −24.80% |

```sh
time "$editor" --headless --path "$checkout" --script res://tests/oracle/p2p_trace.gd -- --scenario "$scenario"
```

All 16 full result lines, including warmups, matched byte for byte. Each
reported 18,609 operations and 17,425 packets. Complete launcher runs with
`--wide-pressure --case-jobs 2` also matched all 32 case files and both case
receipts per pin. Each profile confirmed 154 rows. The shaped profile still
repaired row 144 in 64,000 microseconds, and the omitted delivery still
reported `operation 17212: confirmed_frame mismatch`.

On Godot 4.7.2, the warm launcher pair took 212.570 and 141.352 seconds
wall time and 295.333 and 214.759 CPU seconds, respectively. Summed Godot
replay time fell from 175.039 to 104.720 seconds. Planner, Rust replay,
raw verification, Python validation and case JSON publication each moved
by less than 3.2 seconds. Parallel phase times overlap.
[Wide-input qualification evidence](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/616)

## Reproducing an experiment

Compare CI layouts at the same revision. Across local revisions, match the edits, engine, host capacity, cases and results. Keep cold and warm
observations separate. Compare at least five pairs and retain case identities, repeats, checksums and
failure-control results. Count scheduling hints only as estimates. Measure the verdict through job pickup
and artifact uploads before adopting a partition count. GitHub runner limits and timing-based scheduling
inform the experiments. [GitHub Actions limits](https://docs.github.com/en/actions/reference/limits) ·
[CircleCI timing-based splitting](https://circleci.com/docs/guides/optimize/parallelism-faster-jobs/)

The affected-test selector follows script and resource dependencies and widens to all suites when an
edge cannot be resolved. An independent checkout derives the selected case inventory and checks the
completed partition receipts. This uses the dependency-based selection studied at Google and preserves
a complete qualification run on the GitHub merge candidate. [Regression Test Selection at Scale](https://research.google/pubs/regression-test-selection-at-scale-4/) ·
[GitHub merge queues](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/configuring-pull-request-merges/managing-a-merge-queue)

On the 30 first-parent revisions ending at `e2bdaca`, replaying the old and new selectors against
each revision's own source reduced suite selections from 3,335 to 1,961. Full-inventory selections
fell from 23 to 11. The new selector retained the old selector's traceable resource dependencies
on every revision. Four full PR partitions also reproduced all 869 historical case records.

## What runs on a candidate

A PR runs the harness, affected unit partitions and, when tooling changes, the reference and oracle controls.
The merge-group Gate runs both controls once. It calls the full qualification workflow on the same SHA.
The required unit verdict uses the full minimum-engine result on the candidate. The Qualification summary
requires the controls and the complete matrix. A standalone qualification dispatch runs its own controls.

Per engine, the matrix balances whole-unit suites by recorded time, runs integration and determinism
separately, and distributes the upstream oracle launchers across four jobs. A common server build
supplies the verified executable to the transport jobs. Chromium ownership assigns the download
controls and expensive suites to five parts on Godot 4.3 and four on 4.7.2. Firefox retains four
parts per phase on each pin. Browser jobs share a verified Web-only subset of the upstream export
templates. An unknown upstream digest uses the full pinned archive. Nightly refreshes the per-engine
template and editor caches on main so future merge refs can restore them.
[GitHub cache scope](https://docs.github.com/en/actions/reference/workflows-and-actions/dependency-caching#restrictions-for-accessing-a-cache)
