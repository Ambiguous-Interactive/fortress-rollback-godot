# Session hot path measurement

This report records the native and browser baselines for
[issue 24](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/24)
and the copy optimizations selected by the earlier comparisons for
[issue 43](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/43).
The [developer journey scorecard](../user-journeys.md#performance-scorecard)
publishes the current p50 table and refresh cadence. Run
`make product-scorecard GODOT=<editor>` to refresh the onboarding and hot-path
JSON receipts; the nightly model job records the same scorecard on both pinned
engines.
It covers steady-frame and rollback costs, snapshot save and load, request
and event storage, transport, and codec work. The
[input queue study](input-queue-performance.md) records the separate
queue and representation comparisons.

`FortressSnapshotWriter.write_bytes()` copied the caller's bytes into the
writer's buffer one interpreted step per byte, and the writer reserved its whole
capacity before the first write. The new path appends the caller's bytes with
one native buffer append and keeps the capacity as a bound instead of a
reservation. The written bytes, the sticky overflow behavior and the
caller-owned copy are unchanged.

`FortressSnapshotReader.read_into()` copied a restored snapshot one interpreted
step per byte. The successful path now clears the caller-owned destination and
appends one native slice; the failed path still preserves the destination and
cursor, and the sticky underflow behavior is unchanged.

## Reproduce

Run from the repository root with each desired engine executable:

```sh
make hot-path-probes GODOT=godot
make hot-path-probes GODOT=.cache/reference/editors/4.3/Godot_v4.3-stable_linux.arm64
```

The [benchmark](../../scripts/benchmark_session_hot_path.gd) prints one JSON
object with the engine, the workload shape and, for every workload, the p50,
p95, p99, minimum, maximum and a canonical checksum. The snapshot workload
also measures an embedded control that keeps the previous per-byte copy, in the
same process, so the two candidates see the same machine state.

The benchmark compares its checksums with the published baseline and fails
when they differ. A changed checksum means the simulated result changed, which
is a reviewed change and not a benchmark repair.

## Workloads

| Workload | What it measures | Shape |
| --- | --- | --- |
| `driver` | The public driver: local sample, ordered callbacks, completion notification guards and result metadata | Same confirmed inputs and 4 KiB state as `steady`, 400 frames, 15 samples |
| `steady` | A whole session frame: local sample, confirmed remote samples, the ordered save and advance requests, the game's own save and the input view | 4 KiB game state, one local player, 400 frames, 15 samples |
| `rollback` | The same session with the remote inputs one window late, so every correction loads a snapshot and resimulates the prediction window | 8-frame window, 400 frames, 15 samples |
| `snapshot` | One snapshot write: the production writer against the previous per-byte control | 4 KiB payload, 400 writes, 15 samples |
| `snapshot_read` | One snapshot read into caller-owned storage: the production reader against the previous per-byte control | 4 KiB payload, 400 reads, 15 samples |
| `codec` | One protocol input packet: encode plus decode, with every player's input and status | 1-byte inputs, 400 packets, 15 samples |

The session is configured exactly as a peer session: eight prediction frames,
no check distance, a nine-slot history, checksums enabled and one local player.
The game saves a 4 KiB state, restores it byte for byte and reads the frame
inputs, which is the shape of a real client's per-frame work.

The session predicts eight frames ahead of the last confirmed frame, so the
deepest correction it can reach rewinds seven frames. The benchmark fails
unless the run corrects the window that often.

Every workload accumulates a canonical checksum. The steady and rollback
checksums cover the applied input bytes and statuses of every simulated frame,
the snapshot checksum covers every written byte, the snapshot-read checksum
covers every read byte, and the codec checksum covers every decoded input byte.
The checksums are identical before and after the change, on both pinned engines,
so the faster path simulates exactly the same match.

## Results

All times are microseconds per iteration. The `steady`, `rollback` and `codec`
rows are per frame or per packet; the `snapshot` row is per 4 KiB write.

| Engine | Players | Steady p50 | Steady p95 | Rollback p50 | Codec p50 |
| --- | --- | --- | --- | --- | --- |
| 4.7.2 | 2 | 88.7 → 31.7 | 94.8 → 36.3 | 146.7 → 51.7 | 25.9 → 26.4 |
| 4.7.2 | 4 | 102.6 → 44.6 | 104.9 → 45.6 | 165.0 → 67.2 | 29.3 → 29.5 |
| 4.7.2 | 8 | 124.6 → 68.5 | 129.4 → 72.8 | 212.4 → 99.8 | 38.5 → 37.0 |
| 4.3 | 2 | 157.8 → 69.3 | 160.9 → 146.3 | 286.6 → 118.1 | 33.7 → 30.6 |
| 4.3 | 4 | 178.4 → 62.7 | 184.8 → 66.2 | 292.9 → 98.5 | 36.7 → 35.2 |
| 4.3 | 8 | 233.5 → 88.2 | 299.3 → 93.4 | 328.8 → 133.4 | 45.1 → 44.0 |

The snapshot write does not depend on the player count, so it is measured once:

| Engine | Snapshot p50 | Snapshot p95 | Control p50 (previous copy) |
| --- | --- | --- | --- |
| 4.7.2 | 58.3 → 2.9 | 60.4 → 3.3 | 57.9 |
| 4.3 | 122.8 → 10.0 | 183.9 → 13.2 | 118.9 |

The snapshot read is measured with the same 4 KiB payload and 400 reads:

| Engine | Snapshot read p50 | Snapshot read p95 | Control p50 (previous copy) |
| --- | --- | --- | --- |
| 4.7.2 | 59.0 → 4.4 | 61.7 → 5.0 | 59.0 |
| 4.3 | 112.7 → 11.7 | 126.3 → 12.8 | 112.7 |

The read control was measured on the same host in the same process. Samples
alternate which reader runs first, and the report keeps each pair of raw
timings, so the control does not always run against the production run's
heap state. The production path is about 13 times faster on 4.7.2 because one
native slice replaces one interpreted step per byte. Read p50 and p95 are the
per-read values divided from the 400-read workload.

The snapshot write is the dominant cost of the steady frame with a 4 KiB state:
it was about two thirds of the frame before the change. After the change the
steady frame costs about a third of its previous value for 2 and 4 players and
about half for 8 players, because the per-frame input view, the request
bookkeeping and the game's own read of the frame inputs are now the larger
share. The codec is unchanged, as expected: it never used a per-byte loop.

The rollback workload improves less, because a correction resimulates seven
frames and each resimulated frame saves a snapshot of the same size.

Measurements were collected on Linux 6.12.76, ARM64, 16 CPU cores; the exact
CPU model is unavailable. There is no warmup, and the first timed sample is
kept with the others. Fifteen samples support a p50 and an approximate p95;
the p99 is reported for completeness and is not a reliable estimate. The
minimum and maximum columns of the raw output show the observed spread, which
reaches about 30 percent of the median on a shared machine. These figures
describe this host and are not a performance guarantee.

## Storage and allocation statements

The writer no longer reserves its capacity before the first write, so its own
storage is the bytes actually written rather than the configured maximum. The
capacity still bounds the writer, and an overflowing write is still rejected
before anything is copied. The new path allocates one buffer per append, where
the previous path allocated one buffer per save; this is a native allocation
per write, not a claim of zero allocation. The reader keeps its caller-owned
destination and copies through one native slice; it does not retain the restored
bytes beyond that destination. The history slot, its checksum and its tags are
unchanged, and the configured storage budget still covers the session's reserved
payload. These timing comparisons establish copy behavior and latency for the
declared workloads.

## Regression budget

On the reference host, a steady frame with a 4 KiB state costs about 31 to 56
microseconds for 2 and 4 players and about 61 to 82 microseconds for 8 players,
with an observed spread of up to about 30 percent of the median. A change that
raises the steady p50 above twice the measured median on the same hardware is
worth investigating. The snapshot-read p50 target is under twice the measured
4.4 microseconds on the same hardware. The budget is deliberately not a CI
gate: portable CI must not fail on an unstable timing threshold, and the browser
matrix measures a different workload.

## Correctness and source identity

The snapshot ownership, overflow, sticky-error, expiry and copy cases in
`tests/unit/test_snapshot_history.gd` cover the changed write path, and the
driver, rollback, replay and spectator suites cover the sessions that use it.
The complete unit category passes twice in fresh processes on Godot 4.7.2, and
the immutable native and Chromium ownership matrix covers the same suites on
both pinned engines.

| Source | SHA-256 |
| --- | --- |
| `addons/fortress_rollback/core/snapshot_writer.gd` | `eead54ea8f14c8e3c6cf3d99965731d629ea0a2bff7dd69e0a6796e9ed6152a3` |
| `scripts/benchmark_session_hot_path.gd` | `f526edb8d652049428ff9f2f034e8cbacdf258c30d9517df41f3dc1d16c49a25` |
| `tests/unit/test_snapshot_history.gd` | `964f680eb51be6899f5d970008c26132d4b6aa2dfd1996de3a405549547a20e6` |
| `tests/unit/test_scenario_runner.gd` | `d738f21a70c2a691af1f45ce7828844a98ad85904f66d947a59368be5ec1d219` |

Matching benchmark checksums before and after the change:

| Workload | Players | Checksum |
| --- | --- | --- |
| snapshot | - | 4150103641047209673 |
| steady | 2 | 1276642125363926553 |
| steady | 4 | 193693954048565353 |
| steady | 8 | 167760427949277961 |
| rollback | 2 | 804470947006420549 |
| rollback | 4 | 8216305103245225058 |
| rollback | 8 | 7771464832153107854 |
| codec | 2 | 1009799064992073792 |
| codec | 4 | 5039977378390133760 |
| codec | 8 | 8583044641210005760 |


## Confirmation receipt reads in eight-player sessions

Issue [223](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/223)
compares the unchanged eight-player driver/expert parity case at seed 1701.
Both repetitions retain all 21,685 assertions, encoded traffic comparisons,
callback/status checks and independently reconstructed canonical boundaries.
The baseline is `7363ecd18a52f4eeffe5e3b3b477ef4d5e72e42b`.

Firefox 142.0.1 with Godot 4.3 on Linux arm64 measured:

| Receipt observation | Complete case time |
| --- | --- |
| Full endpoint status per slot and endpoint | 377.893 seconds |
| One receipt-bank snapshot per endpoint per fold | 173.597 seconds |
| Internal scalar receipt-frame read | 141.557 seconds |

Delivery accounted for about 89 percent of the original case. Each eight-player
confirmation fold made 49 complete owned endpoint snapshots to read 49 integers.
The scalar read preserves each observation's timing and avoids copying retained
packet/input history. Public diagnostic snapshots keep their existing ownership.
The scalar-only source-bound batch still lacked sufficient margin under the
180-second page deadline. The final implementation also reads running and failure
state, local submission position and timing scalars without copying endpoint
histories. Acceptance keeps the original 180-second
page and 240-second process limits; no assertion, case or repeat is removed.

These are workload measurements, not live-game frame-rate or transport claims.
Run the complete source-bound acceptance with
`xvfb-run -a python3 scripts/reference/ownership_probes.py --web --browser firefox`.
The deterministic parity suite and both browser controls remain required on both
engine pins; the extended diagnostic budget used to measure the old slow case
never changes acceptance deadlines.


### Remaining confirmation and handshake observations

A second seed-1701 comparison at `10e9550d193f4af2cb2cdd4d9ffedc0f90095207`
measures the same two-repeat eight-player case with detailed receive timers.
All variants have exactly equal complete result records and 21,685 assertions per repetition.

| Variant | Firefox 4.3 case time |
| --- | --- |
| Current scalar-read baseline | 81.959 seconds |
| Narrower transaction bank copying | 81.871 seconds |
| Active endpoints gathered once per confirmation fold | 68.578 seconds |
| Handshake scalar predicates | 78.885 seconds |
| Per-fold endpoints plus handshake predicates | 63.136 seconds |

The transaction change was rejected: its gain was immaterial, so deep transaction
copies and pressure rollback remain untouched. Gathering active endpoint references
once avoids repeated identity encoding and lookup within the callback-free fold.
It preserves slot order, endpoint order and current receipt reads; nothing is cached
across operations. Handshake predicates preserve public snapshot ownership and read
the same current state/mismatch scalars without allocating diagnostic dictionaries.
The combined change reduces case time by 23 percent in this scoped experiment.
Full native/browser acceptance remains required under the original deadlines.


## Driver completion status reuse

The driver used two complete status snapshots between the last ordered request
and result construction. No application callback runs between these reads.
Passing the first owned snapshot to result construction removes one status
allocation and one scan of the player queues from each completed batch.
The driver still reads status after completion handlers, so cancellation in a
handler retains its current terminal reason and failure metadata.

The `driver` workload measures ordinary completed steps for 2, 4 and 8 players.
It requires the existing expert `steady` checksum after every sample, rather
than introducing a second checksum baseline. Local sample objects are reused;
their frame changes between steps. Callback saves, input reads and ordinary
result allocations remain part of the measured work.

On this shared Linux ARM64 host, alternating the original driver at `341053b`
and the status-reuse driver produced these microseconds per completed step.
Each entry is the median of three runs' p50s, each containing 15 samples of
400 frames. Alternate the variants' order between runs to reduce order bias.
Use the same benchmark script and engine for both source variants.

| Engine | 2 players | 4 players | 8 players |
| --- | --- | --- | --- |
| 4.7.2 | 46.37 → 45.17 | 60.66 → 58.46 | 86.14 → 83.40 |
| 4.3 | 65.75 → 64.19 | 82.12 → 83.95 | 111.60 → 111.53 |

Godot 4.7.2 improved about 3–4 percent in this workload. Godot 4.3 did not
show a consistent timing improvement; the four-player median increased.
The removed allocation and queue scan are deterministic work reductions,
not a promise of faster frames on every host. These measurements cover native
steady steps, not browser performance, rollback bursts or total allocation counts.

### Byte-only step status reuse

`step_local()` passes its captured starting frame to the shared step operation.
Each status read creates an owned snapshot and walks the player queues. A
test session that counts calls to `status()` before delegating to the base
method measured four reads before the change and three after it on both pins.
The metadata-based `step()` measured three reads in both revisions. To repeat
the count, configure that session for two players with local slot zero, disable
sync-test and use check distance zero. Attach the benchmark's `DriverGame`.
Supply remote bytes `[1]` at frame zero and `[2]` at frame one. Drive each frame
with local bytes `[7]`, using `step_local(0, ...)` first and `step(1, ...)` with
`Driver.LocalInput.new(0, 1, ...)` second. Both calls must return `OK` and
advance one frame. Read the counter before any other status queries.

Run the existing benchmark on baseline `c3da483c` and the candidate with each
pinned editor. Use three fresh processes per checkout and alternate run order.

```sh
taskset -c 13 "$editor" --headless --path "$checkout" --script scripts/benchmark_session_hot_path.gd
```

Every `driver_local` sample advances 400 frames. Each roster reports 15
samples and checks the published expert checksum. The table shows the median
of the three process p50 values in microseconds per frame on a shared Linux
ARM64 host.

| Editor | 2 players | 4 players | 8 players |
| --- | ---: | ---: | ---: |
| 4.3 | 101.287 → 83.397 | 114.203 → 135.768 | 169.507 → 166.825 |
| 4.7.2 | 76.400 → 63.102 | 80.433 → 76.170 | 158.678 → 132.748 |

For process CPU time, save this launcher as `driver_workload.gd` under the
repository's scratch directory. It uses the same benchmark method and checksum
for 72,000 frames per process.

```gdscript
extends "res://scripts/benchmark_session_hot_path.gd"


func _initialize() -> void:
	var workloads: Array[Dictionary] = []
	for repetition: int in range(4):
		for players: int in PLAYER_COUNTS:
			var result: Dictionary = _driver(players, true)
			if result.get("checksum") != BASELINE.steady[players]:
				quit(1)
				return
			workloads.append(result)
	print(JSON.stringify({"workloads": workloads, "frames": 4 * PLAYER_COUNTS.size() * FRAMES * SAMPLES}))
	quit()
```

Set `workload` to the absolute path of that launcher and run one process per
checkout and editor. Run the baseline first on 4.3 and the candidate first on
4.7.2.

```sh
python3 - "$editor" "$checkout" "$workload" <<'PY'
import resource
import subprocess
import sys

editor, checkout, workload = sys.argv[1:]
before = resource.getrusage(resource.RUSAGE_CHILDREN)
result = subprocess.run(
    ["taskset", "-c", "12", editor, "--headless", "--path", checkout, "--script", workload],
    text=True, capture_output=True,
)
after = resource.getrusage(resource.RUSAGE_CHILDREN)
result.check_returncode()
print(result.stdout, end="")
cpu = (after.ru_utime - before.ru_utime) + (after.ru_stime - before.ru_stime)
print(f"Child CPU seconds {cpu:.6f}")
PY
```

Child CPU totals recorded with `getrusage(RUSAGE_CHILDREN)` were 10.498974 to
10.068471 seconds on 4.3 and 8.325176 to 7.674530 seconds on 4.7.2. These
measurements cover confirmed native steps. The four-player 4.3 wall time
increased on this host. The status-read count measures saved work per step.

### Driver request acknowledgements

The driver needs only the completion code after each callback. With a built-in
session it calls the shared acknowledgement directly. Custom session
overrides and expert calls still receive independently owned results.

```sh
python3 scripts/run_godot_tests.py --godot "$editor" --seed 1701 \
  --suite res://tests/unit/test_driver.gd --filter parity
```

In a scratch copy, instrumentation in the public acknowledgement counted
results for the built-in session on Godot 4.3 and 4.7.2. Frame 0 went from
two results to zero. The first rollback at frame 3 went from six to zero.
Across 14 steps the count went from 72 to zero. The parity case also checks
custom session dispatch and owned expert results. Ordered callbacks and
canonical snapshots agree on both paths.

## Local sample preflight

Peer preflight now validates supplied samples through the shared session validator.
It no longer creates an owned `InputResult` and copies retained bytes just to compare
them. Missing-slot checks in both driver paths use a private readiness code. Public
`scheduled_local_input()` results still own their bytes and survive later operations.
The peer also omits the status snapshot previously used only to validate sample frames.

Run `godot --headless --path . --script scripts/benchmark_session_hot_path.gd` on each
pinned engine. The `local_preflight` workload compares owned reads with scalar readiness
in the same process, for 2/4/8 local slots. Five samples each read every slot 10,000 times,
first before submission, then after actual session submission. Every returned code and
the declared work counts must match; missing retention and skipped reads fail the benchmark. These
measurements compare the two current read paths, not a whole-frame baseline.

On the shared Linux ARM64 host on 2026-10-29, eight-slot p50 microseconds per read were:

| Engine | Sample state | Owned read | Scalar readiness |
| --- | --- | --- | --- |
| 4.3 | Missing | 1.117 | 0.234 |
| 4.3 | Retained | 1.219 | 0.235 |
| 4.7.2 | Missing | 0.935 | 0.203 |
| 4.7.2 | Retained | 1.055 | 0.216 |

All three roster sizes show lower readiness cost on both pins. This measures only
availability checks; it does not establish whole-frame, network or browser speedups,
or total allocation counts. The existing driver/expert partial-publication and retained
retry cases separately compare encoded traffic, callbacks, original inputs and canonical
state through incomplete lists, conflicts, pressure and recovery. Ordinary driver
benchmark checksums remain equal to the published expert baseline.

## Native live memory

The [memory benchmark](../../scripts/benchmark_session_memory.gd) for
[issue 24](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/24)
tests whether live Godot-managed bytes stay stable after the queues have had
time to fill. The [upstream allocator contract review](../reference/pin-reviews/fortress-v6-evidence.md)
records why the Rust allocation tests need separate Godot evidence.

```sh
(
  set -eu
  for version in 4.3 4.7.2; do
    engine=".cache/reference/editors/$version/Godot_v$version-stable_linux.arm64"
    for repetition in 1 2; do
      "$engine" --headless --path . --script scripts/benchmark_session_memory.gd
    done
  done
)
```

Each process runs three fresh sessions per workload and player count. It reuses
the confirmed-frame and rollback schedules above, with input bytes generated
from the frame and player indices. Each run uses one-byte inputs, 4 KiB
snapshots, an eight-frame prediction window, nine snapshot slots, a 128-entry
input queue, and a 16 MiB payload budget. It samples after each frame from 128
through 400 and requires the published checksum and all 273 samples. The
rollback workload also requires a correction at the expected seven-frame depth.
The memory entry point samples the shared workloads in a separate process
from the timing benchmark.

The report includes the first, last, minimum, and maximum live bytes observed
in each run. Compare the values within each run because Godot includes the
process baseline and prior report rows. Its peak counter spans the process
lifetime and includes startup. The report captures both peak readings before
the control. These counters are available in debug builds. [Godot OS reference](https://docs.godotengine.org/en/4.4/classes/class_os.html)

The control grows a held byte array by 1 MiB, touches it, then frees it.
Both the growth and release must be visible in the live byte counter. For a
negative control, copy the script to a scratch directory and replace
`control.resize(MEMORY_CONTROL_BYTES)` with `control.resize(0)`. Pass the
scratch script path to `--script`. Both editors exit 1 with
`Godot static memory counter missed the retained buffer`. A separate scratch
copy that passes frame 256 as 257 to the sampler exits 1 on both engines with
`memory workload steady/2/1 did not reach its expected checksum and sample count`.

Both fresh-process repetitions on each pinned engine reported the expected
checksum and all 273 samples in each of the 18 rows. The table records the
observations for these workloads. The host ran Ubuntu 24.04 on Linux
7.0.14-linuxkit with 16 logical
Apple ARM64 CPUs. The guest reported the vendor and architecture and did
not expose an exact CPU model.

| Source | SHA-256 |
| --- | --- |
| `scripts/benchmark_session_memory.gd` | `d2d333f92d4b818b81630a4972bf00dd5bb2f01d7c2af6745ed838ce5204e218` |
| `scripts/benchmark_session_hot_path.gd` | `2cbd934b5ee7896b8430d2f80498e16f282ffb9d03689518cd9752a402764866` |

| Engine | Held buffer growth and release | Steady live spread | Rollback live spread | Last minus first, all rows | Process peak before / after |
| --- | ---: | ---: | ---: | ---: | ---: |
| 4.3 | 1,048,592 B each | 0 B | 1,580 B | 0 B | 36,687,830 / 36,687,830 B |
| 4.7.2 | 1,048,608 B each | 0 B | 1,380 B | 0 B | 46,180,003 / 46,180,003 B |

These runs provide bounded-memory evidence at frame boundaries for the
standard native debug workloads. The live counter can miss allocations
freed within a frame. The payload budget covers the session's reserved
storage. The expanded matrix below includes the wider profiles, request
and event inventory, and live transport.

## Chromium release timing

The launcher exports the production addon with the pinned single-threaded
Godot release template. It inherits the native steady and rollback workloads,
including the input schedule, game checksum work, final-frame check, and
rollback-depth check. Each sample covers 400 frames with one-byte inputs,
4 KiB snapshots, and an eight-frame prediction window.
[Web launcher](../../scripts/reference/session_benchmark.py) · [Web entry point](../../scripts/benchmark_session_web.gd)

```sh
python3 scripts/reference/session_benchmark.py --offline --output .cache/scratch/session-web-benchmark
```

This command uses the pinned archives and Playwright installation in
`.cache/reference`. The output directory must be new. Each engine runs two
fresh Chromium processes. Each process warms up each workload once, then
measures 15 fresh sessions and checks every result against the published
native checksum after the timer stops. The receipt includes each raw sample
and nearest-rank p50, p95, and p99 of the 400-frame duration. With 15
samples, p95 and p99 are both the maximum. Export, browser startup, and
percentile calculation are outside the timed scope. The launcher checks
each row independently against the native source and verifies
every exported file before and after each Chromium process.

The launcher also exports two controlled changes to the steady workload. One
skips the frame loop, and one changes each remote input byte. Both must exit
with the corresponding workload diagnostic and no timing rows.

Both engines passed on Ubuntu 24.04 arm64 with Linux 7.0.14-linuxkit and
16 logical CPUs. The runner used Chromium 156.0.8078.4 (revision 1248)
and Playwright 1.64.1. It printed the following output.

```text
4.3.stable.official.77dcf97d8: 2 Web runs, 6 workloads × 15 samples each; skipped and wrong input rejected
4.7.2.stable.official.ed1daf0bf: 2 Web runs, 6 workloads × 15 samples each; skipped and wrong input rejected
```

Each table cell reports p50 / p95 / p99 in microseconds for a complete
400-frame run. Runs are grouped by editor and provide a repeatability
baseline for each pin.

| Players | Workload | 4.3 run 1 | 4.3 run 2 | 4.7.2 run 1 | 4.7.2 run 2 |
| ---: | --- | ---: | ---: | ---: | ---: |
| 2 | steady | 21600 / 35399 / 35399 | 23900 / 39500 / 39500 | 17800 / 32300 / 32300 | 18900 / 42900 / 42900 |
| 2 | rollback | 34000 / 35400 / 35400 | 35500 / 43800 / 43800 | 27700 / 30300 / 30300 | 27400 / 46000 / 46000 |
| 4 | steady | 29800 / 30201 / 30201 | 32399 / 41099 / 41099 | 25400 / 27000 / 27000 | 26900 / 56000 / 56000 |
| 4 | rollback | 45800 / 47500 / 47500 | 48399 / 87599 / 87599 | 38900 / 42300 / 42300 | 38300 / 39500 / 39500 |
| 8 | steady | 47601 / 50301 / 50301 | 49000 / 54500 / 54500 | 40800 / 43900 / 43900 | 39200 / 40000 / 40000 |
| 8 | rollback | 69901 / 72301 / 72301 | 70801 / 72699 / 72699 | 58800 / 62400 / 62400 | 59800 / 67500 / 67500 |

Both controls exited 2 on each engine. The skipped control reported
`steady/2 run 0: the steady run did not reach the last frame`. The wrong-input
control reported `steady/2 run 0: checksum differs from the published baseline`.
Its checksum was `5908915757792389001` against the expected `1276642125363926553`.
The local receipt is
`.cache/scratch/session309-web-benchmark-verified/session-web-benchmark.json`
with SHA-256 `2d203c8fd80dbbcb7c3b37352e4d89515f4161f6c42a2b3f28c8f5225e1cac52`.

These results establish the first headless Chromium timing baseline. The
expanded runs below cover wider configurations and observe Wasm capacity.

## Native and Web workload matrix

The same workload runs on both Godot pins and in their stock single-threaded
Web release exports. Each profile measures 2, 4, and 8 players for 400 frames.
Every process warms each row once and saves 15 timed samples. The 15 samples
put both p95 and p99 at the maximum. Compare repeats within one environment
before interpreting a delta. The largest-window case must rewind 127 frames.
Inputs are generated from the frame and player numbers. The workload needs
no random seed.

| Profile | Input bytes per player | Snapshot bytes | Prediction window | Workloads |
| --- | ---: | ---: | ---: | --- |
| Standard | 1 | 4,096 | 8 | Steady, rollback |
| Confirmed | 4 | 64 | 0 | Steady |
| Wide | 32 | 32,768 | 128 | Steady, rollback |

The [independent projection](../../scripts/reference/test_session_benchmark.py)
folds original input bytes and statuses in applied order. It accounts for
neutral input before the first remote sample, repeat-last prediction, and
each retained replay. Each native and Web sample must match those checksums.
The deleted-frame and wrong-input exports remain failing controls.

The Wasm observer reads the stock engine's single linear memory after
startup and after each completed workload run. Its independent memory
control grows from 65,536 to 131,072 bytes. The host rejects incomplete,
unaligned, or decreasing observations. The report gives addressable
linear-memory capacity and its growth at workload boundaries. Native
debug memory readings give live Godot-managed bytes. Allocation call
counts and process RSS are outside both measurements.

```sh
python3 scripts/reference/session_benchmark.py --offline --browser chromium --output "$chromium_results"
xvfb-run -a python3 scripts/reference/session_benchmark.py --offline --browser firefox --output "$firefox_results"
xvfb-run -a python3 scripts/reference/session_benchmark.py --offline --browser webkit --output "$webkit_results"
```

Use fresh output paths. Headed browsers use Xvfb. For WebKit, install the
locked Playwright package and matching browser bundle as in the
[WebKit transport witness](../signalfish-webrtc.md). Use
`--browser-packages` for a separate locked package directory.

The native memory benchmark runs the same profiles with
`-- --all-profiles` after the script argument. It samples after the input
ring can fill and records request-plan high-water separately from timing.
The zero-window steady case holds one request. The standard and wide steady
cases hold two. Full-window correction holds 16 and 256 requests
respectively, including the load and current frame.

The native event benchmark times the public drain on a synchronized
two-player peer session. Its three cases start empty, hold an interruption
and resume at the two-event cap, or attempt another interruption at the cap.
The last case must return both original events plus one reserved terminal
event. Each drain verifies the exact event order and unchanged canonical
state. Each subsequent drain must be empty.

```sh
"$editor" --headless --path . --script scripts/benchmark_peer_events.gd
"$editor" --headless --path . --script scripts/benchmark_session_memory.gd -- --all-profiles
```

### Expanded timing and capacity results

Both pinned editors ran on Ubuntu 24.04 ARM64 with 16 logical Apple CPUs.
Chromium was 156.0.8078.4, Firefox was 157.0, and WebKit was 27.2
(WebKitGTK 2.55.0). The runs at `734afb9d` printed this result for
both editor pins.

```text
2 native and 2 Web runs, 15 workloads × 15 samples; controls rejected
```

These are the two fresh-process results for the wide eight-player rollback
case. Each cell gives p50 / p95 / p99 in microseconds per 400-frame run.
Receipts retain the per-sample times, minimum, maximum and checksum for
every workload.

| Environment | Godot 4.3 run 1 | Godot 4.3 run 2 | Godot 4.7.2 run 1 | Godot 4.7.2 run 2 |
| --- | ---: | ---: | ---: | ---: |
| Native, from the Chromium invocation | 123320 / 135357 / 135357 | 123969 / 128325 / 128325 | 59596 / 60775 / 60775 | 59570 / 60770 / 60770 |
| Chromium | 109500 / 124901 / 124901 | 128799 / 130500 / 130500 | 75600 / 76900 / 76900 | 75300 / 76200 / 76200 |
| Firefox | 139000 / 148000 / 148000 | 146000 / 173000 / 173000 | 79000 / 86000 / 86000 | 82000 / 86000 / 86000 |
| WebKit | 90000 / 97000 / 97000 | 91000 / 112000 / 112000 | 69000 / 75000 / 75000 | 67000 / 73000 / 73000 |

Each Web process reported all 241 capacity observations. Every browser
started and ended at 40,304,640 bytes on 4.3 and 48,365,568 bytes on 4.7.2.
The one-page control grew on every process. The control instantiates a
separate module through the same observer before each game page loads.
The results show a flat capacity at the sampled boundaries.

| Run directory under `.cache/scratch/` | `session-web-benchmark.json` SHA-256 |
| --- | --- |
| `session310-benchmark-reviewed/chromium` | `420c45bac6d9a154730901a759bba788fe7281d63985d6e44d6400eef4900b3f` |
| `session310-benchmark-reviewed/firefox` | `097bd8e43d12834713b73e10fc0e8313c855910f6432f9bc306612a4dcab48b0` |
| `session310-benchmark-reviewed/webkit` | `1a4ead0abe60d88e6b93b43e977ee7db57e148779591a1d2d5cb1695d89e5da9` |

### Native memory, requests, and events

At `734afb9d`, both fresh memory processes per editor verified 45
workloads each. Each standard and confirmed workload supplied 273
consecutive frame observations and each wide workload supplied 271.
The request-plan peaks matched the expected 1, 2, 16, and 256 requests.
The 1 MiB control grew and released the following live bytes. Both
processes on each editor reported the same values.

| Godot | Observed control growth and release | Process peak before / after workloads | Standard live spread | Confirmed live spread | Wide live spread | Wide last minus first |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 4.3 | 1,048,592 B | 36,978,548 / 36,978,548 B | 1,580 B | 0 B | 9,932 B | 0–672 B |
| 4.7.2 | 1,048,608 B | 46,465,897 / 46,465,897 B | 1,380 B | 0 B | 9,404 B | 0–896 B |

Two fresh event processes per editor used fixture seed 1. Each workload
warmed once and timed 101 fresh peer drains. The empty, full, and
overflow cases returned zero, two, and three events respectively. The
timing includes the public drain's confirmation work for a running peer
and the owned event copies. All values are p50 / p95 / p99 microseconds.

| Godot | Empty, runs 1 and 2 | Full, runs 1 and 2 | Overflow, runs 1 and 2 |
| --- | ---: | ---: | ---: |
| 4.3 | 14 / 17 / 17 and 13 / 17 / 18 | 16 / 20 / 21 and 16 / 20 / 20 | 22 / 26 / 32 and 20 / 24 / 25 |
| 4.7.2 | 9 / 12 / 12 and 9 / 11 / 12 | 11 / 14 / 19 and 12 / 14 / 14 | 16 / 20 / 23 and 17 / 20 / 21 |

For the event control, insert `local.drain_events()` before the timer in
a scratch copy of the event script. Run the same headless command with
that copy. Both editors exited 1 at `owned event kinds and order` and
reported an empty result for the full queue.

### Live gameplay costs

The [clean Chromium transport witness](../signalfish-webrtc.md) has an
optional performance profile. Build the pinned server using that guide,
then run the following command with a fresh output directory.

```sh
python3 scripts/reference/signalfish_webrtc_probe.py --offline --performance --label clean \
  --server "$server" --server-source "$server_source" \
  --build-receipt "$build_receipt" --output "$performance_results"
```

Both editor pins qualify 2-, 4-, and 8-player rooms before publishing
measurements. Each peer warms up for eight frames, then records 32 frames.
The workload uses one input byte per player, an eight-frame prediction
window, nine snapshot slots, and snapshots of 12, 20, or 36 bytes for the
respective room sizes.
The peer-step remainder covers the session and protocol work after
deducting game callbacks. The client measurement covers the bodies of
those callbacks. The direct adapter measurement covers outbox drain,
enqueue and poll, including receive-side protocol work. When the first
receipt check misses, the receipt wait records the time until the input is
ready, with any measured adapter work during that wait deducted. The host
checks that the combined step, adapter, and receipt-wait durations fit inside
each peer's measurement interval. The validator control accepts an exact fit
and rejects a one-microsecond overrun.

Chromium records the actual payload widths and timestamps per unreliable
channel. The host reconciles the interval and counts with the channel
observations. Rates count the payload bytes seen by WebRTC per page. The
following numbers pool the 256 measured frames from each eight-player room
in two fresh runs of Chromium 156.0.8078.4. Timing cells show p50 / p95 / p99
in microseconds.

| Run | Engine | Peer-step remainder | Client callbacks | Direct adapter work | Receipt waits | Sent bytes/s per page | Receive bytes/s per page | Peak send buffer |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| F | 4.3 | 2636 / 12065 / 16134 | 85 / 215 / 1190 | 21101 / 58974 / 89941 | 0 / 100484 / 156716 | 12562–13000 | 12253–13010 | 381 B |
| F | 4.7.2 | 1810 / 7925 / 12585 | 75 / 270 / 2305 | 13600 / 29730 / 44615 | 22320 / 57755 / 75250 | 17366–18056 | 17061–17394 | 214 B |
| G | 4.3 | 1576 / 4034 / 5695 | 78 / 235 / 1030 | 7610 / 14930 / 20181 | 0 / 28816 / 35278 | 33254–33904 | 32213–32844 | 214 B |
| G | 4.7.2 | 1530 / 4550 / 7975 | 70 / 290 / 1285 | 9530 / 19975 / 22915 | 11655 / 42935 / 56495 | 26125–26935 | 25536–26280 | 214 B |

The launcher at `e172d223` printed `4.3 clean passed in 22s` and
`4.7.2 clean passed in 22s` for F. G printed `4.3 clean passed in 15s`
and `4.7.2 clean passed in 15s`. Each editor and run measured 448 peer-frames
and verified 532 canonical prefixes across the three rooms. Each accepted
step succeeded. Across both runs, each link recorded 63–69 accepted sends
and 60–70 trusted receives. The eight-player rooms waited for receipts on
121 and 148 peer-frames in F and 57 and 132 peer-frames in G, in engine order.

| Run | Receipt | SHA-256 |
| --- | --- | --- |
| F | `.cache/scratch/session310-webrtc-performance-f/signalfish-webrtc.json` | `7abb8c1a66b0aaf8ddf3bec1f9fd85a2b2e9f0ede333dff78b860b2a01cc76e0` |
| G | `.cache/scratch/session310-webrtc-performance-g/signalfish-webrtc.json` | `7bb9af6b18ecf9ebfc1e4e5e3387eff24b672d05374f76547a86940b7656ca81` |

The [modeled fleet pressure workload](../reference/p2p-fleet.md#eight-independent-peers-with-64-byte-inputs)
provides the separate bandwidth-limited stall and retention comparison.
It reaches the same 154-row canonical prefix with or without the shaped
link. The live receipt waits and modeled pressure cover different workloads.

## Frozen destination lookup under pressure

The transport coordinator orders queued packets by a rotating roster cursor.
The direct, relay and fallback paths resolve outgoing identities through the
same frozen membership index. The index reuses the complete eight-byte
identity checked for collisions at configuration. Its integer keys are local
to the process. Packets still carry the original bytes. [Godot byte-array API](https://docs.godotengine.org/en/4.3/classes/class_packedbytearray.html#class-packedbytearray-method-decode-s64)

Compare with baseline `f1999203055a037a250388e67f49cdd6424442c7`. Use the same
[benchmark](../../scripts/benchmark_signalfish_fallback.gd) for both checkouts.
Choose an available CPU on the same host and run both Godot pins.

```sh
root=$PWD
base=$root/.cache/worktrees/session325-benchmark-base
git worktree add --detach "$base" f1999203
mkdir -p progress
(
  set -e
  for pin in 4.3 4.7.2; do
    editor="$root/.cache/reference/editors/$pin/Godot_v$pin-stable_linux.arm64"
    for pair in 1 2 3 4; do
      order=(baseline indexed)
      if (( pair % 2 == 0 )); then order=(indexed baseline); fi
      for variant in "${order[@]}"; do
        checkout=$root
        if [[ $variant == baseline ]]; then checkout=$base; fi
        printf 'pin=%s pair=%s variant=%s\n' "$pin" "$pair" "$variant"
        taskset -c 13 "$editor" --headless --path "$checkout" \
          --script "$root/scripts/benchmark_signalfish_fallback.gd"
      done
    done
  done
) > progress/session-325-route-benchmark-alternating.log 2>&1
```

The benchmark fills the default 128-packet coordinator queue. Each measured
sample spans 256 roster rotations after 32 warm-up turns. It verifies 32,768
ordered packet values outside every timed sample. The receipt records the
execution order and raw timings in capture order. Each variant and room size
has 28 samples on each engine. The table reports median and range in µs.
The receipt SHA-256 is `ece1e9a6112e09c6c56c79f7831780aca7510a7938abd6c327ebba433e47368d`.

| Godot | Room size | Baseline µs | Indexed µs | Ordered sequence SHA-256 |
| --- | ---: | ---: | ---: | --- |
| 4.3 | 2 | 55,191 (53,038–57,633) | 19,030 (18,285–20,990) | `1cf81ed555ba2620a42b553c1a1f5cdde505a625fdd2eb43042500fc2ed63f6f` |
| 4.3 | 4 | 156,909 (152,236–166,240) | 36,378 (34,554–37,997) | `beae96b71d81576f97aa9b50c5557325fda9a34cc9a0493d4f3dec5658e432fc` |
| 4.3 | 8 | 500,556 (493,680–516,810) | 66,468 (64,739–70,562) | `f949ed5471a4e6294135dcc724feb04839687289dd66577c3e6bd7382670fa5f` |
| 4.7.2 | 2 | 46,349 (45,142–48,626) | 17,218 (16,498–18,159) | `1cf81ed555ba2620a42b553c1a1f5cdde505a625fdd2eb43042500fc2ed63f6f` |
| 4.7.2 | 4 | 134,074 (130,224–139,612) | 32,050 (30,864–32,935) | `beae96b71d81576f97aa9b50c5557325fda9a34cc9a0493d4f3dec5658e432fc` |
| 4.7.2 | 8 | 433,426 (421,597–446,631) | 60,614 (58,728–63,213) | `f949ed5471a4e6294135dcc724feb04839687289dd66577c3e6bd7382670fa5f` |

The measured interval is queue ordering. Complete frame latency and allocation
counts require their own measurements.

## Admission with retained snapshots and recordings

Rollback planning now checks the exact saved frame without constructing a
snapshot inspection. The ensuing LOAD still returns the same recorded bytes.
Replay capture checks the confirmed prefix and skipped count before opening its
single SAVE. It no longer builds and scans a separate replay. The completed SAVE
publishes its validated checksum without reading the entire snapshot back.

Run the public expert API benchmark against both revisions. Use the same
[benchmark script](../../scripts/benchmark_session_admission.gd) in the baseline
worktree and candidate, alternating their order in four pairs per editor.

```sh
taskset -c 15 "$editor" --headless --path "$worktree" --script res://scripts/benchmark_session_admission.gd
```

The replay workload retains 16,000 confirmed-input rows with two 512-byte
inputs per row. It measures admission first behind a fixed mesh confirmation
limit and again after the full prefix becomes final. The correction workload
measures opening one recovery batch with a 1 MiB retained snapshot and one
late original input. It reads the exact restored bytes and checks that the
correction uses the actual input. The measured interval excludes execution of
the requested callbacks and final replay encoding.

| Linux ARM64 editor | Operation | Baseline p50 / p95 / p99 (µs) | Candidate p50 / p95 / p99 (µs) |
| --- | --- | ---: | ---: |
| 4.3 | Finalized capture admission | 14 / 18 / 23 | 4 / 5 / 8 |
| 4.3 | Unconfirmed capture refusal | 6 / 29 / 89 | 2 / 5 / 9 |
| 4.3 | Recovery admission | 18 / 27 / 34 | 15 / 24 / 135 |
| 4.7.2 | Finalized capture admission | 12 / 19 / 25 | 4 / 5 / 8 |
| 4.7.2 | Unconfirmed capture refusal | 6 / 235 / 3099 | 1 / 4 / 5 |
| 4.7.2 | Recovery admission | 11 / 18 / 50 | 9 / 16 / 65 |

Each capture row has 48 observations and each recovery row has 192. The
high percentiles include shared host scheduling noise. The capture median
improved on both editors. The recovery tail figures vary across samples.

The emitted `replay_digest` matched before and after on each editor.
`e682d5dd8409a794f67583bd17a55cd456dc15ca567a930b9cc1bd0d0b73cde2`
on 4.3 and `a5226616ffe579affaec961b023cf5694b4799eb848e76a4e7510037f7487cae`
on 4.7.2. The file includes editor version metadata.

### Exporting a short finalized replay prefix

The admission benchmark also exports 0, 1, 8,000 and 16,000 frames while
the session retains all 16,000 rows. It raises the confirmation limit before
each export and hashes the serialized replay outside the timed loop.

Use the same benchmark script in baseline `ab200ce2` and the candidate.
Run twice per editor, alternating the checkout order.

```sh
taskset -c 15 "$editor" --headless --path "$worktree" --script res://scripts/benchmark_session_admission.gd
```

Each entry is the median of two run medians. Each run measures five batches
of 200 public `Session.replay()` calls on Linux ARM64.

| Godot | Exported frames | Baseline µs per 200 calls | Candidate µs per 200 calls |
| --- | ---: | ---: | ---: |
| 4.3 | 0 | 1,087 | 1,110 |
| 4.3 | 1 | 1,038,738 | 4,033 |
| 4.3 | 8,000 | 1,510,666 | 478,436 |
| 4.3 | 16,000 | 2,439 | 2,312 |
| 4.7.2 | 0 | 933 | 954 |
| 4.7.2 | 1 | 943 | 966 |
| 4.7.2 | 8,000 | 42,385 | 41,954 |
| 4.7.2 | 16,000 | 2,953 | 1,896 |

All four serialized prefixes and the captured terminal replay matched
byte-for-byte by SHA-256 within each editor. For the one-frame prefix, Godot
4.3 printed `6add197f9df72aa69d5e2732f23a1ac4cc9c596e625fe822d888aa731dd6a66b`
and Godot 4.7.2 printed
`5ff162a4b6dc582b1b14fccd51dce4253d7c78dbe862619744d183df27ed8fbc`.

Godot 4.3 and 4.4 copy a shared allocation before shrinking it. Godot 4.5
copies only the retained elements. Use a slice for the input buffer on the
older engines when the prefix contains at most half its bytes. A slice on
Godot 4.7.2 increased the 8 MiB prefix median in a separate 128-row trial
from 41,016 to 483,863 µs per 200 calls.
[Godot 4.4 source](https://github.com/godotengine/godot/blob/4.4-stable/core/templates/cowdata.h)
· [Godot 4.5 source](https://github.com/godotengine/godot/blob/4.5-stable/core/templates/cowdata.h)

## Session input-row and driver overhead

A profile of the steady, rollback, driver and codec workloads showed that the
per-frame input row paid for repeated work. The session built each `ADVANCE` row
by allocating an owned `FortressInputQueue.Result` for every player, copying each
sample into it, then copying every sample again into the new view. Local slot
membership scanned the `local_players` array. The driver also allocated complete
status snapshots to read the current frame, reason and counters, and scanned
every slot for local membership on each step. Callback input reads copied
reusable destinations one interpreted byte at a time.

The candidate keeps the same ownership rules at the boundaries:

- The session reads queue lookup results into a fresh row without an intermediate
  owned `FortressInputQueue.Result`, then passes that row to the public
  `FortressFrameInputs` constructor, which still owns a copied sample and status
  row. Public queue methods still return owned results.
- Internal queue code-only add and retained-range helpers avoid owned `Result`
  wrappers on the session path while public queue methods keep the same return
  values and ownership.
- The session stores its local-slot bitmask; the driver uses the session's
  scalar fields and local mask and records the same exposed confirmed frontier
  that `status()` records.
- `FortressFrameInputs.read_into()` copies a reusable destination with native
  operations, duplicating the sample first so an aliased destination still
  restores the exact width and bytes.

Run the existing benchmark against baseline `0a145e0c` and the candidate on both
pinned editors. Each entry below is the median of three fresh process p50 values
collected with `taskset -c 4` on the shared Linux ARM64 host; each process runs
15 samples of 400 frames per roster. Alternate checkout order between runs to
reduce order bias.

```sh
taskset -c 4 "$editor" --headless --path "$checkout" --script scripts/benchmark_session_hot_path.gd
```

Steady frames, microseconds per frame (baseline → candidate):

| Engine | 2 players p50 | 4 players p50 | 8 players p50 | 2 players p95 | 4 players p95 | 8 players p95 |
| --- | --- | --- | --- | --- | --- | --- |
| 4.7.2 | 35.8 → 29.8 | 50.2 → 40.9 | 79.9 → 61.3 | 38.9 → 30.2 | 52.5 → 43.1 | 80.8 → 63.9 |
| 4.3 | 49.6 → 42.8 | 66.3 → 54.3 | 99.3 → 79.0 | 51.0 → 44.8 | 68.6 → 57.6 | 101.7 → 81.7 |

Maximum rollback, microseconds per frame (baseline → candidate):

| Engine | 2 players p50 | 4 players p50 | 8 players p50 | 2 players p95 | 4 players p95 | 8 players p95 |
| --- | --- | --- | --- | --- | --- | --- |
| 4.7.2 | 55.5 → 46.9 | 76.2 → 62.5 | 118.2 → 90.5 | 57.4 → 48.7 | 80.6 → 64.5 | 120.8 → 94.8 |
| 4.3 | 77.5 → 69.2 | 100.9 → 83.9 | 146.3 → 117.8 | 81.1 → 72.0 | 104.6 → 87.1 | 150.7 → 120.1 |

The public driver paid the repeated status and roster scans as well. Its measured
p50 per frame improved as follows (baseline → candidate):

| Engine | Driver 2 | Driver 4 | Driver 8 | Driver local 2 | Driver local 4 | Driver local 8 |
| --- | --- | --- | --- | --- | --- | --- |
| 4.7.2 | 45.2 → 34.1 | 60.5 → 44.5 | 86.8 → 62.3 | 49.5 → 38.2 | 64.6 → 45.2 | 93.2 → 63.5 |
| 4.3 | 60.4 → 48.6 | 76.3 → 58.7 | 106.1 → 76.9 | 65.4 → 49.6 | 83.3 → 59.4 | 112.9 → 82.1 |

The codec and snapshot workloads did not change within noise: codec p50 was
(4.7.2: 26.8 → 25.6, 31.5 → 29.5, 40.2 → 37.9; 4.3: 31.3 → 30.0, 36.4 → 35.2,
47.2 → 44.8 microseconds for 2/4/8 players), and the 4 KiB snapshot write and
read p50 stayed at about 3.0 and 4.2 microseconds on 4.7.2 and 9.9 and 11.3 on
4.3. Every benchmark sample matched the published canonical checksums
(`1276642125363926553`, `193693954048565353`, `167760427949277961` for steady;
`804470947006420549`, `8216305103245225058`, `7771464832153107854` for rollback;
and `4150103641047209673` for snapshot write and read). The measured work
reduction is specific to this host and these disclosed workloads; it does not
claim total allocation counts, browser frame timing or release-tier budget
compliance.

## Protocol codec decode and lazy message configuration

A per-packet profile on Godot 4.7.2 showed that decoding an INPUT packet cost
three to five times more than encoding it. At 2, 4 and 8 players, `decode()`
took 19.1, 22.5 and 29.0 microseconds per packet while `encode()` took 6.0, 6.7
and 8.3 microseconds. The split identified the dominant work:

- `Message.new()` cost 5.2 microseconds, including 1.4 microseconds to build
  the default `Config` that an INPUT message never uses.
- Reading the fixed header through `StreamPeerBuffer` cost 2.9 microseconds,
  including a full-packet duplicate in `Reader.new()` and a second copy in
  `Reader.take()`.
- `protocol_validation.body_size()` cost 1.9 to 3.3 microseconds after the body
  reader already validated the same INPUT geometry.
- Each public `Status` object cost about 0.45 microseconds; the per-slot status
  records remain part of the public message shape.

The candidate makes three changes:

- `protocol_codec.gd::decode()` reads the fixed header with native
  `PackedByteArray` reads and owns the identity slices. For INPUT it parses the
  body directly with the shared `protocol_validation.gd` predicates:
  `input_header_valid` checks frame and player counts, frame domains and
  start-frame overflow before the bounded player slice; `input_players_valid`
  and `input_status_valid` check player content and status ranges. Exact status
  count and wire byte count are checked before status records or data are
  copied; `input_valid()` composes the same predicates for `body_size()`. Other
  message kinds continue through the generic reader and `body_size()`.
- `protocol_reader.gd` reads and slices a `PackedByteArray` directly instead
  of duplicating the packet into `StreamPeerBuffer`. Its optional `owned` and
  `start_offset` arguments let the generic body path start after the parsed
  header without a second copy; default construction still duplicates caller
  bytes.
- `protocol_types.gd::Message.config` materializes its default `Config` on
  first access. Fresh messages and explicit replacements keep the same
  independent default values, and packets that do not use a configuration
  skip constructing it.

Run the existing benchmark against baseline `10cd0ac8` and the candidate on
both pinned editors. Each entry below is the median of three fresh process p50
or p95 values collected with `taskset -c 4` on the shared Linux ARM64 host,
alternating baseline and candidate order between pairs. Each process measures
15 samples of 400 frames per roster.

```sh
taskset -c 4 "$editor" --headless --path "$checkout" --script scripts/benchmark_session_hot_path.gd
```

Codec workload (encode plus decode), microseconds per packet (baseline → candidate):

| Engine | Players | p50 | p95 |
| --- | ---: | ---: | ---: |
| 4.7.2 | 2 | 26.7 → 17.7 | 27.7 → 18.4 |
| 4.7.2 | 4 | 29.9 → 21.1 | 31.2 → 21.5 |
| 4.7.2 | 8 | 39.9 → 27.2 | 41.1 → 27.8 |
| 4.3 | 2 | 31.5 → 20.9 | 32.7 → 21.8 |
| 4.3 | 4 | 35.3 → 23.7 | 37.0 → 24.7 |
| 4.3 | 8 | 47.3 → 32.1 | 49.4 → 33.6 |

The codec p50 fell 29–34 percent on both pins. The steady, rollback and driver
workloads stayed within shared-host noise around the baseline: for example,
4.7.2 steady p50 was 30.6 → 30.7, 39.8 → 41.3 and 60.1 → 62.3 microseconds for
2/4/8 players, and 4.7.2 rollback p50 was 48.4 → 47.8, 61.7 → 62.4 and 89.8 →
90.5. Every codec, steady, rollback, driver and snapshot sample matched the
published canonical checksums on both pins.

`test_protocol_codec.gd` passes on both pins, including golden, truncation,
malformed, ownership, hostile-byte and arbitrary-byte cases. New assertions pin
the INPUT start-frame overflow boundary and independent lazy default values.
The measured work reduction is specific to native single-threaded decoding of
the disclosed standard packet shapes; it does not claim total allocation
counts, client simulation cost or browser frame timing. The per-slot `Status`
objects still allocate per decoded message, and the generic non-INPUT body path
still uses the validation estimator.

## Allocation separation and long-run memory control

[`scripts/benchmark_session_memory.gd`](../../scripts/benchmark_session_memory.gd)
measures live Godot-managed bytes and script objects for the standard session
configuration. It separates the process baseline, library-owned retained
storage, library live objects at callback boundaries, client callback
allocations and transport/network work. The long-run section adds 8,192-frame
2/4/8-player workloads with queue wrap, rollback corrections and periodic
backpressure stalls. Run it on each pinned editor:

```sh
taskset -c 4 "$editor" --headless --path . --script scripts/benchmark_session_memory.gd
```

The script samples `OS.get_static_memory_usage()` and
`Performance.get_monitor(Performance.OBJECT_COUNT)` at frame and callback
boundaries. These are live counters, not cumulative allocation counters:
allocations freed inside one call can be missed. The 8,192-frame schedule holds
remote delivery for twelve attempts every 256 frames, so each roster records
155 `PREDICTION_STALL` results and 1,024 rollbacks across 8,347 attempts while
wrapping the 128-row queue 64 times. It fails closed when a checksum, sample
count, control, exact step/stall/rollback count, seven-frame maximum rollback
depth or first-to-last live byte or object count changes.

The memory control retains 1 MiB and requires the live counter to show its
growth and release. The object control retains 256 `RefCounted` objects and
requires the object counter to show all 256 allocations and releases. A final
control drives `AllocationMeter` itself through library and client regions and
requires 256 objects in each; it measured 256/256 objects and 105,960/138,728
live bytes on Godot 4.7.2 and 256/256 objects and 106,576/106,576 bytes on
Godot 4.3. A nested-library control allocates 256 objects through
`library_begin`/`library_end` plus 8 client objects and requires the meter to
report 256 library objects, 8 client objects and positive bytes for both.

| Engine | Process baseline live bytes / objects | Process peak before / after | 1 MiB control growth / release | 256-object control growth / release |
| --- | ---: | ---: | ---: | ---: |
| Godot 4.7.2 | 37,720,659 / 1,540 | 49,790,661 / 49,790,661 B | 1,048,608 / 1,048,608 B | 256 / 256 |
| Godot 4.3 | 29,811,319 / 1,408 | 40,289,568 / 40,289,568 B | 1,048,592 / 1,048,592 B | 256 / 256 |

Absolute live bytes include the process baseline and can vary between process
launches; the equal first/last checks and positive controls are the assertions.
The process baseline includes the engine and script; it is not charged to the
library. Below, retained bytes and objects are the live growth from a fresh
game state to the configured session and driver. `Required payload bytes` is
the session's payload reservation; measured retained storage also includes
GDScript container and script-object metadata and stays far below the
configured 16 MiB `storage_budget_bytes`. Callback columns report the largest
live delta above the pre-step baseline for library objects or bytes and client
callback objects or bytes. `SAVE` and `LOAD` measure the whole callback while
nested writer/reader calls are classified as library work, so their client
delta is not an empty placeholder. `reuse` callbacks use `read_into()` and one
preallocated `SaveResult`; `owned` callbacks use `FrameInputs.read()` and keep
each player's `InputResult` during the callback.

| Engine | Players | Retained bytes / objects | Required payload bytes | `step` reuse library obj / B | `step` owned client obj / B | `step_local` reuse library obj / B |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Godot 4.7.2 | 2 | 42,526 / 17 | 84,742 | 5 / 9,032 | 2 / 2,168 | 6 / 10,188 |
| Godot 4.7.2 | 4 | 63,262 / 19 | 87,060 | 5 / 9,152 | 4 / 4,336 | 6 / 10,308 |
| Godot 4.7.2 | 8 | 104,662 / 23 | 91,696 | 5 / 9,392 | 8 / 8,672 | 6 / 10,548 |
| Godot 4.3 | 2 | 46,105 / 17 | 84,742 | 4 / 8,372 | 2 / 2,480 | 5 / 9,656 |
| Godot 4.3 | 4 | 69,089 / 19 | 87,060 | 4 / 8,508 | 4 / 4,824 | 5 / 9,792 |
| Godot 4.3 | 8 | 115,057 / 23 | 91,696 | 4 / 8,780 | 8 / 9,512 | 5 / 10,064 |

The reuse client delta was zero script objects at sampled callback boundaries on both
engines. Godot 4.3 reported 144–336 live bytes at the callback boundary from temporary
packed buffers; Godot 4.7.2 reported zero live bytes there. Owned callbacks retained one
input result per player and 2,168–9,512 bytes, which is the client-visible cost of
`FrameInputs.read()`. The rollback path adds a `LOAD` callback and measured
9,368–9,728 library bytes on Godot 4.7.2 and 9,880–10,288 on Godot 4.3 for
`step`, with the same zero observed reuse client delta. These values separate
client simulation and library calls from the process baseline; network
transport allocations belong to the live transport workloads reported
elsewhere, not to these local-session paths.

The long-run rows below are two fresh-session repeats on each pinned engine.
Every row advanced 8,192 frames with 155 stalls and 1,024 rollbacks. All rows
ended with the same live bytes and object count as their first frame sample,
and every checksum matched on both engines. Intermediate samples dipped by
1,380 bytes on Godot 4.7.2 and 1,580 bytes on Godot 4.3, and by one object
below the stable first/last object count.

| Engine | Players | Checksum | Queue wraps | First = last live bytes | Intermediate min-bytes spread | First = last objects |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Godot 4.7.2 | 2 | `7234891169802284745` | 64 | 37,885,801–37,887,953 | 1,380 B | 1,563 |
| Godot 4.7.2 | 4 | `7108489827279775362` | 64 | 37,919,529–37,921,497 | 1,380 B | 1,565 |
| Godot 4.7.2 | 8 | `7812114716214249382` | 64 | 37,982,425–37,984,369 | 1,380 B | 1,569 |
| Godot 4.3 | 2 | `7234891169802284745` | 64 | 29,975,926–29,977,950 | 1,580 B | 1,431 |
| Godot 4.3 | 4 | `7108489827279775362` | 64 | 30,007,390–30,009,366 | 1,580 B | 1,433 |
| Godot 4.3 | 8 | `7812114716214249382` | 64 | 30,066,078–30,067,990 | 1,580 B | 1,437 |

The existing shared-host timing budget remains unchanged: investigate a steady
p50 above twice the measured median on the same hardware, and do not turn
host-specific microseconds into a portable CI pass/fail threshold. The long-run
bytes and object counts, known-allocation controls, rollback/stall counts and
checksums are deterministic fail-closed script checks on the pinned engines.

