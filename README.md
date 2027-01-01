# Fortress Rollback Godot

A **Godot integration** for [fortress-rollback](https://github.com/wallstop/fortress-rollback)
— a fortified, deterministic, GGPO-inspired rollback networking library — targeting
**Godot 4.x**. The default addon is pure GDScript and needs no native extension.
An optional native backend candidate links the pinned upstream Rust crate through
GDExtension.

> [!WARNING]
> This project is in an early development phase and has not published a supported
> release. The default GDScript addon implements local sync-test and external-input
> rollback, fixed-membership byte sessions, optional SignalFish relay and WebRTC
> delivery, replay, spectators and diagnostics. The optional native candidate has
> hosted target and six-profile browser qualification at both pinned editors, but
> it remains opt-in. See [supported features](./docs/supported.md) for exact scope
> and exclusions.

## AI-Assisted Development Notice

This repository is developed with heavy AI-assistance and carries a generic
**agentic harness** (inspired by
[unity-helpers](https://github.com/wallstop/unity-helpers)):

- Every agent front-end (Claude Code, Codex, Copilot, OpenCode, Cursor,
  Gemini CLI, Windsurf, Cline, ...) reads a **thin pointer file** that
  delegates to a single canonical context document.
- The canonical context and all skills live under [`.llm/`](./.llm/context.md).
- Skills follow the open [Agent Skills](https://agentskills.io) `SKILL.md`
  standard, with generated discovery stubs under `.claude/skills/` and
  `.agents/skills/`.
- Every file in the harness is capped at **300 lines** (hard limit), enforced
  by tests, git hooks, and CI.

See [`.llm/context.md`](./.llm/context.md) for the full operating manual.
[GitHub operations](./.llm/skills/github-operations/SKILL.md) use authenticated
MCP first and authenticated `gh` CLI for capability gaps.

See the [native launch contract](./docs/native-launch-contract.md) for the
optional native candidate scope and evidence, and the
[upstream Rust binding experiment](./docs/experiments/upstream-binding.md)
for exported mixed-peer tests and a comparison with the GDScript port.

## Quick Start

Run the [offline example](./docs/offline-example.md) with Godot 4.3 or newer:

```sh
godot --path . res://examples/offline/offline.tscn
```

Move the two players with WASD and the arrow keys. The example uses the shipped
driver and complete integer snapshots while sync-test repeatedly rewinds gameplay.

Run the [packet-loss example](./docs/peer-example.md) with two independent byte sessions:

```sh
godot --path . res://examples/peer/peer.tscn
```

Move players with WASD and the arrow keys. Toggle packet loss, reordering or a
partition to observe prediction stalls and recovery. Delivery runs in process.

Create a clean Godot project containing the runtime addon plus the offline,
integration, peer, spectator and online examples, then open it in Godot:

```sh
python3 scripts/reference/clean_project.py --project /path/to/new-project
```

The project opens on the offline sync-test. It includes a production Web export
preset; pass `--main-scene res://examples/online/online.tscn` to open the online
scene, which explains how to install SignalFish. Its replay and diagnostic
viewers work without a server or SDK. Pass `--addon-archive` to stage a built
[addon candidate](./docs/package.md) from the same checkout instead.

Try the [delayed spectator example](./docs/spectators.md) to watch a corrected host
stream while the host keeps playing. Press P to pause and catch up the viewer.
Delivery runs in process; live spectator networking remains planned.

For matches that continue after peer loss, enable the
[graceful coordinated drop policy](./docs/peer-lifecycle.md#the-coordinated-drop).
The guide separates supported behavior from the remaining physical-departure and upstream-parity gates.
Hot join and session reactivation remain unavailable; see [supported features](./docs/supported.md#explicit-exclusions).

For an addon-only install, [build and verify a candidate archive](./docs/package.md).
A desktop or Web native archive installs into a clean example project through
[the native setup guide](./experiments/gdextension/README.md#install-and-use);
mobile simulator archives follow the platform qualification flow there.

The [supported features](./docs/supported.md) page separates the default GDScript
addon from the optional native candidate and states the supported Godot versions,
targets, browsers, player counts, transports and explicit exclusions.

To add rollback to your own game, follow the [integration guide](./docs/integration.md).
It covers inputs, snapshots, the frame loop, stalls, errors and sounds that must not replay after rollback.

Try its [playable effects example](./docs/integration.md#try-the-effects-example):

```sh
godot --path . res://examples/integration/integration.tscn
```

Move with A/D or arrows and fire with Space. Press 1/2/3 to delay remote input;
watch predicted flashes disappear while confirmed effects play once. R restarts.

For a browser game, follow the [online example guide](./docs/online-example.md)
to install the optional SignalFish SDK and export `examples/online/online.tscn`.

Create a room and share its code with another player. Both players ready up;
the host starts the game. WASD or arrow keys move your player. The scene uses
WebRTC with relay fallback and shows confirmation, stalls and terminal failures.
Leave and create a fresh room to restart.

Select **Record replay** before Ready to save the match. After leaving, choose
**Watch replay** to open the downloaded file and play, pause, step or restart
without a server. [Preview the viewer](./docs/images/replay-viewer.png).
Captured diagnostic downloads can also be
[reproduced offline](./docs/diagnostic-reproduction.md) to locate a differing state byte.

Contributor tooling:

```sh
# Install git hooks (blocks commits that break the harness)
make hooks

# Validate the entire .llm harness
make lint-llm

# Run the harness self-tests
make test-llm

# Regenerate the skills index + agent discovery stubs
make llm-index
```

## Implementation and verification

[PLAN.md](./PLAN.md) defines the roadmap and supported product contracts.
[Reference baseline](./docs/reference/README.md) documents verified source/tool
pins and reproducible upstream/native/web probes. The
[interface ADR](./docs/contracts.md) and [evidence policy](./docs/verification-policy.md)
define the next implementation gates. These development artifacts do not imply
that a supported release is available. The [native launch contract](./docs/native-launch-contract.md)
records the qualified candidate surface, its remaining gates and the legacy
compatibility dispositions.

The [session guide](./docs/session.md) documents the shared expert engine,
bounded snapshots and thin game driver. The [raw input queue](./docs/input-queue.md)
provides bounded per-player history.
The [protocol codec](./docs/protocol.md) specifies bounded binary messages for
the byte session layer, with independent native and exported-Web vectors.
The [fixed-peer handshake](./docs/handshake.md) consumes those bytes, validates
agreement and peer identity, and reports synchronization progress or specific
mismatches. Protocol time and request tokens come from the caller.
The [byte session guide](./docs/peer-session.md) connects that handshake,
[bounded input exchange](./docs/input-exchange.md) and the shared game driver.
The application selects delivery and drains bounded packet/event/diagnostic queues.
The [optional SignalFish membership seam](./docs/signalfish-membership.md) freezes
room UUIDs into stable player slots and validates SDK plans before mesh setup.
The [SignalFish relay adapter](./docs/signalfish-relay.md) delivers opaque binary
packets with bounded queues, recipient filtering and explicit send pressure.
The [SignalFish WebRTC adapter](./docs/signalfish-webrtc.md) owns bounded direct
bytes through the SDK mesh. The [fallback coordinator](./docs/signalfish-fallback.md)
keeps mixed direct/relay paths in one session and restores ready direct links. Live browser recovery and the release matrix remain separate gates.
Run `make test-godot` for unit tests or `make queue-probes GODOT=/path/to/godot`
for direct pinned Rust/Godot queue comparisons. `make handshake-probes` compares
actual upstream handshake observations with the Godot endpoint.
`make p2p-probes` compares real upstream sessions through packet faults. Rust is development-only.

## License

[MIT](./LICENSE)
