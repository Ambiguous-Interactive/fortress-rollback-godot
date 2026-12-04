# Historical qualification timings

These measurements record the qualification workflow and cache configuration in use for each experiment.

For current end-to-end targets, cost and measurement commands, see [iteration measurements](iteration.md).

## Historical measured baseline

The November 9 workflow ran 48 jobs: 32 ownership parts (two engines, two
browsers, two phases, four interleaved suite parts), six SignalFish legs, eight
Godot legs, the negative controls and the pinned Rust reference. The last
unchanged-source `main` run and this repository's first paired-page run record
that job layout:

Source: `main` run `42562496243` (squash commit `639e51f`, 2026-11-09) against
candidate run `42570092471` (2026-11-09). Both used warm cache keys.

| Group | `main` job time | paired-page run |
| --- | --- | --- |
| Native and Firefox snapshot ownership (16 jobs) | 99m06s | 81m44s |
| Native and Chromium snapshot ownership (16 jobs) | 61m02s | 68m54s |
| SignalFish relay and Chromium WebRTC (6 jobs) | 43m43s | 41m32s |
| Godot oracles (2 jobs) | 14m48s | 16m42s |
| Godot whole-inventory test shards (4 jobs) | 15m06s | 14m54s |
| Godot suites (2 jobs) | 4m17s | 5m12s |
| Reference negative controls | 4m37s | 4m12s |
| Pinned Rust reference | 2m14s | 2m30s |
| **Summed job time** | **245m00s** | **236m00s** |
| Slowest job (workflow wall time) | 10m00s | 8m32s |

Shared hosted runners vary by minutes between identical runs, so the grouped
totals carry that noise; the targeted change is the Firefox group, and its
round evidence is page counts, not wall time alone.

## Firefox page pairing

Each Firefox ownership part previously paid one browser page per suite: 25
pages per part. A page now holds two neighboring suites only while the same
runner's native wave measured their combined cost inside a 30-second budget,
so the hosted page deadline (180 seconds) keeps its margin at the hosted
web/native ratio that rejected the four-suite page in #224. The peer-parity
suite keeps one case per page; Chromium keeps its four-suite pages.

Measured on candidate run `42570092471`, Firefox 4.3 positive part 1 passed
with 14 browser pages instead of 25 in 217.431s of round time; the same part
on `main` run `42562496243` passed with 25 pages in 415.487s. Every case,
repetition, negative control and native/web equality check is unchanged.

Reproduce either table from the public run records:

```sh
gh run view 42570092471 --attempt 4 --json jobs \
  --jq '.jobs[] | "\(.name)\t\(.startedAt)\t\(.completedAt)"'
```

## Browser work before the November 23 scheduling change

| Job | Browser work |
| --- | --- |
| SignalFish relay and Chromium WebRTC `direct` | One web export, then the `clean`, `faults`, `corrupt`, `default`, `mixed-disabled` and 21 `peer-drop` labels. 26 labels, 30 rooms in total. |
| SignalFish relay and Chromium WebRTC `mixed` | One web export, then the `mixed`, `mixed-default`, `mixed-close` and `recording-pressure` labels: four labels, ten rooms in total |
| SignalFish relay and Chromium WebRTC `online` | The shipped online example in two browsers, then the native relay and late-event controls |
| Godot `suites` | The native suites, then the exported representation and protocol probes |
| Godot `oracles` | No browser work; the five actual upstream oracle launchers |
| Native and Chromium snapshot ownership | The native and exported ownership probes for both engines |

One room launches one exported page per peer, completes a real handshake, submits
40 frames per peer and compares 38 canonical prefixes per peer. The room count
and the page count therefore set the browser time; the export and the engine
bootstrap are already restored from the cache and are not the dominant part.

## Overlapped browser labels

The `direct` and `mixed` jobs used to run their label processes one after
another. On a Chromium pair the launcher now overlaps independent labels
while their combined live pages stay within one eight-player room's page
count — the busiest shape a hosted SignalFish job already proves. The page
bound is the same measure the hosted eight-player room proves; a packed
wave also multiplies Node processes and browser instances (two instances
per label), which the page count does not capture, so the constrained-CPU
measurement below pins the packed gates on two CPUs. Every label keeps its
own rooms, browser processes, validators, logs, timeouts and events file,
and the receipt lists records in label order. Headed Firefox pairs keep the
fully serial run because concurrent windows would stack on one display and
break the pinned per-peer placement; the planner reproduces the historical
serial schedule there (`webrtc_runner.label_waves` with `overlap=False`).

The `direct` job's 26 labels pack into 14 waves. `clean` and `faults` stay
exclusive at eight live pages each, `corrupt`, `default` and `mixed-disabled`
share one wave, and the 21 `peer-drop` labels share 11 waves. The `mixed` job's four labels keep four waves because every eight-page
label excludes every other; its wall shape is unchanged by this change.
Chromium qualification also runs three two-page `recording-asymmetric` rooms
under the same eight-page cap.

Every packed wave member runs under its own cancellation handle (#397). An
interrupt in the joining caller — the launcher's own watchdog or an
operator's Ctrl-C — cancels every active label's process tree before joining
the workers, so the wave ends within cleanup time instead of each member's
remaining deadline; submission sits inside that interrupt handler, so an
interrupt landing mid-submission still cancels every handle, including
members that never started, and each cancellation is attempted independently
so one failed cancel neither skips the remaining handles nor replaces the
interrupt. Each member's log keeps the `CANCELLED` marker, the partial
output and the same once-only survivor report a timeout writes. Ordinary
per-label failures keep the join-all naming: without an interrupt every
sibling still runs to its own end and the failures name in label order.
Single-label and headed-Firefox serial plans keep the inline call, whose
interrupt path was already owned inside the call.

Controlled same-host measurement (arm64 devcontainer, warm caches, Godot
4.3, Chromium pair; every wall includes ≈22s of fixed export/setup that
the per-label and per-wave numbers exclude. A packed wave also multiplies
Node processes and browser instances — two instances per label — which
the page bound does not capture, so the second row repeats the pair on
two pinned CPUs, the control that diagnosed #104's hosted starvation):

| Scope | Serial | Overlapped |
| --- | --- | --- |
| `corrupt`, `default`, `mixed-disabled`, `peer-drop`, `peer-drop-answer` (5 labels, 5 rooms) | 80.0s wall (5+4+25+11+11s labels) | 60.2s wall (waves 25s + 13s; labels 5+5+25+12+13s) |
| Same five labels under `taskset -c 0,1` | 97.0s wall (7+7+27+18+16s labels) | 92.2s wall (waves 43s + 28s) — CPU-bound, both pass |
| `clean`, `faults` (2 labels, 6 rooms, both eight-page exclusive) | 56.3s wall (16s+19s labels) | 58.1s wall (16s+20s labels) — unchanged shape |

Every run passed the unchanged validators and receipts. Hosted single pairs
sit inside this file's documented run-to-run spread, so they record the
shapes rather than a delta: the grouped pre-change run 44204943160 ran
4.3 direct 275s, 4.7.2 direct 396s, 4.3 mixed 392s and 4.7.2 mixed 298s;
the branch dispatch at `d9c07a7` (run 44221042233, all six SignalFish legs
green) ran 400s/316s/333s/350s. The controlled local A/B above carries the
causal claim, exactly as this file's methodology notes treat single-run
comparisons of changing trees. Running all three rooms together needs
2+4+8 = 14 live pages, above the eight-page budget. The two- and four-player
rooms could overlap at six pages. The implemented schedule runs each label's
rooms serially and overlaps eligible labels. `clean` and `faults` each
occupy an exclusive wave, as measured in the table.

### Hosted warm-cache qualification

All 33 jobs in each run passed with the same job names. These are the
SignalFish job times in seconds. The other jobs are included in the full
workflow sum.

| SignalFish job | Before | Branch dispatch | Grouped |
| --- | ---: | ---: | ---: |
| 4.3 direct | 275 | 400 | 401 |
| 4.3 mixed | 392 | 333 | 355 |
| 4.3 online | 485 | 528 | 601 |
| 4.7.2 direct | 396 | 316 | 328 |
| 4.7.2 mixed | 298 | 350 | 302 |
| 4.7.2 online | 483 | 449 | 575 |
| Full workflow sum | 8435 | 8941 | 9204 |

[Before](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/44204943160) ·
[Branch dispatch](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/44221042233) ·
[Grouped](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/44224604077)

The branch dispatch and merge group were consecutive full qualifications.
The browser job logs show matching restored npm, transport download, and
server build cache keys across all three runs. The dispatch and grouped trees
differ in documentation and test comments. The workflow, room validations,
pins and receipts stayed in place. To recover the full job inventory and
timestamps, run `gh run view "$run" --json conclusion,jobs` for each run ID.

This satisfies the [revised #164 acceptance](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/164#issuecomment-6972844025).
The controlled local comparison measures the scheduling improvement. The
hosted runs establish qualification and show the run-to-run spread.
[#148](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/148)
retains the original summed-time target and remaining savings.

### Current transport cost

The next table uses two consecutive grouped runs with the current layout.
All 66 applicable Gate jobs passed in each run. The 20 Chromium SignalFish
jobs restored matching cache keys for each engine and applicable browser
dependency. Sum successful job and step durations from
`gh run view "$run" --json jobs` for the two run IDs.

| Measure | 46572212272 | 46581536996 |
| --- | ---: | ---: |
| Full Gate job sum | 11015s | 11186s |
| Qualification matrix job sum | 10712s | 10857s |
| Chromium SignalFish job sum | 4127s | 4176s |
| Transport witness step across those jobs | 3453s | 3415s |

[First grouped Gate](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46572212272) ·
[Second grouped Gate](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46581536996)

The transport witness step accounts for 82–84% of the Chromium SignalFish
job time. The Chromium jobs alone exceed the original 3960-second target.
The [browser witness](../../scripts/reference/browser/webrtc.cjs) launches
its browser pair once per label. Each room opens fresh contexts and pages.

### Browser phase receipts

Measure the existing lane through the qualification entry point. It uses the
same pinned editor, Chromium, templates and source-bound server build as the
hosted transport step. Stage the pinned server build and its receipt at
`.cache/reference/server-build/` as the job does. Use distinct result
directories when collecting consecutive runs.

```sh
for version in 4.3 4.7.2; do
  for part in clean mixed-close spectator-late; do
    time python3 scripts/reference/qualification_transport.py --version "$version" --part "$part"
    # Retain .cache/reference/results before the next lane replaces its receipts.
  done
done
```

The receipts report integer microseconds from monotonic clocks. Keep the
whole hosted witness step from `gh run view "$run" --json jobs` for runner
wall time. In the WebRTC receipt, compare `executed[].label_waves.wall_us`
with the sums `summed_label_us` and `summed_room_us`. Labels can overlap.
Each label's ordered `result.phase_timings.rooms` corresponds to its
gameplay records. Browser launch and close count once per label, and
`executed[].export_preparation_us` counts the shared export once per pin.
Its elapsed interval includes the native clock check before release export.
Use the same phase definition for comparisons within each lane.
The disabled-fallback watchdog control has label wall time only. Its room
sum is null, and `label_waves.unmeasured_room_labels` names the omitted label.
An all-unmeasured wave also reports a null room sum.

Each spectator cell publishes its own `cell_phase_us`,
`witness_wall_us` and `result.phase_timings`. Each lane binds its six cell
receipts by digest and reports wall and CPU time for the selected width.
The lifecycle cell reports two ordered rooms, expiry and restart, with a
separate launch and close for each. Add `summed_room_us` across the cells
to compare their room work against the lane wall.

Page startup includes fresh context creation and navigation. WebRTC session
setup reaches the first delivery gate. Spectator setup tracks the seated
host publishing its room code between page navigations. Gameplay ends when
the controller observes the required gameplay verdicts or the expected
control boundary. The spectator interval includes any seat work that continues
after the viewer reports. The spectator receipt shows viewer and seated socket
observer waits in `room_socket_wait_us`. Admission rejection controls skip
the seated observer and report a null wait. The waits can overlap the room's
gameplay or teardown, so they stay outside the phase sum. The WebRTC teardown
includes explicit context close. In the spectator witness, `browser_close_us`
includes implicit context and page disposal. Browser and server preparation
outside export work stays in the enclosing wall.

```sh
jq '{executed: [.executed[] | {engine, export_preparation_us, label_waves}],
     labels: [.records[] | {label: .command[4], label_wall_us, summed_room_us, phases: .result.phase_timings}]}' \
  .cache/reference/results/signalfish-webrtc/signalfish-webrtc.json
jq -s 'map({browser_fault, negative_control, cell_phase_us, witness_wall_us, phases: .result.phase_timings})' \
  .cache/reference/results/spectator-browser-4.3-*/spectator-live.json
```

#### Consecutive warmed hosted runs

[Run 46723475008](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46723475008)
and [run 46724877502](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46724877502)
each passed 60 jobs at `f4da2136`. For each lane, both runs restored the
same four cache keys for the editor, Web templates, Chromium and npm. The
producer and tool digests matched. Each ZIP was downloaded by artifact ID
and verified against its GitHub SHA-256 before reading the receipt.

Values are seconds in run order. The witness step is the hosted job step.
Probe wall is the parallel label wave for WebRTC, or the sum of six serial
spectator launcher walls. The room totals cover 8 clean, 10 mixed-close,
and 7 spectator-late rooms on each pin.

| Godot | Lane | Witness step | Probe wall | Sum of labels or cells | Sum of rooms | Export | Artifacts |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| 4.3 | clean | 217.0 / 215.0 | 188.5 / 189.0 | 276.9 / 275.3 | 270.2 / 269.1 | 17.4 / 16.1 | [15529960022](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46723475008/artifacts/15529960022) / [15529062321](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46724877502/artifacts/15529062321) |
| 4.3 | mixed-close | 168.0 / 242.0 | 148.1 / 216.1 | 182.6 / 264.2 | 176.6 / 256.2 | 11.6 / 16.1 | [15527473223](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46723475008/artifacts/15527473223) / [15529823341](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46724877502/artifacts/15529823341) |
| 4.3 | spectator-late | 327.0 / 336.0 | 324.5 / 333.9 | 324.5 / 333.9 | 180.1 / 186.4 | 69.1 / 73.2 | [15528341835](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46723475008/artifacts/15528341835) / [15529939080](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46724877502/artifacts/15529939080) |
| 4.7.2 | clean | 207.0 / 211.0 | 183.5 / 185.4 | 272.3 / 277.4 | 265.8 / 270.6 | 12.3 / 14.5 | [15529571858](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46723475008/artifacts/15529571858) / [15530366101](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46724877502/artifacts/15530366101) |
| 4.7.2 | mixed-close | 240.0 / 154.0 | 215.3 / 136.5 | 268.5 / 169.3 | 261.7 / 164.6 | 13.4 / 9.1 | [15528821443](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46723475008/artifacts/15528821443) / [15528822349](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46724877502/artifacts/15528822349) |
| 4.7.2 | spectator-late | 277.0 / 272.0 | 274.7 / 269.5 | 274.7 / 269.5 | 143.4 / 138.7 | 53.6 / 54.1 | [15529487099](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46723475008/artifacts/15529487099) / [15529578751](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46724877502/artifacts/15529578751) |

Browser launch and close are totals across labels or cells. Page startup,
session setup, gameplay and room teardown are summed across rooms.

| Godot | Lane | Browser launch | Page startup | Session setup | Gameplay | Room teardown | Browser close |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 4.3 | clean | 2.1 / 2.1 | 27.4 / 30.0 | 94.7 / 94.8 | 138.4 / 135.5 | 9.7 / 8.8 | 1.6 / 1.2 |
| 4.3 | mixed-close | 2.6 / 3.6 | 27.1 / 36.8 | 80.0 / 122.6 | 61.3 / 84.8 | 8.2 / 12.0 | 1.3 / 1.5 |
| 4.3 | spectator-late | 2.6 / 2.3 | 13.7 / 12.6 | 16.1 / 14.8 | 148.0 / 155.9 | 2.3 / 3.2 | 1.6 / 1.3 |
| 4.7.2 | clean | 2.1 / 2.4 | 28.6 / 28.6 | 92.7 / 98.0 | 134.6 / 135.0 | 9.8 / 9.0 | 1.6 / 1.4 |
| 4.7.2 | mixed-close | 2.3 / 1.5 | 36.1 / 23.4 | 132.5 / 78.0 | 82.5 / 56.1 | 10.5 / 7.2 | 1.6 / 1.2 |
| 4.7.2 | spectator-late | 1.1 / 2.4 | 13.1 / 11.7 | 14.7 / 13.7 | 114.3 / 111.7 | 1.4 / 1.6 | 1.8 / 1.5 |

The spectator lane took 327–336 seconds on Godot 4.3 and 272–277 seconds
on 4.7.2. The lifecycle and failure cells stay independent. Compare
two-cell waves with serial execution while keeping the existing page budget,
fresh exports, and browser isolation.
[Timing issue #623](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/623) ·
[Follow-up #626](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/626)

#### Serial and paired spectator cells

Pass `--spectator-jobs 1` or `--spectator-jobs 2` to the `spectator-late`
qualification command. Use distinct `--results` directories. The lane
receipt binds the six cell receipts by SHA-256 and reports the witness wall,
summed cell and room time, CPU seconds and peak live pages. Each cell owns
its export, browser contexts, relay, HTTP listeners and output.

The local runs used the same pinned inputs on a Linux ARM64 host with
CPU affinity 0–15. Both modes passed all seven rooms per pin. The slow
setup of two serial 4.3 cells enlarged the local wall difference.

| Godot | Layout | Witness wall (s) | Sum of cells (s) | Sum of rooms (s) | CPU (s) | Peak pages |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| 4.3 | Serial | 373.499 | 373.445 | 48.139 | 162.040 | 3 |
| 4.3 | Paired | 118.462 | 229.324 | 56.353 | 109.040 | 6 |
| 4.7.2 | Serial | 223.622 | 223.500 | 47.493 | 114.860 | 3 |
| 4.7.2 | Paired | 110.441 | 215.208 | 53.110 | 99.020 | 6 |

An actual SIGTERM with two active Chromium and relay trees returned exit
143. Both cell receipts recorded cancellation. All six listening ports
closed and zero owned descendants remained after 8.372 seconds.

The [first hosted comparison](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46748968174)
used Ubuntu 24.04 x64, one verified server build and matching restored
editor, Chromium, template and npm cache keys within each pin. Each
successful lane completed seven rooms. Verify the ZIP digests from the
Actions API before reading the receipts.

| Godot | Layout | Witness step (s) | Runner job (s) | Witness wall (s) | Cell sum (s) | Room sum (s) | Peak pages | Evidence |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| 4.3 | Serial | 317 | 362 | 315.748 | 315.706 | 174.569 | 3 | [Receipt](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46748968174/artifacts/15542282443) |
| 4.3 | Paired | 77 | 117 | — | — | — | — | [Failed receipt](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46748968174/artifacts/15542700974) |
| 4.7.2 | Serial | 231 | 276 | 229.718 | 229.684 | 117.096 | 3 | [Receipt](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46748968174/artifacts/15542249533) |
| 4.7.2 | Paired | 145 | 179 | 143.824 | 273.893 | 164.271 | 6 | [Receipt](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46748968174/artifacts/15542291882) |

The 4.3 paired healthy cell missed the existing seated room-membership
deadline after both SDK seats reported joining. The viewer timed out
waiting for the room code from `/room`. The delayed-accept sibling passed.
The failed ZIP has SHA-256
`853dbbbbf15e96b843e14f8e4244827e8524f09188ddde76b64947d5c7703a7c`.
Its empty server log and last-stage markers leave join publication,
host event delivery, and host poll timing unobserved.

The [unchanged hosted repeat](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46750075952)
passed all four lanes. The four restored keys and server executable digest
also matched across the two hosted runs.

| Godot | Layout | Witness step (s) | Runner job (s) | Witness wall (s) | Cell sum (s) | Room sum (s) | Peak pages | Evidence |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| 4.3 | Serial | 225 | 258 | 224.140 | 224.112 | 117.153 | 3 | [Receipt](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46750075952/artifacts/15542996676) |
| 4.3 | Paired | 190 | 223 | 188.281 | 353.849 | 209.413 | 6 | [Receipt](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46750075952/artifacts/15543241000) |
| 4.7.2 | Serial | 246 | 285 | 243.549 | 243.493 | 120.063 | 3 | [Receipt](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46750075952/artifacts/15542771545) |
| 4.7.2 | Paired | 157 | 200 | 156.009 | 296.180 | 176.006 | 6 | [Receipt](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46750075952/artifacts/15542412995) |

For the healthy cell, match the SignalFish join records in `server.log`
to `room_joined` in `browser-membership.jsonl` using room ID, room code
and seat UUID. The remote UUID then links the host's `player_joined`
event to its two-player `roster_complete` snapshot. Compare host poll
windows on the page's monotonic clock. Use the wall clock only to align
browser events with the server log. The cell receipt binds both files
by SHA-256, including any trace written before a failed browser exits.
Run `python3 scripts/reference/spectator_membership.py <healthy-cell-directory>`
after extracting the cell's receipt and logs.

The [instrumented hosted comparison](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46769875999)
used Ubuntu 24.04 x64 at `88b4db11`. Each lane matched the corresponding
original lane's four restored cache keys and 205 pinned tool digests,
including the verified relay executable. All four lanes passed seven
rooms. The table reports the host's healthy cell. Poll gaps exclude the
first poll window. Server-to-SDK is the signed wall-clock delta from the
server's join log to the host SDK's remote-seat event.

| Godot | Layout | Lane wall (s) | Host join to full roster (s) | Server to SDK (ms) | SDK to full roster (ms) | Max poll gap (ms) | Evidence |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| 4.3 | Serial | 309.402 | 8.014 | 73.4 | 13.6 | 228.2 | [Receipt](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46769875999/artifacts/15551956900) |
| 4.3 | Paired | 181.378 | 11.499 | 87.6 | 113.5 | 296.3 | [Receipt](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46769875999/artifacts/15551473568) |
| 4.7.2 | Serial | 268.249 | 7.240 | 15.5 | 84.3 | 122.2 | [Receipt](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46769875999/artifacts/15551564846) |
| 4.7.2 | Paired | 175.689 | 11.625 | 82.9 | 108.5 | 235.9 | [Receipt](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46769875999/artifacts/15552640357) |

A local Godot 4.3 ARM64 control suspended host SDK polling once its room
code was available. The server accepted both seats and the remote SDK
observed both UUIDs. The host still saw one seat when its 15-second
membership deadline elapsed. Its last poll was 15.020 seconds earlier.
The viewer timed out at `/room`, and the failed receipt retained both
logs. This control established the polling signature.

The next unchanged hosted repeat reproduced the Godot 4.3 paired roster
timeout with a different signature. The host polled 187 times with a
maximum gap of 248.800 ms. It hit its membership deadline 567 ms before
the remote requested entry. The server admitted the remote 5 ms after
the request. Both admissions and SDK join events name the same room,
and each seat's SDK roster contained only itself. The host had opened
the room while the remote was still starting.
[Reproduction and receipt](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46779156320/artifacts/15556685431)

The first repair opened both seated pages before requesting a room.
Its paired Godot 4.3 cells reached the two-seat roster, then stopped
at the seated relay-plan wait. A hosted Godot 4.7.2 paired repeat
recorded the later boundary. The remote began waiting at 6.348 seconds.
The viewer authenticated at 20.620 seconds. The host received an HTTP
200 for viewer registration at 21.211 seconds and reported observing
the registration at 21.434 seconds. The remote deadline fell between
those observations at 21.365 seconds.
[Seated readiness run](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46780776109) ·
[Viewer timing trace](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46781393780/artifacts/15557646332)

The browser driver now starts the host, remote and viewer pages before
requesting a room. It gates room work on SDK authentication and checks
terminal status when it releases a page or delivers the room code.
Navigation and all three SDK authentications share one 30-second
controller deadline. Early pages continue polling under their existing
55-second watchdog. Attachment, provisioning and relay-plan deadlines
stay at 15 seconds.

Two local Godot 4.3 controls held the WebAssembly response for one page
for 17 seconds. The original schedule failed at the roster deadline for
the remote hold and the first repair failed at the relay-plan deadline
for the viewer hold. The final schedule passed each case with 48 viewer
comparisons, both seats confirmed at frame 47, the exact retry checks
and closed sockets. With the viewer held, admission succeeded at
20.693 seconds, 0.541 seconds after viewer authentication. With the
remote held, the full roster followed room join by 100.664 ms.
[Final hosted comparison](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46782422075)

All four hosted lanes at `9ba04bd4` verified seven room verdicts and six
cell receipts. The host and both seats matched by room and identity.
Serial and paired runs restored the same editor, templates, browser and
npm cache keys within each pin. Paired lanes peaked at six live pages.

| Godot | Serial job (s) | Paired job (s) | Serial witness wall (s) | Paired witness wall (s) | Serial CPU (s) | Paired CPU (s) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 4.3 | 284 | 234 | 245.633 | 198.500 | 144.910 | 180.840 |
| 4.7.2 | 285 | 191 | 237.415 | 146.987 | 150.490 | 132.280 |

Hosted `spectator-late` now uses width two on both pins. The comparison
saved 144 seconds of summed job time, with 17.720 more CPU seconds across
the two witness lanes. The full Reference Baseline timing target remains
in [#148](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/148).

#### Serial and paired admission cells

Run the same six admission, departure and replacement verdicts at either
width. Each cell uses a fresh Godot project, relay and browser. The lane
receipt records the cell digests and observed page peak.

```sh
python3 scripts/reference/qualification_transport.py --version "$pin" --part admission \
  --spectator-jobs "$width" --results "$out"
jq '{passed, rooms, peak_live_pages, wall_us, cpu_us}' "$out/admission-$pin/spectator-lane.json"
```

One comparison on Linux ARM64 CPUs 14–15 passed all six verdicts in each
lane. The serial arm ran first on 4.3 and second on 4.7.2. Results vary
with the host and run order.

| Godot | Serial wall (s) | Paired wall (s) | Serial CPU (s) | Paired CPU (s) |
| --- | ---: | ---: | ---: | ---: |
| 4.3 | 327.203 | 225.834 | 146.900 | 148.540 |
| 4.7.2 | 235.836 | 355.115 | 106.080 | 162.250 |

[First hosted run](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46791255519)
and [second hosted run](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46791775994)
used the same source revision and pinned relay build within each run.
Each width verified all six verdicts on both pins. The verification read
the job and witness step durations with `gh run view "$run" --json jobs`,
verified each artifact ZIP against its GitHub SHA-256, and matched the
source, tool and cache inventories for each pair. The observed peaks were
four pages serially and eight pages at width two.

| Run | Godot | Job time serial / paired (s) | Witness wall serial / paired (s) | Witness CPU serial / paired (s) |
| --- | --- | ---: | ---: | ---: |
| 46791255519 | 4.3 | 276 / 242 | 234.919 / 181.622 | 145.900 / 173.420 |
| 46791255519 | 4.7.2 | 269 / 177 | 231.424 / 130.196 | 150.770 / 122.160 |
| 46791775994 | 4.3 | 286 / 206 | 252.334 / 172.766 | 158.100 / 176.410 |
| 46791775994 | 4.7.2 | 246 / 207 | 212.403 / 161.326 | 141.490 / 156.880 |

Width two saved 126 and 119 seconds of summed job time in the two
comparisons. The two-pin witness CPU changed by minus 1.090 and plus
33.700 seconds. Hosted qualification uses width two for admission.
The full-workflow runner budget and merge-candidate latency remain in
[#148](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/148)
and [#451](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/451).

The cell clock covers the pending receipt, input and tool verification,
source staging, import and export, service startup, browser execution,
cleanup and receipt preparation. It stops before the final atomic receipt
write. Its disjoint buckets in `cell_phase_us` sum exactly to
`witness_wall_us`. The top-level `export_preparation_us` counts Godot
project setup, import and export. Staging and verification have their own
buckets. The existing browser-process wall in `result.phase_timings.wall_us`
is part of `browser_execution_us`.

Compare the widths on the same runner for each pin. Dispatch twice from the
same commit and reverse the width order. The workflow installs and verifies
the browser, templates, editor and Playwright install before either timed
lane. The comparison receipt records these inputs and the runner class.
Each cell still verifies
its own tool and source inventories. The comparison checks both lane receipts,
all six verdict digests, and matching sources, tools and staged proof inventories.

```sh
gh workflow run reference-baseline.yml --ref "$ref" -f admission_compare=true
gh workflow run reference-baseline.yml --ref "$ref" -f admission_compare=true -f admission_paired_first=true
jq '{checkout, version, width_order, widths: (.widths | map_values(
      {wall_us, summed_cell_us, summed_cell_phase_us, cpu_us, peak_live_pages}))}' spectator-admission-comparison.json
```

Read `wall_us` as the critical path for the lane and `summed_cell_us` as
work across all cells. Parallel cell intervals can overlap. Compare both
measures and the phase sums before choosing between candidate optimizations.
[#634](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/634)

## Chromium transport lane balance

In grouped run 46196900734, `recording-asymmetric` took 72 seconds on Godot
4.3 and 95 seconds on 4.7.2.
The 4.7.2 `mixed` witness step took 238 seconds. Moving `recording-asymmetric`
to `clean` packs it with two three-page labels. Moving `peer-drop-room-after-drop`
to `mixed` pairs it with the four-page overlap witness. The two new waves peak
at eight and seven live pages. [Grouped run](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46196900734)

One local comparison per pin used the same pinned server, Chromium pair,
editor, export templates and six CPUs on an arm64 development host. The
4.3 control ran first, and the 4.7.2 candidate ran first. For each lane, run the
browser witness with `--offline --version <pin>` and
the `--label` values in `qualification_transport.py` before and after the swap.
Measure each invocation through receipt publication. [Browser witness command](../signalfish-webrtc.md)

| Godot | Clean before | Mixed before | Clean after | Mixed after |
| --- | ---: | ---: | ---: | ---: |
| 4.3 | 100.6 s | 131.8 s | 76.4 s | 78.1 s |
| 4.7.2 | 63.4 s | 90.2 s | 77.9 s | 71.2 s |

Each pair ran ten labels and sixteen rooms. The receipts agree on the pinned
source and tool inventories, canonical recording bytes, and 24 mutation
diagnostics. Both new waves passed on a shared two-CPU mask. The local
timings include setup and host variation. Hosted latency and runner cost
use a separate measurement window under #451.

## Negative-control job deadline

The negative-control job has a 15-minute outer deadline for setup, both complete
Python suites and cleanup. Each subprocess keeps its existing watchdog.

Run [40586724579](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/40586724579)
exceeded the former 10-minute deadline on 2026-10-27. The reference suite passed
all 222 tests with nine skips in 559.091 seconds. The oracle suite then passed
all 95 tests in 45.952 seconds before the runner reported cancellation.
Their combined execution took 605.043 seconds before setup and cleanup.

The same job passed in 9m51s in run
[40581746832](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/40581746832),
leaving only nine seconds of the former budget. The 15-minute deadline adds
about five minutes for runtime variation and preparation. Both suite commands,
case inventories, assertions and inner watchdogs remain unchanged.

## Ownership job deadline

The ownership matrix has a 45-minute job deadline. This includes tool and operating
system preparation, native execution, browser execution and teardown. Case watchdogs,
partition inventories, repetitions and negative controls retain their own bounds.

Main run [40562144174](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/40562144174)
cancelled its Godot 4.3 Firefox positive part 1 job at the former 30-minute limit.
The job started at 18:40:27 UTC on 2026-10-27; verification could only start at
18:51:28. The same verification step passed in 20m14s in candidate run
[40556289538](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/40556289538),
whose browser/OS preparation took 31 seconds. Combining the observed main startup
with the passing verification duration needs 31m15s before final cleanup.
The wider job budget preserves the full workload and permits that measured cold
preparation without cancelling a valid verification run.

## Ubuntu package mirror selection

The hosted runner uses `mirror+file:/etc/apt/apt-mirrors.txt`; its
[provisioning script](https://github.com/actions/runner-images/blob/main/images/ubuntu/scripts/build/configure-apt-sources.sh)
gives the Azure HTTP mirror priority over the configured Ubuntu HTTPS alternatives.
APT's [mirror transport](https://manpages.ubuntu.com/manpages/noble/man1/apt-transport-mirror.1.html)
uses those priorities and fails over after acquisition errors.

Run [40571093291](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/40571093291)
later cancelled its Godot 4.7.2 Firefox negative part 2 job at 45 minutes while
APT still retried Azure repository indexes. Verification never started.
The earlier run fetched only 17.7 MB in 9m35s at 30.8 kB/s from that mirror.

Every reference job that installs Ubuntu packages now prepares the existing
mirror list before its first APT operation. Preparation removes only the Azure
entry, retains the configured HTTPS archive/security alternatives, and leaves
source suites, components and `Signed-By` settings unchanged. It refuses missing
references or alternatives before editing and preserves the mirror file mode.
Package signature and checksum authentication remain enabled.

## Measured baseline scope

This table records the measured baseline and names the dominant browser work.
The Firefox page pairing is the first page-work reduction that keeps every
gate. Remaining browser work and the original summed-time target belong to
[#148](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/148).

## Native-only oracle setup

The `oracles` legs run native Godot smoke, Rust/Godot comparisons and Java model
checks. Node and Playwright setup now run only on the `suites` legs, which own
the exported Chromium probes. All native, differential and model commands remain.

In main run [41496019984](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/41496019984),
the unused Node/browser setup took 5+16 seconds for 4.3 and 5+14 seconds for
4.7.2: 40 seconds of summed setup work. This measures removed work, not an
observed reduction in overall workflow time. The broader browser-room savings
remain open in #148.


## Earlier ownership wall-time partition

Run [41394927982](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/41394927982)
qualified main `1e4f96f161430e7c400ea4764c325f4e23e589b0` on 2026-11-02.
Its 22 jobs summed to 211m58s and the workflow took 24m55s. This expanded
inventory is not comparable with the pre-sharding 69m20s total that run
`39539697986` recorded.

| Chromium ownership pin | Job time | Verification step |
| --- | --- | --- |
| 4.7.2 | 24m52s | 23m55s |
| 4.3 | 18m23s | 17m37s |

The Chromium ownership matrix now uses the existing suite parts 1 and 2 on
each engine pin. Each part still runs native and exported Web execution,
negative and positive controls, and the unchanged repetitions. Their exact
union contains every declared suite/case; only the alias control is repeated.
Distinct job and artifact names preserve each part's evidence. The spectator
origin check stays once on Chromium 4.3 part 1.

This targets wall time by running smaller inventories concurrently. It repeats
setup and export work, so summed runner time can increase.

Main run [41530525492](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/41530525492)
qualified the partitioned inventory at `ab95f187a1e355da523c5e9a71172a02b627c655`.
Chromium 4.3 parts 1/2 took 16m16s/9m46s; 4.7.2 parts 1/2 took 14m32s/7m32s.
The longest ownership job was 16m16s, compared with 24m52s in the earlier run.
These are observed job times across changing inventories, not a controlled speedup measurement.
All 24 jobs summed to 233m58s. The expanded inventory is not comparable with the original 66-minute target.
Reducing total work without removing coverage remains tracked in #148.

## Measured negative control: stat-keyed digest reuse is unsound

The Reference negative-control suite was profiled per module on a warm
arm64 devcontainer (session 158, PR #332 investigation). One module,
`test_ownership_probes`, took 473s of the 520s serial suite. cProfile on its
slowest case attributed most of that to 501,959 `hashlib.file_digest` calls
from `tool_inventory` (2,517 calls) and `signalfish_probe.inventory`
(1,650 calls): every native/browser boundary re-walks and re-hashes the
staged project and the Playwright `node_modules` trees.

A digest memo keyed by each file's stat identity was implemented and
measured at 2.2x (`make test-reference` 8m39s to 3m53s; the slowest cases
79.8s to 14.4s), then removed because it is not sound for this evidence
contract. Measured on the devcontainer filesystem:

- `st_mtime_ns` and `st_ctime_ns` are jiffy-quantized (about 1ms), so a
  same-size rewrite within the same jiffy keeps the previous key.
- Deleting and recreating a file immediately reuses the inode, so `st_ino`
  does not distinguish re-creation either.

Two existing controls do exactly that and failed with the memo
(`test_signalfish_webrtc_probe`'s same-size editor-metadata rewrite failed
6 of 8 isolated runs; `test_fetch`'s same-size `prepare_zip` repair control
failed under load). Serving a stale digest would let a receipt publish
boundary evidence that no re-read supports. Boundary verification must
therefore read every byte at every boundary; the per-boundary hashing cost
of the negative-control suite and the real ownership jobs is contractual.

The `os.scandir` enumeration change from the same investigation is kept:
it lists the identical entry set as `sorted(root.rglob('*'))` without
following symlinks, and it fails closed with `OSError` where `rglob`
silently skipped an unreadable directory, so repeated inventories cannot
report a vacuously incomplete membership as evidence.

Remaining reduction levers are gate changes or runner changes: removing a
redundant boundary check, or running browser rooms concurrently. The
process-parallel negative-control runner landed separately: each
`test_*.py` file now executes in its own fresh interpreter under a bounded
worker pool with fail-closed aggregation (`scripts/parallel_unittests.py`,
wired into `make test-reference`), so per-file cases, seeds, receipts and
skips are unchanged while no file waits behind another. The ownership
rejection suite was split along its existing concern boundaries into
`test_ownership_phase_selection`, `test_ownership_full_inventories`,
`test_ownership_mutation_identity` and `test_ownership_rejection_diagnosis`
(51 methods preserved by name; the shared rejected-run fixture moved to
`ownership_rejection_fixture.py`). Measured on this devcontainer, warm and
otherwise idle: sequential `unittest discover` 8m49.0s (299 cases, 10
skips); parallel runner 3m21.0s, 36 files, 0 failed, 0 missing. The
critical path is now the slowest single file (about 202s), so further
wall reduction requires gate changes, not scheduling.

## Native-wave overlap in the ownership jobs

The ownership witness ran its native suites one engine process at a time: 49
suites per phase per part, twice per Chromium job and once per Firefox job.
The per-suite shape is unchanged — one fresh engine process per suite, both
in-process repetitions and the 180-second watchdog — but the wave now runs
those processes concurrently (bounded by host capacity: four workers on an
idle host, serial when another owner holds it) and joins every suite before
the run continues. Browser pages stay serial because they need a responsive
host. The staged project and the editor are verified once before the wave and
after every suite, so a mutation during any suite is still caught; the
rejection names the first failing suite in suite order, and every suite's log
survives.

Measured on this devcontainer, warm and otherwise idle, the native-only 4.3
part-1 witness (both phases, no browser) fell from 9m41.0s serial to 2m38.4s
under the wave with identical receipts (passed, same inventory, same sources).
The per-suite repeated-inventory cost also dropped: the boundary inventory now
scans each directory once with cached entry types instead of re-statting every
member through pathlib, with identical membership, symlink rejection and
fail-closed unreadable-directory behavior (`test_signalfish_probe` covers all
three).

Runner evidence for the wave, from public run records. Before: main run
[42457452576](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/42457452576)
(`25edd524d77b0099c114cf932d52b9cc1dc490f0f`) took 18m04s of wall time and its
jobs summed to 235m56s; its longest job was the Chromium 4.3 part-1 ownership
job at 18m00s. After: the branch run
[42510871354](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/42510871354)
of the same inventory took 13m54s of wall time, 215m21s summed, all 24 jobs
green; the four Chromium ownership jobs took 10m59s/11m06s (4.3 parts 1/2) and
12m04s/11m14s (4.7.2 parts 1/2), against 18m00s/13m48s and 14m41s/11m29s
before. The Firefox ownership jobs moved within their observed run-to-run
variance (for example 4.7.2 positive part 1 fell 12m35s → 9m10s while 4.3
positive part 1 rose 11m31s → 13m53s), and the new wall critical path is the
Firefox 4.3 positive part-1 job at 13m53s. These are single-run comparisons of
changing trees, not a noise-controlled per-job benchmark; the controlled
causal measurement is the same-tree local witness above.

## Parallel oracle launchers and per-phase Chromium ownership jobs

The oracles leg ran its six upstream comparison launchers strictly serially:
the "Compare actual upstream and Godot traces" step took 592s of the 677s
Godot 4.3 oracles job in run 42521796675. `scripts/oracle/parallel_launchers.py`
now runs them in bounded parallel subprocesses (longest first, default
`min(4, cpus)` workers, fail-closed aggregation, join-all, per-launcher logs).
The launcher receipts are unchanged: each launcher keeps its own interpreter,
output directory and receipt, and the shared pinned cargo target stays correct
under cargo's own build lock. The runner provisions the pinned Rust toolchain
once before the pool, because six concurrent rustup installations on a cold
cache raced on the same partial downloads (first branch run 42529928519).

The Chromium ownership jobs each ran `--phase both` (two full phases serially
in one job), which made them the wall critical path. The matrix now declares
negative and positive jobs per version and suite part, matching the Firefox
shape: 12 ownership jobs become 16 and the workflow 24 becomes 28. This
repeats per-job setup (~32s per job) while cutting the per-job verification.

Branch run [42530683579](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/42530683579)
(head `b16e5a8`, all 28 checks green) against the 24-job main run 42521796675
(`081c7ad`, all 24 jobs green):

| Job group | Before | After |
| --- | --- | --- |
| Godot 4.3 oracles | 11m17s | 5m36s |
| Godot 4.7.2 oracles | 10m47s | 5m25s |
| Chromium ownership 4.3 part 1 | 14m03s | 7m31s / 6m06s (positive/negative) |
| Chromium ownership 4.3 part 2 | 11m39s | 5m29s / 4m12s (positive/negative) |
| Chromium ownership 4.7.2 part 1 | 11m59s | 4m49s / 6m13s (positive/negative) |
| Chromium ownership 4.7.2 part 2 | 9m29s | 5m52s / 5m43s (positive/negative) |
| Workflow wall | 14m03s | 13m01s |
| Summed job time | 207m48s | ~198m |

The oracles step fell to about 250s because the four shorter launchers now
overlap the p2p launcher instead of running before it; the local controlled
measurement (same tree, warm target, idle) is 445.7s serial → 278.0s parallel.
The wall gain is smaller than the ownership job gain because the Firefox
ownership jobs moved within their documented run-to-run variance (4.3 positive
part 2 took 12m39s here against 10m20s in the earlier main run, and became the
critical path). These are single-run comparisons of changing trees, not a
noise-controlled benchmark; the per-job table remains the comparison point.

## Historical 24-job baseline and the parallel oracle suite

Run [42443776980](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/42443776980)
qualified main `5118de2405a2c440ff1db661319ac90f84025f17` on 2026-11-08: all 24
jobs passed, the workflow took 18m04s of wall time and the jobs summed to
235m56s. Reproduce with:

```sh
gh api repos/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/42443776980/jobs --paginate \
  --jq '.jobs[] | [.name, .started_at, .completed_at] | @tsv'
```

Job times, longest first:

| Job | Wall time |
| --- | --- |
| Native and Chromium snapshot ownership 4.3 part 1 | 18m00s |
| Native and Chromium snapshot ownership 4.7.2 part 1 | 14m41s |
| Native and Chromium snapshot ownership 4.3 part 2 | 13m48s |
| Native and Firefox snapshot ownership 4.7.2 positive part 1 | 12m35s |
| Native and Firefox snapshot ownership 4.7.2 negative part 2 | 12m08s |
| Native and Firefox snapshot ownership 4.3 negative part 1 | 12m02s |
| Native and Firefox snapshot ownership 4.3 positive part 1 | 11m31s |
| Native and Chromium snapshot ownership 4.7.2 part 2 | 11m29s |
| Godot 4.3 and Chromium oracles | 11m11s |
| Native and Firefox snapshot ownership 4.3 positive part 2 | 11m07s |
| Native and Firefox snapshot ownership 4.3 negative part 2 | 10m40s |
| Native and Firefox snapshot ownership 4.7.2 positive part 2 | 10m24s |
| Native and Firefox snapshot ownership 4.7.2 negative part 1 | 10m01s |
| Godot 4.7.2 and Chromium suites | 9m44s |
| SignalFish relay and Chromium WebRTC 4.3 online | 9m43s |
| SignalFish relay and Chromium WebRTC 4.7.2 online | 9m15s |
| Godot 4.3 and Chromium suites | 7m56s |
| Godot 4.7.2 and Chromium oracles | 7m38s |
| SignalFish relay and Chromium WebRTC 4.3 direct | 6m39s |
| Reference negative controls | 6m39s |
| SignalFish relay and Chromium WebRTC 4.7.2 mixed | 6m00s |
| SignalFish relay and Chromium WebRTC 4.7.2 direct | 5m33s |
| SignalFish relay and Chromium WebRTC 4.3 mixed | 5m15s |
| Pinned Rust reference | 1m57s |

The wall-time critical path is no longer a browser room job: it is the
ownership 4.3 part 1 verification step ("Verify integer encoding, snapshot
ownership and byte sessions", 17m12s of its 18m00s). The twelve ownership
jobs hold twelve of the thirteen longest positions; only the Godot 4.3
oracles job (11m11s, ninth) interrupts the run. The longest SignalFish
browser job (4.3 online, 9m43s) sits in the middle of the pack. The original
66-minute summed target predates this expanded 24-job inventory and is no
longer comparable with it.

The negative-controls job shows the landed scheduling levers. #333's
process-parallel runner took the `make test-reference` step from 10m34s (run
42432613366, 01:04:19Z–01:14:53Z) to 5m12s (this run, 03:41:42Z–03:46:54Z) on
the identical 299-case inventory; the whole job fell from 11m49s to 6m39s.
Within the same
job, `make test-oracle` was still one serial `unittest discover` process (its
step took 1m21s in this run). It
now uses the same parallel runner. Local measurement on this devcontainer,
warm and otherwise idle: 16 files, 120 cases, serial wall 63.0s, parallel
wall 41.6s (summed process time 74.2s; the critical path is `test_replay.py`
at 41.6s). Flipping it exposed a real fragility first: `make test-oracle`
passed single-process only because `test_engine.py` alphabetically imports
before the other files and mutates `sys.path` as a side effect, which let
their transitive `scripts/reference` imports resolve. `handshake_formal.py`
now inserts that path itself, so every oracle test file is import-order
independent and per-file subprocess isolation is sound.

## Historical 28-job baseline and the whole-inventory shard jobs

Run [42543205499](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/42543205499)
qualified main `488f6c101ab7a19b22f5a7d9489b16f5a7808826` on 2026-11-09: all 28
jobs passed, the workflow took 13m00s of wall time and the jobs summed to
204m17s (12,257s). The five longest jobs:

| Job | Wall time |
| --- | --- |
| Godot 4.3 and Chromium suites | 12m56s |
| Native and Firefox snapshot ownership 4.7.2 positive part 1 | 11m44s |
| Native and Firefox snapshot ownership 4.3 negative part 2 | 11m11s |
| Native and Firefox snapshot ownership 4.3 negative part 1 | 10m19s |
| Native and Firefox snapshot ownership 4.7.2 negative part 2 | 9m39s |

The critical path moved back to the Godot suites job: its
"Verify runner failure controls and fresh-process suites" step took 11m54s,
of which the whole-inventory unit run owns about 9 minutes (01:02:41–01:11:39
in the job log). The step-level receipt (`tests/durations.json` in the
uploaded artifact) measures the unit inventory at 1,060.8s of summed suite
time per fresh-process run; the two contractual repetitions over four parallel
workers make the wave exactly CPU-bound (2,121.6s of shard wall over 538s
wall is 3.94 of 4 workers). More workers on the same 4-vCPU runner cannot
shorten it; only a second runner can.

The same levers apply to the ownership witness: its 97-suite inventory is
split into two interleaved parts per phase, so a 25-suite part still owns a
whole serial share of both the native wave and the serial browser pages. Four
interleaved parts keep the browser pages balanced (25/25/25/25 suites,
149–174 cases per part over the current 97-suite inventory).

The scheduling change that follows from these two measurements splits the
unit inventory across two same-tree jobs (`run_godot_tests.py --shard 1of2`
and `--shard 2of2`, whose name interleave tiles the discovered inventory
exactly once) and splits the ownership parts from two to four per phase. The
workflow-contract tests keep the shard union and the ownership part union
equal to the declared inventories, so no gate moves with the schedule.

## Historical 48-job baseline and the shard jobs

PR #338's candidate run
[42553118792](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/42553118792)
(2026-11-09): all 48 Reference Baseline jobs passed (plus the Devcontainer
Verify and harness workflows), the workflow took 10m38s of wall time and the
jobs summed to 242m59s (14,579s). Same-tree scheduling comparison with the
28-job run above:

| Job family | Before (28 jobs) | After (48 jobs) |
| --- | --- | --- |
| Workflow wall | 13m00s | 10m38s |
| Godot 4.3 suites family | 12m56s (one job) | suites 2m30s, tests-1of2 3m54s, tests-2of2 4m00s |
| Godot 4.7.2 suites family | 6m29s (one job) | suites 2m02s, tests-1of2 3m54s, tests-2of2 4m36s |
| Chromium ownership 4.3 (longest part) | 8m52s | 6m27s |
| Chromium ownership 4.7.2 (longest part) | 6m37s | 4m14s |
| Firefox ownership 4.3 (longest part) | 11m11s | 8m34s |
| Firefox ownership 4.7.2 (longest part) | 11m44s | 6m05s |
| Summed job time | 204m17s | 242m59s |

The former critical-path family (the 4.3 suites job) fell by 69 percent;
the longest Firefox 4.3 part fell by 23 percent and the longest Firefox
4.7.2 part by 48 percent; every workflow-level check still runs, with the
same rooms, receipts and inventories. The wall gain is bounded by the
untouched SignalFish online job, which itself moved from 8m31s in the
baseline run to 10m35s in this run — the run-to-run variance that earlier
sections document. The summed
job time grew 19 percent because 20 more jobs each repeat checkout and
tool setup, the same wall-versus-compute trade the per-phase ownership
split already accepted. These are single-run comparisons of changing
trees, not noise-controlled benchmarks.

Reproduce the table from the public run records:

```sh
gh api repos/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/42553118792/jobs --paginate \
  --jq '.jobs[] | [.name, .started_at, .completed_at] | @tsv'
```

The remaining levers are unchanged: the online Signalfish job's twelve
serial spectator probes and the suites job's remaining serial probe
commands, with the #104 runner-contention budget for any concurrent
browser work.

## Firefox witness axis

The transport witness matrix qualified the Chromium pair only; #104's
eight-player Firefox rooms had failed hosted CI under runner CPU starvation
(peers stalled at frames 29–30 of 40 against the 239-second progress
deadline; session 025's bounded two-CPU control measured 317.38s to that
failure). The shipped service batch stops an idle route after one round
(#143), so an idle rendered turn performs one transport poll instead of
eight, and the bounded-runner qualification was rerun on this devcontainer
with the whole launcher pinned to `taskset -c 0,1` under one Xvfb display:

| Bound-runner clean label (rooms 2/4/8, Firefox pair) | Result |
| --- | --- |
| Godot 4.3, idle-stopping service batch (current source) | passed in 57s; every 8-player peer confirmed through frame 38 with 38 canonical comparisons |
| Godot 4.7.2, idle-stopping service batch (current source) | passed in 59s; same canonical coverage |
| Previous schedule (forced eight rounds per turn) | rejected before any room: the clock gate reports "every readiness turn services the still-live endpoints" |

The forced-schedule control cannot run the rooms without weakening the
pinned clock gate, so the historical bounded-runner measurement above stays
the previous-schedule number; the hosted runs bind their own source-bound
receipts per pair. The matrix adds four Firefox witness jobs (direct and
mixed label sets, both engine pins) that run the same rooms as the
Chromium pair under `xvfb-run` with the pinned Firefox installation;
Chromium jobs keep their names, labels, receipts and artifacts. The
chromium-firefox pair stays out of the matrix: its hosted 8-player rooms
fail ICE setup deterministically (every peer reports "ICE failed, add a
STUN server" against the absolute setup deadline) in Reference run
`42763413592`, the same failure class session 025 recorded for the mixed
jobs; that cross-browser setup gap remains tracked in #104.

## Tiered workflows (2026-11-15)

Every push used to trigger this entire workflow. Over 2026-11-09..14 the
workflow ran 100 times in six days and 25 of those runs failed, at roughly
243 minutes of summed job time per run (52 jobs — 32 ownership parts, eight
Godot legs, ten SignalFish legs, the negative controls and the pinned Rust
reference — at ~10.6 minutes wall) — about
400 runner-hours a week for roughly five sessions of work, with every infra
flake (APT mirrors, hosted-runner starvation) blocking a session's merge on
the full matrix. The same window showed sessions polling CI 10-27 times per
gate and re-verifying the whole inventory locally before pushing, on top of
the CI run that then repeated it.

The tier split moved Firefox and the Java models to nightly. The merge queue introduced
in #368 subsequently made full Chromium qualification a prerequisite for every merge.
The current Gate calls Reference Baseline on the merge-group candidate. Its four stable
checks and the Qualification summary report on that SHA. The queue uses squash merges,
HEADGREEN grouping and a 30-minute check-response timeout.

See [iteration measurements](iteration.md) for the current entry points, end-to-end
timing baseline and acceptance procedure. The tables above are historical measurements
of the workloads and job shapes identified in each section.
