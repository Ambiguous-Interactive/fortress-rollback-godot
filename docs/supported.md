# Supported features

This page states what the shipped addon supports today, what it deliberately
does not, and which evidence backs each claim. It is the supported-release
declaration of [A5](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44);
the verification tiers and their budgets are in the
[verification policy](verification-policy.md), and the roadmap is in
[PLAN.md](../PLAN.md).

Nothing here promises a published release. A build of the addon candidate
identifies source bytes; the evidence below is what the repository has actually
executed. Two runtime surfaces share this page:

- The default `addons/fortress_rollback` addon is pure GDScript. It needs no
  native extension and covers the full match, replay, spectator, diagnostic and
  coordinated-drop feature set below.
- The optional native backend candidate installs a prebuilt GDExtension with the
  same driver callback surface. It uses the pinned upstream Fortress crate and
  remains opt-in until the default switch in
  [#444](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/444)
  completes.

## Default GDScript addon

### Runtime and platform

| Item | Supported | Evidence |
| --- | --- | --- |
| Godot 4.3 (minimum) | Yes, native and exported Web | Every CI gate that exercises the engine runs both pins |
| Godot 4.7.2 (current) | Yes, native and exported Web | Every CI gate that exercises the engine runs both pins |
| Linux | Yes | CI runs on Linux; the local witnesses are Linux |
| macOS, Windows | Not qualified | Native GDScript addon state-byte equality for those platforms is release work |
| Rust, C#, GDExtension | Not required | The default addon is GDScript only; Rust is a development oracle |

### Browsers for the GDScript addon

| Browser | Supported | Evidence |
| --- | --- | --- |
| Chromium 156.0.8078.4 on Linux | Yes, for the exported WebRTC witness | The exported Chromium witness runs 2/4/8-peer rooms on both pins in the merge qualification |
| Firefox 157.0 on Linux | Not qualified for release | Both Firefox matrices run on both pins in the nightly tier; release evidence remains issue #39 |
| WebKit | Not qualified for release | The [Linux GTK recording fixture](signalfish-webrtc.md) verifies rendered canvas output with implicit swap. The browser release matrix remains in issue #39. |
| Chromium–Firefox on Linux | Not qualified for release | Nightly covers alternating 2/4/8-peer rooms with a local STUN-only listener on both pins. Release evidence remains issue #39. |

### Match scope

| Item | Supported |
| --- | --- |
| Player count | 2 to 8, fixed for the lifetime of a session |
| Input width | 1 to 65536 bytes, fixed for the lifetime of a session |
| Prediction window | 0 to 128 frames |
| Sessions | Local sync-test, external-input, and fixed-membership byte sessions |
| Join and leave | Membership is fixed. A peer that leaves either ends the match or freezes its slot through the coordinated drop barrier |

The product limits above are not the differentially compared envelope: the
published [P2P supported network profiles](reference/p2p-profiles.md) name the
compared values per axis, the explicitly excluded profiles and the explained
divergences behind the zero-unexplained-divergence report.

### Transport

| Path | Supported | Notes |
| --- | --- | --- |
| In-process fake transport | Yes | Development and test fixture |
| SignalFish binary relay | Yes | Bounded queues, recipient filtering, explicit send pressure |
| SignalFish WebRTC direct bytes | Yes | Bounded delivery, packet lifetime fences, server-selected roles |
| Per-peer relay fallback | Yes | Routes unready direct links through the relay and restores ready links in the same session |

The SignalFish adapters are optional. The addon parses and runs without the
SDK installed; a game that uses them supplies the SDK objects described in
[SignalFish membership](signalfish-membership.md).

### Game-facing features

| Feature | Supported |
| --- | --- |
| Driver and expert session API | Yes, with typed statuses and lifecycle errors |
| Input delay increase during a match | Yes. A decrease is refused once the first sample is scheduled |
| Measured input-delay suggestion | Yes, advisory only |
| Deterministic recording and replay | Yes, versioned file format, checksum validation, backward and forward navigation |
| Confirmed-input spectator playback | Yes over an authenticated v3 byte envelope, including finalized disconnected status |
| Bounded diagnostics and desync artifacts | Yes, with downloadable evidence in the browser |
| Graceful peer drop | Yes, within the [scoped drop limits](peer-lifecycle.md#the-coordinated-drop); bounded donor transfer repairs missing actual rows when a survivor retains them |

## Optional native backend candidate

The native candidate links the pinned Fortress revision through GDExtension.
Game simulation, input encoding and complete snapshots stay in GDScript. The
candidate is opt-in: the default GDScript addon above remains the default
backend until the replacement gates and default switch finish. The authoritative
scope, archive digests and pending gates are in the
[native launch contract](native-launch-contract.md); the API is in the
[native migration contract](native-backend-migration.md).

Install a prebuilt desktop or Web archive into a clean example project with the
validated installer described in
[Native setup](../experiments/gdextension/README.md#install-and-use). The
installer validates the runtime snapshot, attribution, target and host
architecture before writing. Android emulator and iOS Simulator archives use the
platform qualification flow in the same guide.

### Qualified candidate scope

| Item | Qualified candidate |
| --- | --- |
| Engine pins | Godot 4.3 and Godot 4.7.2 |
| Hosted targets | Linux x86_64, Windows x86_64, Apple Silicon macOS (universal archive; Intel execution not qualified), Android emulator, iOS Simulator, and single-threaded Web on both pins |
| Browsers | Chromium 156.0.8078.4, Firefox 157.0, Playwright WebKit 27.2 (Playwright 1.64.1), Chromium/Firefox, Chromium/WebKit and Firefox/WebKit on Linux at both pins |
| Rooms | 2, 4 and 8 seats on direct mesh and forced relay, plus four-seat startup fallback, closed direct link, recovery and overlapping replacement across all six browser profiles |
| Driver | `FortressDriver.configure_native`, ordered save/load/simulate callbacks, four bytes per slot, fixed 2–8 slots, zero input delay, upstream default prediction window, shared endpoint layouts on Linux |
| Local sync test | `configure_native_sync_test` with 2–8 local slots, four-byte rows, zero delay and check distance two |
| Transport and lifecycle | SignalFish direct WebRTC bytes, binary relay, relay fallback, terminal disconnect and clean Leave, bounded queue and retry ownership |
| Stock Rust interoperability | Two slots, one per peer, the pinned upstream protocol, four-byte inputs, zero delay, default prediction window and matching slot order |

The [current target qualification](native-launch-contract.md#current-target-qualification)
passed all 12 hosted jobs on both pins, and every downloaded archive passed the
shared validator. Each target compared 40 original confirmed input rows and
canonical snapshots in both slot roles, and each restore or encoding control
failed at its declared boundary. The
[same-candidate browser matrix](native-browser-matrix.md#remaining-acceptance)
replayed 120 rooms from 12 Web artifacts at candidate `21dc6109`: every archive
has SHA-256 `490c5ac9e6d14e7f5417a99119f4a20c9778085c784feccfd7b41979c139756f`,
matching the target qualification Web archive, and every room used the pinned
stock SignalFish server.

### Native candidate limits

The native candidate does not yet replace the GDScript replay, spectator,
coordinated-drop, live input-delay or detailed-diagnostic paths. Those features
remain available through the default GDScript addon. Physical signed mobile
exports, physical Safari and the default backend switch have separate gates
below.

## Explicit exclusions

These are not supported today. Each one names the issue that owns the remaining
work, so a reader can tell an unfinished feature from an unsupported one.

| Feature or limit | Issue |
| --- | --- |
| Native backend as the default driver; published native release | [#444](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/444), [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44) |
| Native replay, spectator, coordinated drop, runtime delay changes and diagnostic replacements | [#45](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/45), [#47](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/47), [#48](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/48), [#46](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/46), [#444](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/444) |
| Physical signed Android and iOS exports | [#452](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/452) |
| Physical Safari on Apple devices | [#457](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/457) |
| Live SignalFish spectator networking, identity and routing | [#47](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/47) |
| Redundant spectator hosts and failover | [#49](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/49) |
| Hot join and session reactivation | [#50](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/50) |
| Automatic coordinator takeover during peer drop | [#48](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/48) |
| Transparent reconnect after a disconnect | [#38](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/38) |
| Native in-place ICE restart and established-route ICE failure observation | [#638](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/638), [#612](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/612) |
| Native live relay congestion, asymmetric sustained-load routes and room modes outside the qualified matrix | [#38](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/38), [#75](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/75) |
| Natural-expiry native relay timing investigations | [#498](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/498), [#542](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/542), [#561](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/561) |
| Mixed legacy Godot and upstream Rust wire compatibility | [#30](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/30) |
| Legacy GDScript addon Firefox, WebKit and mixed-browser release qualification | [#39](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/39) |
| Legacy GDScript addon macOS and Windows release evidence | [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44) |
| Upstream parity for the excluded features | [#13](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/13) |

A release may not advertise a feature that this page does not list as
supported, and the parity ledger must explain every gap.
