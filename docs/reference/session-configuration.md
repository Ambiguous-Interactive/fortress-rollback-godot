# Pinned session configuration

This audit covers [#614](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/614)
and supplies configuration evidence for [#13](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/13),
[#25](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/25) and
[#26](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/26).
It covers the fixed-membership GDScript backend and the pinned Rust baseline with
no Cargo features enabled. The optional native backend uses the Rust settings.

## Reviewed source identities

All hashes are SHA-256 of archive files at Fortress revision
`25e8020d1a5fd40c4f16b37f97b5ec5329a8566d`. The [pin manifest](pins.json)
identifies the verified archive. The [parity ledger](parity-ledger.json)
records the applicable scopes and case IDs.

| Pinned source | SHA-256 | Audit disposition |
| --- | --- | --- |
| [`Cargo.toml`][features] | `40538661cd5ae696bd4045672f92cabfd304db53b5258e3263c0e635041aed41` | Feature applicability below. |
| [`src/sessions/config.rs`][config] | `887ee9ca471499c62663ee76371699199014fb7a4d41c6fbbd9e2d1b3ec86e75` | Queue, save mode, desync history and related validation below. |
| [`tests/config.rs`][tests] | `9874a1e637e25925bddfe2594a8adabf718229a5761388833871647fdfd2fdf4` | Default and custom sessions, preset assertions and Rust trait ergonomics. Godot constructor cases cover effective settings. Copy, Clone, Debug, Eq and New/Default trait conventions belong to Rust. |
| [`src/test_config.rs`][miri] | `6303cfae7eeca0e7ef23056e47aac9ccfcce50fe3d54bc4a15cae0acb6114192` | Rust test harness only. Miri selects 5 property cases and ordinary Rust builds select 256. Neither value enters a session. |
| [`examples/configuration.rs`][example] | `61bd281c9184bbe565e314fb04cc6c7a91ce6e73d3ae3f334a98fe4cd7a7071e` | Example profiles override settings deliberately. The casual example selects delay 3, prediction 10, interval 300 and sparse saves. The runtime delay example starts a peer but does not complete the handshake. |
| [`fuzz/fuzz_targets/fuzz_session_config.rs`][fuzz] | `606bc54e1a73341a7ff38abddbb7c0396fb49da7718098e8b628c046f43bbc3e` | The harness clamps queue length to 2 through 1024 and builder delay to the raw queue limit. It passes the raw delay separately to validation and skips session startup. Preserve safe rejection at the Godot allocation boundary. |

## Effective defaults and validation

Let `Q` be per-player queue capacity, `D` the initial local input delay, and
`P` the prediction window. The `defaults` and `bounds` cases are in
[`test_session_config.gd`](../../tests/unit/test_session_config.gd).

| Setting | Pinned Rust | GDScript decision and evidence |
| --- | --- | --- |
| Initial roster | 2 players. The builder rejects zero, accepts one, and requires registration at P2P startup. [Builder][builder] | Default is 2 with both slots local in the sync test. Fixed roster size is 2 through 8. The peer handshake checks registration against the agreed roster. The `defaults` case starts a session, and `test_rollback.gd::configuration` checks invalid dimensions. |
| Input delay and raw queue | Delay 0 and `Q = 128` under normal builds. `Q >= 2` and `0 <= D < Q`. Install a custom queue before calling the builder delay setter. Built-in queue presets use 32, 128 and 256. [Builder][delay], [config][queue], [production constant][queue-production] | Same defaults and raw minimum. Godot caps `Q` at 65,536 and the raw ring plus side-slot payload at 16 MiB. `defaults` checks the first input at zero delay. `bounds` checks `Q = 2`, accepts `D = 1` and rejects `D = 2` before insertion. The stored sample retains the accepted delay. Queue presets are caller choices. |
| Session queue bound | Network and sync-test startup require `P + D < Q`. With default `P` and `Q`, `D = 119` passes and `D = 120` returns structured `ConfigValueOutOfRange`. [Validation][storage] | The core requires `Q >= D + P + 2`. It accepts 118 and rejects 119 and 120 with `INVALID_CONFIGURATION`. Keep the extra history slot. Peer startup also limits delay to GDScript's truncating `(Q - 2P - 2) / 2` to fit both directions and two prediction windows. The default peer ceiling is 55. `bounds` covers the core boundary and the peer ceiling. |
| Prediction and lockstep | Default 8. Window 0 permits network lockstep. A larger queue can support a window greater than 128. The combined queue span limits startup. [Builder][builder], [validation][storage] | Default 8. The core supports 0 through 128. With `Q = 131`, `bounds` accepts 128 and rejects 129. Godot retains the hard cap to bound rollback work and reservation. Peer topology adds its own constraints. |
| Sync-test check distance | Default 2. Sync-test startup requires `check_distance < P`. Network startup does not use sync-test distance. [Constructor][synctest] | Default 2. Godot permits equality and requires zero with sync testing disabled. `bounds` checks 7 and 8 at `P = 8`, and the pinned Rust witness requires `CheckDistanceTooLarge` at 8. Godot's tagged ring has room for the boundary. |
| Snapshot mode and retention | `SaveMode::EveryFrame` is the default. Rust reserves `P + 1` state cells. Sparse saving keeps the minimum confirmed state and can extend resimulation. Lockstep reserves one cell but bypasses rollback saves. [Save modes][save], [ring constructor][ring], [session construction][sync-layer] | Use dense rollback snapshots and require at least `P + 1` history slots. The default 9 slots cover `P = 8`. Godot also requires an explicit snapshot byte maximum and storage budget before reserving memory. `defaults` consumes the first two dense save requests. `bounds` checks one lockstep slot, nine normal slots, and the exact byte reservation. Sparse saving has no GDScript switch. |
| Checksum enablement and cadence | Enabled by default with an interval of 60 frames. `Off` is explicit. `On { interval: 1 }` is valid, and `On { interval: 0 }` fails network startup. [Builder][builder], [validation][storage] | Default peer profile interval is 60 with checksums and lifecycle enabled. The protocol accepts 1 through `u32::MAX` and treats the single value 0 as disabled. The independent core switch controls snapshot checksum collection. `defaults` and `bounds` read the next checksum frame from configured peers. `bounds` also checks the wire interval domain. [Peer lifecycle tests](../../tests/unit/test_peer_lifecycle.gd) cover report exchange and mismatch. |
| Scheduled checksum history | Default 32. Network startup rejects 0 and accepts positive limits including 4097. Rust limits history by scheduled checksum frame. [Protocol default and validation][protocol], [retention][checksum-retention] | Lifecycle options default to 128 and accept 1 through 4096. `bounds` checks zero, minimum, cap and cap plus one. Keep the Godot cap because each peer retains bounded local and remote observations for confirmed comparisons. [Peer checksum implementation](../../addons/fortress_rollback/core/peer_checksums.gd). |

Runtime delay changes have their own contract. The Rust example exercises the
increase and decrease before the first input. After input starts, Rust requires
one local player for an increase, rejects decreases and can refuse an increase
when a remote pending-output queue lacks room. The Godot peer freezes the
starting delay into the agreement and rejects changes before the first sample.
Afterward it permits bounded single-slot increases with endpoint preflight.
The [input exchange contract](../input-exchange.md) owns these behaviors and
their existing runtime witnesses. [Rust runtime delay][runtime-delay],
[Rust example][example-runtime].

## Other configuration in the reviewed sources

| Upstream setting | Godot applicability |
| --- | --- |
| `SyncConfig` defaults to 5 exchanges, 200 ms sync/running retries and keepalive, and an optional 20 s sync timeout. Exchange count and enabled time intervals must be positive, with 1 ms minimum duration. [Sync config][sync] | Godot also defaults to 5 exchanges and 200 ms retry/keepalive. The default handshake has no expiry, accepts a zero retry interval, and caps exchange count at 128. The [handshake contract](../handshake.md) owns the independent timer and handshake bounds. |
| `ProtocolConfig` defaults to a 200 ms quality report, 5 s shutdown delay, 128 pending output frames, warning thresholds of 10 retries and 3000 ms, a history multiplier of 2 and no clock/seed override. Durations, warning limits and multiplier require positive values. Pending output accepts 1 through the 4096 decoded-frame cap. [Protocol config][protocol], [decode cap][decode] | Godot uses the matching quality cadence, separate endpoint queue and retry bounds, caller-injected time and tokens, and a Godot-specific shutdown path. It does not expose Rust warning thresholds, history multiplier, clock closures or protocol RNG seeds. The [handshake warning scope](INVENTORY.md#raw-handshake-retry-warning-thresholds) records the telemetry-only default thresholds. [Handshake](../handshake.md), [input exchange](../input-exchange.md), [peer lifecycle](../peer-lifecycle.md). |
| The builder defaults to a 2 s disconnect timeout with notification at 500 ms and `DisconnectBehavior::Halt`. Notification may equal timeout and may be zero. [Builder][builder], [disconnect validation][disconnect] | Godot uses the same timing and Halt defaults with signed microsecond clocks. Continue uses its own fixed-membership drop agreement. The [peer lifecycle contract](../peer-lifecycle.md) owns time, expiry and drop behavior. |
| `SpectatorConfig` defaults to 60 buffered frames, catch-up speed 1, threshold 10, stream delay 0 and rewind disabled. Rust requires positive buffer size and stream delay below size. It accepts zero catch-up speed. [Spectator config][spectator] | Godot separates confirmed playback from publication, applies an explicit playback budget, and owns its own delay, catch-up and retained history domain. The [spectator contract](../spectators.md) owns behavioral coverage. |
| Default timing is 60 fps. Rust example presets vary rate, delay and time sync. [Builder][builder], [example][example] | The default Godot profile and physics tick use 60 fps. Preset functions are application choices. The [integration guide](../integration.md) describes the caller-owned selection and delay policy. |

## Feature effects

The `hot-join` feature adds startup guards. In `builder.rs`, markers 1491 and
1512 guard hosts that accept hot join or reserve slots. A serving host needs a
nonzero prediction window. With at least three machines, it also needs zero
delay, dense saves and at least one local slot. Marker 1748 gates
`start_hot_join_session`. A joiner needs zero delay, nonzero prediction and
exactly one local slot. A joiner with more than one remote machine also needs
dense saves. [Manifest][features], [host guards][hot-host],
[joiner guards][hot-joiner], [joiner save mode][hot-joiner-save].

The [supported profile](../supported.md#explicit-exclusions) excludes hot
join. The [native extension manifest](../../experiments/gdextension/Cargo.toml)
sets `default-features = false` for Fortress and leaves `hot-join` disabled.
The ledger excludes these opt-in guards. The ordinary fixed-roster builder
calls `validate_rollback_config` before the feature guards. The
[fixed-roster cases](#effective-defaults-and-validation) cover the reviewed
queue, prediction and save settings. Reserved-slot activation belongs to
[#50](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/50).

`trace-validation` adds optional bounded handshake trace capacity. It starts
disabled and does not set gameplay bounds; the [trace recorder scope](INVENTORY.md#raw-handshake-trace-recorder-bounds)
records the GDScript bounded-transition divergence. `sync-send` changes trait
constraints. `tokio` adds a socket adapter and `json` adds diagnostic
serialization. `paranoid` enables extra invariant checking.
`test-probes`, `violation-census` and the Z3 features support verification.
`graphical-examples` and `loom` are compatibility markers. Kani uses a
compiler configuration with a seven-slot queue and Miri changes test counts.
Those proof/test configurations do not set production defaults.
[Manifest][features], [builder flags][builder], [Kani queue][queue-proof],
[Miri count][miri].

## Reproduction

From a clean checkout after installing the pinned reference tools, run both
editor pins. Each launch builds from the verified Rust source and compares
two Rust processes with two Godot processes using seed 1701. It retains
per-field observations, the exact reviewed pairs and the native test receipt.
The Rust adapter reads the default player count, delay, prediction and
checksum interval from actual sessions. It derives queue capacity from the
default session constructor's exact rejection range and confirms it with
a raw queue. An all-local peer consumes initial dense requests, and an
explicit sparse control must skip the frame-1 save. Rust exposes no session
getter for the installed checksum history limit or allocated snapshot slot
count. Those observations read the production `ProtocolConfig` default and
`SavedStates` allocation helper. The pinned builder and sync-layer source
trace their use by the session. [Builder construction][builder-config],
[P2P construction][peer-config], [ring construction][sync-layer].

The launcher builds with `--no-default-features` and checks that Cargo
resolved no Fortress features. The adapter uses its own `serde_json`
dependency to print observations.

```sh
python3 scripts/oracle/session_config_launch.py --godot "$godot43" --output .cache/reference/results/config-43
python3 scripts/oracle/session_config_launch.py --godot "$godot_current" --output .cache/reference/results/config-current
python3 scripts/reference/inventory.py
```

For configuration-only certification, copy the ledger, retain the whole
`inventory` object, and select the scoped decisions that cite this audit.
Pass that copy and either `native.json` to
[the coverage bundle producer](README.md#coverage-certification). It verifies
the two mapped cases against the recreated archive inventory.
For the whole ledger, include the remaining receipts shown in the
[full bundle command](README.md#coverage-certification).
Running `coverage.py --release` against the full ledger still fails with
`incomplete semantic audit blocks release coverage certification`.
The reviewed scopes apply to configuration; the wider source and release audit
still tracks the remaining families.

[features]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/Cargo.toml#L268-L305
[config]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/config.rs
[tests]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/tests/config.rs
[miri]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/test_config.rs#L52-L73
[example]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/examples/configuration.rs
[fuzz]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/fuzz/fuzz_targets/fuzz_session_config.rs#L36-L99
[builder]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/builder.rs#L23-L70
[delay]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/builder.rs#L688-L750
[queue]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/config.rs#L1305-L1388
[queue-production]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L59-L72
[queue-proof]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/input_queue/mod.rs#L34-L72
[storage]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/builder.rs#L1355-L1420
[synctest]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/builder.rs#L2241-L2259
[save]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/config.rs#L1429-L1454
[ring]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sync_layer/saved_states.rs#L59-L72
[sync-layer]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sync_layer/mod.rs#L348-L374
[protocol]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/config.rs#L711-L975
[checksum-retention]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L17151-L17203
[runtime-delay]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L13220-L13374
[example-runtime]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/examples/configuration.rs#L467-L557
[sync]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/config.rs#L157-L256
[decode]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/network/compression.rs#L26
[disconnect]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/config.rs#L47-L71
[spectator]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/config.rs#L1087-L1153
[hot-host]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/builder.rs#L1483-L1552
[hot-joiner]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/builder.rs#L1748-L1778
[hot-joiner-save]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/builder.rs#L1865-L1898
[builder-config]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/builder.rs#L240-L264
[peer-config]: https://github.com/wallstop/fortress-rollback/blob/25e8020d1a5fd40c4f16b37f97b5ec5329a8566d/src/sessions/p2p_session.rs#L6269-L6305
