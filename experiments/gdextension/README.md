# Fortress Rollback for GDScript

The default experimental addon links Fortress revision `25e8020d1a5fd40c4f16b37f97b5ec5329a8566d` to Godot through godot-rust 0.5.5.
The Rust crate owns sessions, packet encoding, prediction, correction and snapshot cells. GDScript owns the game state and simulation.
The GDScript-only addon in the main project has its own protocol and release contract. See the [experiment results](../../docs/experiments/upstream-binding.md).

## Install and use

Install the archive for your editor architecture and export target into a fresh
example project with the documented installer:

```sh
python3 scripts/reference/online_install.py --project /path/to/new-project \
  --native-addon /path/to/addon.zip [--sdk /path/to/extracted-sdk]
```

The installer validates the archive before writing, installs both
`addons/fortress_rollback` (the GDScript driver and runtime) and
`addons/fortress_native` (the extension manifest and compiled libraries), and
registers the extension. For a Web archive it enables **Extensions Support** and
leaves **Thread Support** off in the generated Web export preset. Repeat the
command on an installed example project to replace both addon directories
together when upgrading; omit the SDK option when the SDK is already installed. The
optional `--sdk` copies an extracted SignalFish SDK in the same run, or `--fetch-sdk`
downloads, verifies and installs the pinned SDK archive. You can also extract the
archive manually into a Godot project and restart the editor.

A Web archive includes the host editor library and the single-threaded Web side
module. Use the [Godot Web export instructions](https://docs.godotengine.org/en/4.3/tutorials/export/exporting_for_web.html#thread-and-extension-support)
for hosting requirements.

Prebuilt archives are validated before packaging or installation. The archive must contain exactly the runtime addon files, the native manifest and its expected libraries for the target, each library binary matching its manifest tag's format, architecture and platform with loadable ELF/PE/Mach-O/Wasm structure and an exported `gdext_rust_init` symbol (and a single-threaded WebAssembly module), the pinned Fortress MIT license and the canonical `NOTICE.txt` naming the pinned Fortress revision and godot-rust attribution. Development files, symlinks, junctions, duplicate or unsafe entries, missing or wrong-target libraries, symlinked extraction paths and stale attribution fail closed. Archives use fixed ZIP metadata so identical inputs produce identical bytes. Run the archive controls with `python3 -m unittest discover -s scripts/reference -p 'test_native_archive.py' -v`.

Create a `FortressNativeSession` with `FortressNativeSession.new()`. For the network experiment, call `start(local_slot)` with slot 0 or 1.
The other participant runs the same pinned Fortress crate with input type `[u8; 4]`, zero input delay and the default prediction window.
The binding accepts exactly four input bytes per player. The sample game interprets them as a little-endian unsigned integer.

Each tick, feed datagrams from the other participant to `receive(packet)`, call `step(local_input, game)`, then deliver each member of `drain_packets()` to that peer.
Keep the same local input on a stalled frame. Drain packets while synchronizing and stalled, too.
Step returns 0 for a completed step, 1 for waiting, and -1 for an error. Discard the session on error.
`confirmed_frame()` reports the upstream confirmation frontier. The adapter bounds each packet queue at 256 entries.
It represents one known remote address. Authenticate and associate the sender in your transport.

The game implements three synchronous callbacks. Fulfill each before returning and avoid re-entering the session during a callback.

| Method on the game object | Contract |
| --- | --- |
| `save_state(frame: int) -> PackedByteArray` | Return complete deterministic state at the requested frame. Rust takes its own copy. |
| `load_state(frame: int, bytes: PackedByteArray) -> bool` | Restore the snapshot and check its frame. Return true on success. |
| `advance_game(bytes: PackedByteArray, statuses: PackedByteArray) -> bool` | Run one simulation frame in player order. Slot i occupies four bytes at offset 4i. Status 0 is confirmed, 1 predicted, 2 disconnected. |

For local sync tests with the shared driver, call
`FortressDriver.configure_native_sync_test(players, game, snapshot_limit)` and supply
one four-byte row per slot through `step_local()`. See the
[driver contract](../../docs/native-backend-migration.md#session-boundary).
The raw binding also exposes `start_sync(players)`, `step_sync(packed_inputs, game)`
and `sync_mismatch_frame()`. The last returns the earliest detected mismatch or `-1`.
The session hashes saved snapshots to detect divergent re-simulation. The benchmark
uses two and eight players with check distance two and disables checksums for all three backends.
The [test game](project/driver.gd) demonstrates all three callbacks. Its HTTP connection carries test commands and datagrams to the loopback UDP bridge.
A live game supplies its own transport. The experiment does not implement SignalFish negotiation, replay migration, spectators or coordinated drop.

## Reproduce

From the repository root, install Python 3.12 or newer and Rust 1.99.1. This command fetches digest-checked source, editor and templates, builds both executables,
installs the addon archive in a fresh project, exports, runs both slot assignments and checks both failure controls.

```sh
python3 experiments/gdextension/platform_test.py 4.3 linux
python3 experiments/gdextension/platform_test.py 4.7.2 linux
```

Results, including the installable `addon.zip`, `qualification.json` and the Linux `benchmark.json`, appear under `.cache/native-experiment/<version>/<target>/`.
The Linux driver qualification also runs `scripts/qualify_native_offline.gd` in the clean project, which switches `examples/offline` to the installed native sync-test, compares 64 canonical frames and returns to GDScript.
The [qualification workflow](../../.github/workflows/gdextension-experiment.yml) uploads these files by editor version and export target.
Rust build artifacts share `.cache/reference/target/gdextension/`. Release builds and a normal Godot import each contribute to the first-run cost.
The build verifies the archived paths and file bytes at the Fortress dependency path before assigning the native profile.
To qualify a candidate, build from its verified archive in a separate workspace and use the candidate's full revision with
`scripts/reference/native_online_probe.py --source-revision`. The probe checks the addon profile before joining a room.
For Windows and macOS, run the corresponding target on a native host. The workflow also contains Android emulator and iOS Simulator jobs.
The Android job builds ARM64 and x86-64 libraries. The iOS job packages ARM64 device and ARM64 simulator slices. Device signing and store distribution are separate release work.

For Web, activate Emscripten 3.1.74, install nightly-2026-02-01 with `rust-src` and the `wasm32-unknown-emscripten` target,
and install Playwright 1.64.1 with its Linux browsers and dependencies. Set `FORTRESS_PLAYWRIGHT_PACKAGE` to the installed Playwright package.
Run the same command with `web` under `xvfb-run -a`. The [workflow](../../.github/workflows/gdextension-experiment.yml) gives the exact setup.

Run the local sync witness against the resulting Web addon on each editor pin:

```sh
for version in 4.3 4.7.2; do
  output=".cache/native-experiment/$version/web"
  python3 experiments/gdextension/qualify_sync_web.py "$version" \
    --addon "$output/addon.zip" --output "$output/native-sync"
done
```

The witness starts from a clean project and uses the single-threaded
Compatibility template. The receipt compares the installed, exported and
downloaded side-module digests. It records callback frames and terminal results
alongside the source and tool digests. Use `--offline` when the pinned tools are cached.

To repeat one exported run or isolate a control:

```sh
python3 experiments/gdextension/qualify.py \
  --export .cache/native-experiment/4.3/linux/witness \
  --peer .cache/reference/target/gdextension/reference/release/reference-peer --slot 1
```

Add `--control restore` or `--control encoding` to inject a defect. A single control run exits unsuccessfully.
The matrix runner requires the specific diagnostic for each control.

The witness uses the default Godot logo from the 4.3 Android template. Copyright © 2017 Andrea Calabró. [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)
