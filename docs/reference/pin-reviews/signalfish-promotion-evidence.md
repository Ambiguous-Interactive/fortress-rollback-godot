# SignalFish server promotion archive review

The review compares server `3cd1173f6f6ecb758c7f672f00fa65cac4cfa2b1` with
`fc75b0e0622a39d5b1536aae5729b969c18d53ce`. The verifier rebuilds the
comparison from both immutable archives. It found 226 changed and 18 added
paths, of which 243 require decisions. The [archive report](server-fc75b0e0622a39d5b1536aae5729b969c18d53ce.json)
records the binding and every decision. Each decision cites a section below
and the candidate file digest.

## Verified server build

The root Cargo manifest and lockfile select the local server executable.
The candidate raises the package version to 0.14.0 and updates locked
dependencies. The reference build selects the binary with
`--locked --no-default-features`. Optional built-in TLS and the measurement
feature are outside this build. Build the verified source with Rust 1.99.1.

```sh
python3 scripts/reference/signalfish_build_server.py --cargo "$cargo" \
  --source "$server_source" --output "$out/build"
```

The verified candidate archive SHA-256 was
`16377adc6722d07ff25e3d787ae4835b7f34e57381c55dc8270078f2f982db9e`.
The clean and build processes exited zero on Linux arm64. The executable
SHA-256 was
`1e0acd1f758ce06bc5aa18cd974d21b623b1ac3a0eff08eba4c14bfc42ae673a`.
An offline attempt lacked locked `anyhow 1.0.105`. The same managed build
passed after downloading the missing locked crates.

## Promotion wire contract

The server adds a v3 `RoomOperation` command with `PromoteToMesh` and a
correlated `SessionPromoted` result containing the new generation. The
router dispatches the explicit operation. The reply uses the existing room
operation response path. Normal room operations keep their existing
variants. See [server protocol](https://github.com/Ambiguous-Interactive/signal-fish-server/blob/fc75b0e0622a39d5b1536aae5729b969c18d53ce/docs/protocol.md#correlated-room-operations-v3-only)
and [server implementation](https://github.com/Ambiguous-Interactive/signal-fish-server/pull/1897).

The previous Godot SDK at `a634bf7ee3c19fd81eb66eec56e089f963670d86`
had no room-operation sender. Its [closed result list](https://github.com/Ambiguous-Interactive/signal-fish-client-godot/blob/a634bf7ee3c19fd81eb66eec56e089f963670d86/addons/signal_fish/protocol/sf_session_types.gd#L61)
omitted `SessionPromoted`. The unmodified SDK decoder returned the following
on Godot 4.3 and 4.7.2.

```text
SessionPromoted: protocol_error ["RoomOperationResult result type is unknown: \"SessionPromoted\""]
AuthorityTransferred: room_operation_result
```

To reproduce the historical failure, install SDK
`a634bf7ee3c19fd81eb66eec56e089f963670d86` and pass this response to
`SFEvents.decode_text()`. Compare with SDK
`d285d38407e7858172cc1f0e63b785c618af5ff9`, which decodes the result.

```json
{"type":"RoomOperationResult","data":{"operation_id":"00000000-0000-4000-8000-000000000001","result":{"type":"SessionPromoted","data":{"generation":"00000000-0000-4000-8000-000000000002"}}}}
```

For the passing control on the previous SDK, use result type
`AuthorityTransferred` with `player_id` in place of `generation`.
The [online guide](../../online-example.md#verification) documents the live
Godot witness for success and refusal on the original sockets.

## Server promotion publication

The room event transaction checks the finalized relay room and confirms
that each routed seat supports Mesh and WebRTC. A successful explicit
request publishes one fresh reciprocal plan generation and records it for
later joins. Relay delivery continues. A roster change or capability
downgrade before commit refuses publication. The server default retains the
existing sticky selection for clients that never request promotion.

The upstream acceptance covers late leave and reconnect refusal and direct
WebRTC inputs through its native reference client. The Godot browser runs
cover successful promotion and incompatible-seat refusal. Late leave and
reconnect during promotion are in the upstream evidence below.
[Upstream results](https://github.com/Ambiguous-Interactive/signal-fish-server/issues/1889#issuecomment-7372898627)

## Server room assignment

The candidate reserves room publication through the coordinator and
restores the previous route and counters if assignment fails or is
cancelled. A pending assignment cannot issue relay stamps. Addressed
routing also checks the currently published room queue. The server
compiles these changes into the reference executable. Upstream tests
cover failed assignment, cancellation, stamp allocation, later successful
assignment and replaced publication. The Godot relay run covers successful
ordinary joins and gameplay through the server in its actual configuration.

## Game name validation

The server refuses whitespace-only game names. Names with internal spaces
remain valid. The new server test checks both cases. The Godot relay run
still uses an ordinary named room.

## Server measurement hooks

The changed close-waiter helper is behind `allocation-tracking` and
warms the waiter lists for upstream benchmarks. The reference server build
does not enable that feature.

## Reference clients and benchmarks

The upstream native, browser, Fortress and encoding experiments are
separate clients, test fixtures and project lockfiles. The Godot probes
install the pinned SDK and use Godot's native or exported WebRTC runtime.
None of these client or benchmark paths enters the local server build.
The upstream Godot profile checker is evidence for its reference
client's interoperability and does not replace the Godot acceptance.

## Vendored reference WebRTC

The SCTP change adds a captured startup regression test. The TURN change
adds a diagnostic and a regression test for two allocation stages. The
nested lockfiles and patches belong to the upstream reference transport.
The Godot integration uses the engine's WebRTC peer connection and the
local server's signaling and relay endpoints.

## Upstream verification

The upstream tests, fuzz targets and formal models support the review.
Their paths are outside the local server's binary build and the Godot
test runner. The related promotion tests are cited under their behavior
above. Upstream records explicit promotion as outside its formal projection.

## Upstream documentation

The upstream prose and examples describe the candidate's server and
protocol. They do not install or configure the pinned Godot runtime.
The promotion behavior relevant to this integration is recorded above.

## Upstream build and repository tools

The upstream workflow, benchmark configuration, release, and
repository-checking files are outside the selected binary's build.
The reference launcher uses this repository's pinned Rust toolchain, the
server's root lockfile, and a local runtime configuration.

## Existing relay gameplay

Run each pinned editor with the same server build receipt. Set `version` to
`4.3` or `4.7.2` to preserve both receipts and log sets.

```sh
python3 scripts/reference/signalfish_live_probe.py --offline --godot "$editor" \
  --server "$out/build/target/debug/signal-fish-server" \
  --server-source "$server_source" --build-receipt "$out/build/build-receipt.json" \
  --output "$out/native-relay-$version"
```

Each editor matched 76, 152 and 304 canonical comparisons in the two-,
four- and eight-seat rooms. All 16 injected late SDK events were
rejected. These runs cover existing native WebSocket relay gameplay.
