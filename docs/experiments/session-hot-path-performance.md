# Session hot path measurement

This is one measured production improvement toward [issue 43](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/43).
It publishes the steady-frame, snapshot, snapshot-read, rollback and codec
costs of the production session, and it records the two changes those
measurements selected. It does not close that issue's allocation-count,
sustained-memory and release-matrix gates.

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

On the reference host, a steady frame with a 4 KiB state costs about 32 to 45
microseconds for 2 and 4 players and about 68 to 88 microseconds for 8 players,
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

These runs provide bounded-memory evidence at frame boundaries for two
native debug workloads. The live counter can miss allocations freed within
a frame and does not count allocation calls or measure process RSS. The
payload budget covers the session's reserved storage. Issue 24 still tracks
measurements at other state sizes and prediction-window limits, request and
event storage, client and transport costs, and browser coverage beyond the timing cases below.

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

These results establish timing for one headless Chromium build. WebAssembly
heap usage, live Godot bytes, and allocation frequency need browser
instrumentation. The retained-buffer control qualifies the native debug
counter. Firefox and WebKit timing, wider snapshots and prediction windows,
and transport costs remain open in issue 24.
