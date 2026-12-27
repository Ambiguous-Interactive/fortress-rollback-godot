# First native release contract

The native backend remains opt-in until the replacement gates pass. Use this
map to qualify the initial scope and decide what must stay available to existing
projects. The [current GDScript support declaration](supported.md) still applies.
The [migration guide](native-backend-migration.md) describes the API and witnesses.
The [verification policy](verification-policy.md#first-supported-native-release)
defines the release verdict. [#444](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/444) owns the default switch, [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44) owns qualification
and packaging, and [#2](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/2) owns the wider roadmap.

## Candidate surfaces

Use Godot 4.3 and 4.7.2. The driver takes exactly four bytes per slot and a frozen
roster of 2–8 total slots. Start with zero input delay and the pinned upstream
default prediction window. The online example uses one local slot per peer.
The native driver also accepts qualified shared-endpoint layouts. The game owns
its input schema and complete deterministic snapshots.

| Surface | Candidate contract | Evidence and remaining gate |
| --- | --- | --- |
| P2P driver | Use `FortressDriver.configure_native`, ordered save/load/simulate callbacks, typed step results and post-step notifications. Preserve pending input while waiting. Exercise shared endpoint ownership, expired views, callback failure and termination. | [#446](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/446) exercises the installed driver and playable path. [#40](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/40) owns driver acceptance and the [installed P2P audit](reference/INVENTORY.md#pinned-event-surface) maps event and frame coverage. |
| Local sync test | Use `configure_native_sync_test` with 2–8 local slots, zero delay and check distance two. Use a matching binding to report the earliest checksum-mismatch frame. Candidate witnesses compare complete saved and completed state bytes after re-simulation. | [Installed sync witnesses](native-backend-migration.md#session-boundary) cover deterministic callbacks and omitted-state controls. [#28](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/28) owns sync-test acceptance. Repeat the installed witnesses on the candidate under [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44). |
| Fixed membership and lifecycle | Agree on the backend, wire profile, input/game schemas, frozen roster and endpoint map before admitting traffic. Reject mixed backends. A lost history or terminal departure ends the match explicitly. | [#446](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/446) covers opt-in play, [#520](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/pull/520) covers departure and [#671](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/671) owns boundary coverage. [#35](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/35) and [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44) own admission and candidate refusal checks. |
| Byte transport | Preserve endpoint association, queue bounds, retry ownership and service during synchronization and stalls. Native ingress and egress each cap their queues at 256 datagrams and each datagram at 8192 bytes. Install SignalFish separately. | [Native peer limits](../experiments/gdextension/src/peer.rs), [#36](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/36) and [#37](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/37). [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44) requires a clean addon-only installation and an installation with the optional SDK. |
| Browser direct and forced relay | Run the installed Web addon on both pins in Chromium, Firefox, WebKit and each configured mixed profile at 2, 4 and 8 peers. Compare original confirmed inputs and canonical state while observing the selected route. | [Playable Web witness](experiments/upstream-binding.md#playable-web-rooms). The [receipt inventory](native-browser-matrix.md) maps historical coverage and candidate gaps. [#39](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/39) and [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44) own the release matrix. |
| Fallback and browser lifecycle | In four-seat rooms, observe startup fallback, gameplay fallback, replacement direct channels, and overlap. Check interruption, departure, teardown and terminal history loss with original confirmed inputs on recovery. | [#447](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/447) and [#520](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/pull/520) record scoped witnesses. [#38](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/38) and [#75](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/75) own remaining lifecycle coverage. |
| Stock Rust interoperability | Two slots, one per peer, pinned Fortress from [pins.json](reference/pins.json), `[u8; 4]` inputs, zero delay, upstream default prediction window and matching slot order. The witness uses raw upstream datagrams over an associated endpoint. SignalFish rooms add their own 16-byte tag. | [Platform witness](experiments/upstream-binding.md#observations) swaps slots, forces a correction and rejects bad restores and encoding. Repeat against the candidate archives under [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44). |

## Archives and reversal

For each Godot pin, get `addon.zip` and `qualification.json` from the named
artifact of the [native qualification workflow](../.github/workflows/gdextension-experiment.yml).
Use the engine and architecture in the receipt. The
[wire-v6 experiment](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46072793492)
passed the platform jobs at `fc9d3f9eaf5ae6996023bd74612ae871e591209d`.
It establishes prior runs and package feasibility. [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44) requires fresh clean
installs and exports with the candidate's source revision, addon digests and
tool pins, plus a verified return path. Match each platform and browser
receipt's addon SHA-256 to the candidate archive for that target and pin.
Every archive is validated before packaging or installation: the runtime
snapshot must match exactly, the manifest must reference the expected libraries
for the target, each library binary must match its declared format, architecture
and platform with loadable ELF/PE/Mach-O/Wasm structure and an exported
`gdext_rust_init` symbol (single-threaded Web Wasm), the pinned Fortress MIT notice and canonical
`NOTICE.txt` attribution must be current, and development files, symlinks,
junctions, duplicate or unsafe entries, wrong-target binaries and symlinked
extraction paths fail closed. Identical inputs produce identical archive bytes.

Before upgrading, retain the known-good addon archive, project and export
settings, and the current deployed build. Install the two native package
directories together. For reversal, restore the matching known-good
`addons/fortress_rollback` and `addons/fortress_native` pair. If returning to
the GDScript-only addon, remove both candidate addon directories. Restore
the known-good [`fortress-addon-candidate.tar`](package.md), use the legacy
setup and start a new session.
Restore room/server profile and clients together. Finish active matches with
their original deployed build when possible. Gameplay packets and runtime
snapshots cannot resume a match on a different backend.

| Target | Archive and candidate boundary | Reversal check under [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44) |
| --- | --- | --- |
| Linux | `fortress-<pin>-linux` → `addon.zip`. Hosted x86-64, with prior local ARM64 witness evidence. Require a candidate receipt for each architecture advertised. | Restore the known-good Linux editor/export package for that architecture and run a fresh match. |
| macOS | `fortress-<pin>-macos` → `addon.zip`. Universal ARM64 and x86-64 library, with hosted exports exercised on Apple Silicon. Require a candidate receipt before advertising Intel execution. | Restore the known-good macOS package and exported app. Launch and verify the restored build on the claimed architecture. |
| Windows | `fortress-<pin>-windows` → `addon.zip`. Hosted x86-64. | Restore the known-good Windows package and export, then launch a fresh match. |
| Web | `fortress-<pin>-web` → `addon.zip`. Hosted Linux x86-64 editor library plus single-threaded Wasm side module. Use Extensions Support with Thread Support off for the native preset. | Restore the complete previous Web export, its preset and room profile. Load it in a fresh browser context and start a match using the restored assets. |

Physical Safari follows [#457](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/457). Signed physical Android and iOS exports follow
[#452](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/452). Simulator, emulator and hosted WebKit evidence do not qualify those
targets. Extra host architectures, threaded Web and other profiles stay
outside the advertised scope until their candidate evidence exists.

### Current target qualification

The [platform qualification run](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/51991414095)
at code revision `a6652325a196f4f007cfd6cc12066d98369153ed` passed all 12
jobs on Godot 4.3 and 4.7.2 with Fortress
`25e8020d1a5fd40c4f16b37f97b5ec5329a8566d`. Each job installed its archive
into a clean project, exported the target witness, and compared 40 original
confirmed input rows and canonical snapshots against the stock Rust peer in
both slot roles. The restore and input-encoding controls failed at
`restored state differs at observed frame 13` and
`input encoding differs at frame 0` in every run. Every downloaded archive
was validated again against the candidate runtime snapshot, attribution and
native-library structure and matched the SHA-256 in its `qualification.json`.

| Target | Qualification host | Artifacts | Godot 4.3 addon SHA-256 | Godot 4.7.2 addon SHA-256 |
| --- | --- | --- | --- | --- |
| Linux | `linux` / `x86_64` | `fortress-4.3-linux`, `fortress-4.7.2-linux` | `438d427ac3bae4c588891edf46498383b1ef81e3a6ea0c6c22d8196224851135` | `438d427ac3bae4c588891edf46498383b1ef81e3a6ea0c6c22d8196224851135` |
| Windows | `windows` / `x86_64` | `fortress-4.3-windows`, `fortress-4.7.2-windows` | `c4127f8a6eb842d9fdc6a9dd508ed99ac2eb048963da8074f4283ba6d0a41b87` | `97d6e9bab334c002a005c11a98542572c2c652089ec17906db7af9804d4c4dce` |
| macOS | `macos` / `arm64` | `fortress-4.3-macos`, `fortress-4.7.2-macos` | `ab2972e22dff43b72e41c8fe5ea8f4a484397426953c0f31d007596ab56a5e5f` | `ab2972e22dff43b72e41c8fe5ea8f4a484397426953c0f31d007596ab56a5e5f` |
| Android emulator | `linux` / `x86_64` | `fortress-4.3-android`, `fortress-4.7.2-android` | `3158482e44a9cddb8b74d6508224ad3b8b959fa133dea239a7e35255421b28f7` | `3158482e44a9cddb8b74d6508224ad3b8b959fa133dea239a7e35255421b28f7` |
| iOS Simulator | `macos` / `arm64` | `fortress-4.3-ios`, `fortress-4.7.2-ios` | `c19f3c3a133bee6ea87aa87a304fcfcc84b8bcecf2267c2c3f6a185f7db16c7f` | `c19f3c3a133bee6ea87aa87a304fcfcc84b8bcecf2267c2c3f6a185f7db16c7f` |
| Web | `linux` / `x86_64` | `fortress-4.3-web`, `fortress-4.7.2-web` | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` | `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` |

The Linux jobs also passed nine driver layouts, seven native sync-test slot
runs and five sync controls, six P2P event cases, the installed offline
example, and wrote benchmark and prediction-stall receipts. The Web jobs passed exported native sync tests at
two and eight slots twice (48 frames, 47 confirmed, 45 restores and five
terminal controls per run) and all ten Chromium playable native rooms:
2-, 4- and 8-player mesh and relay, startup, channel close, recovery and
overlapping replacement. All Web rooms compared at least 40 original confirmed
rows; the close, recovery and overlap rooms confirmed 42–192 on 4.3 and
45–198 on 4.7.2.
The [fresh browser profile matrix](native-browser-matrix.md#same-candidate-chromium-profile)
at candidate `21dc610930266b236159bfd97725437b77853675` qualified all six
browser profiles across both pins with the same Web addon archive SHA-256
`490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f` and passed
all 120 room replays.

The macOS archive carries both arm64 and x86-64 slices, but hosted execution
qualified Apple Silicon only. Linux execution qualified `x86_64`; local
development also exercised ARM64. Physical Android/iOS devices and signing
remain in [#452](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/452),
and physical Safari remains in [#457](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/457).
The flow validates each target archive before packaging; a generated archive
must contain LF runtime bytes and attribution on every host.

## Existing callers and artifacts

| Existing surface | Disposition |
| --- | --- |
| Legacy driver, expert ordered batches and external-input sessions | Keep `FortressDriver.configure`, [`FortressSession` local sync tests and external input](session.md), and [`FortressPeerSession.configure_expert`](peer-expert.md). Preserve ordered requests, ownership and typed lifecycle errors under [#29](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/29) and [#40](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/40) before moving expert callers. |
| Other input widths, delay settings and pacing | Keep the existing addon for incompatible widths, live delay changes and measured delay suggestions. The native entry points above qualify the initial settings only. See [#25](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/25) and [#46](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/46). |
| Existing peers, protocol fixtures and runtime snapshots | Keep the [legacy codec](protocol.md), wire fixtures and old runtime for existing sessions. Native packets use the pinned upstream codec. [#30](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/30) and [#444](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/444) own the protocol disposition and cutover. |
| Application-owned saves | Keep the original callback decoder. Byte-compatible migration requires checking saved fixtures against the new callbacks and rules before claiming it under [#444](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/444). |
| Replay files, capture and timeline navigation | Keep the [legacy recording reader, writer and playback](integration.md#record-and-replay-a-match) and compatibility fixtures. [#45](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/45) owns native recording acceptance, including final checksum, navigation and downloads. [#290](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/290) records browser download evidence. |
| Authenticated v3 spectator streams | Keep [legacy publishing and playback](spectators.md). [#47](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/47) owns native qualification. Require native confirmed rows, finalized statuses and startup state readable by the legacy path, or a separately negotiated format alongside v3. [#245](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/245) records exported legacy startup and recovery evidence. |
| Diagnostic traces and desync files | Keep the [legacy report and inspection paths](diagnostic-viewer.md) and their fixtures. [#42](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/42) records the original diagnostics acceptance. [#444](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/444) owns native report qualification. Require versioned reports with frame, checksum and input history plus download evidence before replacing these paths. |
| Coordinated drop and donor repair | Keep the legacy barrier and compatible callers. Native terminal disconnect is the initial scope. Agreement and repair remain gated by [#48](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/48) and [#166](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/166). |
| Spectator failover and reserved-slot hot join | Defer to [#49](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/49) and [#50](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/50). Keep the fixed-roster rule for native launch. |

## Roadmap gates

Keep the original gates open until the owning issue links replacement
evidence or records an explicit applicability decision. Preserve legacy
tests and provenance when a surface continues to serve existing callers.
Read the candidate-surface and compatibility tables for the user-facing
contract behind these requirements.

| Epic and requirement | Disposition and evidence owner |
| --- | --- |
| [#3](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/3) — Baseline, applicability and contracts | Keep the upstream baseline and audited Godot boundaries. Finish candidate coverage under [#13](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/13) and [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44). |
| [#12](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/12) — Reproduce the pinned baseline | Keep the reviewed source and tool pins. Repeat candidate package and wire witnesses under [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44) and [#53](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/53). |
| [#13](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/13) — Inventory upstream behavior | Require release-mode coverage certification on both editor pins. [#608](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/608) supplies receipt tooling. [#671](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/671) owns the first uncovered native P2P surface. |
| [#14](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/14) — Session, driver and state contracts | Keep game-owned state, callback ordering and byte ownership. Qualify the adapted driver under [#40](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/40) and [#671](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/671). |
| [#15](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/15) — Release evidence policy | Apply the same candidate identity and negative-control requirements to native packages under [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44). |
| [#4](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/4) — Independent verification | Preserve the tools and continue scoped qualification under [#20](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/20) and [#21](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/21). |
| [#16](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/16) — Deterministic Godot runner | Retain the Godot runner for portable addon tests and execute the candidate coverage suite under [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44). |
| [#17](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/17) — Rust oracle and trace contract | Retain the legacy comparison oracle and historical trace readers. Use the stock Rust peer to verify native interoperability under [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44). |
| [#18](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/18) — Semantic comparison and state oracle | Preserve the independent input and state checks. Compare the installed driver's observed rows and canonical state under [#40](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/40) and [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44). |
| [#19](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/19) — Network scenarios and shrinking | Keep seeded network schedules and minimized legacy regressions. Use the candidate transport witnesses under [#39](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/39) and [#75](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/75) for actual route and recovery behavior. |
| [#20](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/20) — Property, exhaustive and formal verification | Keep applicable traces and controls with their model bounds. Complete remaining scope decisions under [#20](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/20) before claiming broader evidence. |
| [#21](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/21) — Verification tiers | Keep the PR Gate, grouped qualification and nightly tiers. Verify candidate release evidence and controls under [#21](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/21) and [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44). |
| [#5](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/5) — Representation and performance | Keep the evidence for the legacy runtime and remeasure the native boundary under [#43](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/43). |
| [#22](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/22) — Integer and byte semantics | Keep canonical byte, encoding and cross-platform fixtures. Recheck the native slot and snapshot boundary under [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44). |
| [#23](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/23) — Buffer ownership | Keep legacy ownership checks. Require native callback-view expiration and input/snapshot lifetime checks under [#40](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/40). |
| [#24](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/24) — Allocation-sensitive benchmarks | Keep the benchmark workloads as baselines. Repeat applicable native and Web measurements under [#43](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/43). |
| [#6](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/6) — Rollback core and sync sessions | Native uses the pinned Rust core. Validate the Godot boundary under [#28](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/28), [#40](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/40) and [#671](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/671). |
| [#25](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/25) — Bounded input and delay | Qualify fixed four-byte samples, bounded history and pending-input behavior under [#40](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/40) and [#671](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/671). Keep other widths and delay profiles on the legacy path. |
| [#26](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/26) — Prediction and confirmation | Require correction and original confirmed rows in installed sessions under [#34](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/34) and [#671](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/671). |
| [#27](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/27) — Snapshots and ordered re-simulation | Qualify synchronous save/load/simulate order and complete canonical snapshots under [#28](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/28) and [#40](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/40). |
| [#28](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/28) — Local sync test | Repeat installed checks and mismatch controls on both pins under [#28](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/28) and [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44). |
| [#29](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/29) — Expert requests and typed lifecycle | Keep the legacy expert and external-input APIs. Qualify the supported native driver's typed lifecycle through [#40](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/40) and [#671](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/671). |
| [#7](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/7) — P2P wire and correctness | Native uses upstream wire. Keep the legacy wire and fixtures until [#444](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/444) qualifies the replacement scope. |
| [#30](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/30) — Codec and golden vectors | Preserve legacy packet fixtures and codec. Verify pinned stock interoperability and incompatible profile refusal under [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44). |
| [#31](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/31) — Handshake and protocol time | Preserve the legacy injected-time path. Qualify the native admission and waiting boundaries under [#35](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/35), [#40](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/40) and [#671](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/671). |
| [#32](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/32) — Input exchange, ACKs and retransmission | Upstream owns native exchange. Require original-input delivery under loss and recovery in [#34](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/34) and [#75](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/75). Keep legacy wire controls. |
| [#33](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/33) — Pacing, desync and disconnect | Preserve legacy pacing and desync contracts. Qualify native event and terminal behavior under [#38](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/38) with the [installed P2P audit](reference/INVENTORY.md#pinned-event-surface). |
| [#34](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/34) — Simulated P2P scale | Verify every 2–8-peer scale point with canonical history under [#34](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/34). [#39](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/39) owns the browser scale points in the [receipt inventory](native-browser-matrix.md). |
| [#8](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/8) — SignalFish and browser integration | Keep the SDK optional. Qualify the actual candidate routes under [#39](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/39), [#75](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/75) and the [browser matrix](native-browser-matrix.md). |
| [#35](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/35) — Room membership | Verify frozen slots and incompatible backend/schema rejection before gameplay under [#35](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/35) and [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44). |
| [#36](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/36) — Binary relay | Verify bounded admission, retry ownership and original delivered bytes over native relay under [#36](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/36) and the [browser matrix](native-browser-matrix.md). |
| [#37](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/37) — WebRTC mesh | Verify original delivered bytes and route identity on direct channels under [#37](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/37) and the [browser matrix](native-browser-matrix.md). |
| [#38](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/38) — Route switching and browser lifecycle | Require same-room fallback, bounded recovery and explicit teardown or terminal failure under [#38](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/38) and [#75](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/75). |
| [#39](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/39) — Browser matrix | Run candidate direct/relay and four-seat lifecycle cells at the declared pins and profiles. Use the [receipt inventory](native-browser-matrix.md) for missing cells and [#457](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/457) for physical Safari. |
| [#9](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/9) — Client API, performance and delivery | Accept the driver, packages and release evidence under [#40](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/40), [#43](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/43) and [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44). Keep the expert path available. |
| [#40](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/40) — Driver over session API | Qualify the native driver's thin callback surface and typed failures. Keep manual polling and ordered batches on the legacy path. |
| [#41](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/41) — Deterministic examples and documentation | Keep legacy examples. Use [#446](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/446) as the playable native baseline and repeat the installed-example check under [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44). |
| [#42](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/42) — Diagnostics and observability | Retain the legacy reader and export path. Qualify native diagnostic replacements under [#444](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/444) before retiring them. |
| [#43](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/43) — Measured hot paths | Publish candidate performance and memory bounds with long runs and repeatable allocation measurements under [#43](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/43). Prior [benchmarks](experiments/upstream-binding.md#performance) cover the experiment workload. |
| [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44) — Supported packaging and release | Bind coverage, prebuilt archives, clean installs, exports, platform/room receipts and reversal checks to one candidate. |
| [#10](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/10) — Advanced parity | Retain the legacy paths or defer to the feature's own gate below. |
| [#45](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/45) — Record and replay | Retain legacy recording and playback. Qualify native replay semantics and artifact compatibility under [#45](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/45). |
| [#46](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/46) — Runtime delay changes | Retain live retuning on the legacy path. Native launch fixes input delay at zero. |
| [#47](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/47) — Single-host spectator | Retain the authenticated legacy v3 flow. Qualify native confirmed-input publication and startup under [#47](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/47) before advertising it. |
| [#48](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/48) — Coordinated drop | Retain the legacy agreement and donor repair barrier. Native launch uses terminal disconnect. |
| [#49](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/49) — Spectator host failover | Defer to [#49](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/49). |
| [#50](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/50) — Reserved-slot hot join | Defer to [#50](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/50). |
| [#11](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/11) — Upstream maintenance | Continue upstream drift monitoring and require candidate requalification under [#53](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/53). |
| [#51](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/51) — Drift impact mapping | Keep source-revision-aware impact mapping. Review native boundary impact under [#53](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/53) for each pin advance. |
| [#52](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/52) — Drift notifications | Keep the existing deduplicated reporting workflow for native dependencies. |
| [#53](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/53) — Reviewed baseline upgrades | Re-run affected package, wire and coverage gates before moving the native pin. |
