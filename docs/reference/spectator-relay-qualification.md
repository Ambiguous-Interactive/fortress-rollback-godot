# Native spectator relay dependency qualification

Issue [#131](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/131)
requires an exported Fortress spectator game over SignalFish.
The historical experiment below qualifies the SDK's normal native relay path only.
The [Fortress native witness](#fortress-native-witness) now exercises the production
Fortress adapters with a separate authenticated loopback control fixture. Neither
experiment qualifies exported spectator games or the complete lifecycle matrix.
The [exported Chromium room](#exported-chromium-spectator-room) qualifies viewing alongside two live browser seats on both engine pins.

## Executed sources and results

Measured on 2026-10-23, Linux arm64:

| Input | Revision or result |
| --- | --- |
| Current SDK and unchanged upstream drill | `dc5302b43053e6439d4d89cb89a9666111510936` |
| Fixed server | `182cb234c7aa601be3c2aad881948b3c5b853aaa` |
| Reviewed SDK comparison | `db7d30f228d8d564adcb2eb38d5983bf6b9877ac` |
| Reviewed server negative control | `9c2fb8fa635a69241b8ccf38be651d561fef7434` |
| Current SDK, fixed server, Godot 4.3 | Exit 0; eight spectator cases and Direct recovery pass |
| Current SDK, fixed server, Godot 4.7.2 | Exit 0; same complete case inventory passes |
| Reviewed SDK addon, fixed server, Godot 4.3 | Exit 0; same complete case inventory passes |
| Reviewed SDK addon, fixed server, Godot 4.7.2 | Exit 0; same complete case inventory passes |
| Current SDK, reviewed server, Godot 4.3 | Exit 1; `timed out: live roster join`; no case success |

The reviewed SDK comparison copies its 28 addon files from the verified pinned
archive. Every relative filename and SHA-256 matches that archive. It uses the
unchanged current drill and project warning configuration, rather than claiming
that this newly added drill existed in the old SDK revision.

The fixed server was built with Rust 1.94.0 using
`cargo build --locked --no-default-features --bin signal-fish-server`.
Its revision-keyed target tree is outside the scratch source tree.
The binary SHA-256 is
`84334ca8e66bbd95a43b6e6d9e9527d1a3f334090a5c0ab489269f1e46b6dcbf`.
The old-server control uses the existing pinned build receipt and verifies its
binary SHA-256, `501b4858cd57b547e692eaeb0ddf9239081685d721dcd0dcb9c856df3dcba556`.
Its failure occurs after spectator admission: live player membership never arrives.

Each engine matches the executable extracted from its digest-verified archive
in [pins.json](pins.json). Executed engine SHA-256 values:

| Engine | SHA-256 |
| --- | --- |
| 4.3 | `8b8d7c6089d8b4238e6ec872f027ef1a4bfc5241ddb5f8aec452b058368d255b` |
| 4.7.2 | `3fcb80f4fe794e3859360eb641d8c41d8ffe2c2e54ba1981e55a76851d5ed1f4` |

The two candidate source inventories and the server executable remain unchanged
across both runs. Each run starts a separate server process, waits for its local
socket, and terminates and waits for that owned process after the drill.

Machine-local artifacts are
`.cache/scratch/spectator-qualification/qualification.json`,
`.cache/scratch/spectator-qualification/pinned-sdk-qualification.json`,
`.cache/scratch/spectator-qualification/sdk-4.3.log`,
`.cache/scratch/spectator-qualification/sdk-4.7.2.log`, and
`.cache/scratch/spectator-qualification/old-server-sdk-4.3.log`.
The receipts retain source inventories, commands, executable hashes, exit codes,
and the complete marker list. These artifacts are diagnostics, not a baseline gate.

## Reproduce the drill

Use separate source checkouts at the exact SDK and server revisions above.
The SDK script is
[`tests/smoke/run_live_server_acceptance.gd`][drill].
The upstream [instructions][instructions]
describe the same public SDK boundary.

1. Check out server `182cb234c7aa601be3c2aad881948b3c5b853aaa` and build it
   with the command above. Use the pinned Rust executable and a shared
   revision-keyed `CARGO_TARGET_DIR`; do not put build output in each run folder.
2. Copy `config.example.json` to a run-owned config. Set `port` to an available
   loopback port; set `session.default_topology` to `host` and
   `session.enable_webrtc` to `false`. Enable
   `protocol.enable_rkyv_game_data` and `protocol.enable_protobuf_game_data`.
   Set `rate_limit.max_room_creations` and `rate_limit.max_join_attempts` to 1000.
3. Start the built server with that config in `SIGNAL_FISH_CONFIG_JSON` and
   `RUST_LOG=error`. Wait for the local socket while checking the process is live.
4. Run each verified engine against SDK `dc5302b4`:

   ```sh
   godot --headless --path <sdk-checkout> --script res://tests/smoke/run_live_server_acceptance.gd -- ws://127.0.0.1:<port>
   ```

5. Require exit zero, no engine errors, and exactly the complete markers below.
   Stop and wait for the server before the next engine run.
6. For the pinned-SDK comparison, copy the reviewed SDK addon into a separate
   minimal project with the current SDK project configuration and unchanged
   drill. Compare all addon files to the verified pinned archive before execution.
   Repeat against the same fixed server with both engines.
7. For the old-server control, retain the current SDK and replace only the
   executable with the hash-checked reviewed server. Require exit one,
   `timed out: live roster join`, and no spectator success marker.

The upstream script has eight-second phase deadlines and a two-minute watchdog.
The experiment additionally imposes a 150-second subprocess deadline.
Its ten required markers, in order, are:

```text
LIVE_SPECTATOR_PASS v2 json decoded=false
LIVE_SPECTATOR_PASS v2 message_pack decoded=false
LIVE_SPECTATOR_PASS v2 message_pack decoded=true
LIVE_SPECTATOR_PASS v3 json decoded=false
LIVE_SPECTATOR_PASS v3 message_pack decoded=false
LIVE_SPECTATOR_PASS v3 message_pack decoded=true
LIVE_SPECTATOR_PASS v3 rkyv decoded=false
LIVE_SPECTATOR_PASS v3 protobuf decoded=false
LIVE_DIRECT_PASS refresh successor relay gameplay
LIVE_SERVER_ACCEPTANCE_PASS
```

The drill verifies cached spectator baseline before the callback, live roster
join/leave, lobby readiness, public GameStarting, sender and encoding identity,
unchanged spectator role, absence of personalized plans, and voluntary leave.
It requires `spectator_relay` in v3 ProtocolInfo. The v2 result applies only
to this measured deployment; v2 alone cannot advertise that capability.
The Direct case separately verifies endpoint refresh, host succession, Relay
reset, and subsequent gameplay. It supplies no spectator rollback evidence.

## Historical pin review and remaining acceptance

[SDK PR #373](https://github.com/Ambiguous-Interactive/signal-fish-client-godot/pull/373)
is merged. SDK main Runtime CI [39993743131](https://github.com/Ambiguous-Interactive/signal-fish-client-godot/actions/runs/39993743131),
LLM Harness, and Docs Validation all pass at `dc5302b4`.
The remaining SDK [#368](https://github.com/Ambiguous-Interactive/signal-fish-client-godot/issues/368)
work concerns concurrency, delivery pressure, and room-switch races.

Candidate server main CI [39951100611](https://github.com/Ambiguous-Interactive/signal-fish-server/actions/runs/39951100611)
fails its Dependency Audit job. `cargo-deny` and root/native/fuzz `cargo-audit`
reject `ctutils 0.4.3`, advisory `RUSTSEC-2026-0385`; the reported solution is
`>=0.4.4`. Successful local relay execution does not clear that gate.

The current SDK changes only two addon scripts relative to the reviewed pin.
They add spectator read-only send guards, clear stale seated identity when
installing a spectator baseline, and track player epochs for mesh fencing.
Normal relay receipt already works with the reviewed addon against the fixed
server. These lifecycle changes still require their own review and acceptance.

The complete SDK diff spans 40 files. The server diff spans 529 files, including
48 under `src`, plus protocol/build/dependency changes and vendored RTC code.
An unreviewed whole-source upgrade would include much more than spectator routing.
The native experiment left these requirements for the following implementation:

- Resolve or explicitly adjudicate the candidate server audit failure upstream.
- Review server spectator routing, baseline-before-publication ordering, protocol
  capability, delivery generation, detach, and all other drift before advancing pins.
- Review SDK read-only guards, stale seated identity, player epochs, and mesh fences.
- Build a bounded Fortress spectator adapter without seating viewers or changing
  player confirmation. Use fresh authenticated stream identities and agreed keys.
- Run actual exported games on both engine pins: host rollback, pause/catch-up,
  lost tail, strict expiry, host loss, and fresh-room replacement.
- Retain the upstream differential/model and concurrent-publication limitations
  in [#47](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/47)
  and #131 until their required evidence exists.

This evidence removes uncertainty about normal SDK receipt against the fixed
server. It does not close #131 or advertise live Fortress spectator support.

[drill]: https://github.com/Ambiguous-Interactive/signal-fish-client-godot/blob/dc5302b43053e6439d4d89cb89a9666111510936/tests/smoke/run_live_server_acceptance.gd
[instructions]: https://github.com/Ambiguous-Interactive/signal-fish-client-godot/blob/dc5302b43053e6439d4d89cb89a9666111510936/docs/testing.md#live-server-acceptance-opt-in

## Fortress native witness

Run `scripts/reference/signalfish_spectator_live.py` after building the current
pinned server. Supply the build receipt, source tree and verified editor used by
that build's integration run:

```sh
SERVER_SOURCE=".cache/reference/$(python3 -c 'import json; print(json.load(open("docs/reference/pins.json"))["sources"]["server"]["root"])')"
python3 scripts/reference/signalfish_spectator_live.py \
  --godot godot \
  --server .cache/reference/results/signalfish-server-build/target/debug/signal-fish-server \
  --server-source "$SERVER_SOURCE" \
  --build-receipt .cache/reference/results/signalfish-server-build/build-receipt.json \
  --output .cache/reference/results/spectator-live
```

Repeat with each pinned engine. The launcher matches the supplied editor bytes
against its verified release archive. It verifies the server build provenance,
SDK archive, authored helpers and copied sources before execution, then rechecks
those identities after stopping the owned server and control service.
Each run first publishes an `in_progress` receipt and clears its previous logs.
After teardown, `spectator-live.json` records the terminal verdict. A failed run
exits nonzero and keeps the failure phase, scenario and hashes available from
that attempt. If teardown also fails, the receipt records the cleanup error
with its owner. The browser log retains the observer output and traceback.

The native process opens two seated SDK sockets and one separate read-only
spectator socket. The production `FortressSignalFishSpectatorHost` sends OFFER,
confirmed rows and END through the real SignalFish server. The production viewer
relay receives the actual SDK-attributed bytes. The viewer never obtains a seat.

A bounded loopback HTTP fixture uses fresh host and viewer bearer capabilities.
The host binds admission to the SDK's actual spectator roster. The viewer obtains
the original state, neutral input, dimensions, seed, rules, stream identity and
key through its authenticated admission response. ACCEPT returns through that
separate authenticated service, then reaches the production publisher's
`receive_accept()` boundary. Foreign capabilities and another viewer identity
must receive HTTP 403. Altered state, seed, rules, neutral input, dimensions and
digest must fail the viewer's configuration checks before playback.

Success requires all 48 original canonical boundaries, actual host rollback,
viewer-specific physical binary receipts, eight paused host frames, bounded
catch-up and clean final completion. The independent expected-state calculation
uses the original scripted input transcript. The seated host's confirmed frontier
must finish at frame 47 and its SDK roster must remain two players.
The same native flow runs three final-drain failure controls with `--late-signal`:
`spectator_join_failed`, `spectator_left` and selected `spectator_disconnected`.
Each must exit at the expected late failure without printing a success marker.

Use `--departure host` or `--departure viewer` for physical socket-loss cells.
At host frame 20 the viewer is paused with at least two actual buffered rows.
The selected SDK client closes its socket. The surviving remote SDK must report
that exact host or viewer departure through the real server before success.
Both cells require terminated playback with unchanged canonical bytes and a
stopped publisher. Viewer departure additionally requires the seated host to
repair its original inputs and advance through canonical boundary 21.
Use `--departure host-after-end` to close the host after the viewer accepts
authenticated END and every declared row, with at least two rows still waiting
for playback. The viewer observes the exact host UUID depart through SignalFish,
then compares the remaining canonical boundaries through clean completion at 48.
The host's confirmation remains 47. These cells and the final-drain controls
run on both pinned native engines in CI.

Both SDK roles run in one native process. Seated remote input uses an injected
schedule, and spectator data and admission use real sockets with a development
identity fixture. The [exported Chromium room](#exported-chromium-spectator-room)
drives both seats and the viewer in their own browser contexts. The remaining
loss and restart matrix, production admission service and upstream semantic
acceptance stay in #131 and #47.

## Browser admission control boundary

`Control(allowed_origin="http://127.0.0.1:PORT")` enables one exact browser
origin for the development admission fixture. Supply the actual served page's
origin, including its port. The default refuses browser-origin requests and
preserves the native originless HTTP flow.

A valid browser preflight permits GET/POST with Authorization and Content-Type.
Foreign, opaque (`null`) and duplicate origins are refused; no wildcard origin
or ambient credential access is enabled. Origin permission does not grant a
role: the host and viewer still need their separate bearer capabilities.

Run the ordinary bounded HTTP controls with:

```sh
python3 -m unittest discover -s scripts/reference -p test_spectator_control.py
```

The actual Chromium fetch test runs when both explicit tool paths are supplied:

```sh
FORTRESS_PLAYWRIGHT_PACKAGE=/absolute/path/to/node_modules/@playwright/test \
FORTRESS_CHROMIUM_EXECUTABLE=/absolute/path/to/pinned/chrome \
python3 -m unittest discover -s scripts/reference -p test_spectator_control.py
```

It serves two local origins and exercises authenticated admission, ACCEPT and
host retrieval through real browser preflights. It also verifies wrong-role,
foreign viewer/room/stream identity, foreign-origin and unapproved-header rejection. Completion discards queued ACCEPT
and refuses its replay without increasing accepted controls. Without both tool paths, this
browser case is explicitly skipped; the HTTP controls still run.

This qualifies the fixture's browser HTTP boundary only. It does not execute an
exported Godot game, establish independent host/viewer browser lifetimes or
qualify SignalFish browser spectator routing. Those requirements remain in #245.
The fixture continues to leave production identity policy to the application.

## Exported Chromium spectator room

`signalfish_spectator_live.py --browser-viewer` gives the host, remote seat and
viewer separate Chromium contexts in the release Web export. Each seat owns a
production peer session and an SDK WebSocket. The runner passes a room code
and a frame allowance between seats. The remote seat trails by three frames
so the host predicts before its original input arrives over the relay.

The host uses its own application capability to admit the selected SDK
spectator UUID. The viewer uses its separate capability to read its admission
and return ACCEPT over authenticated cross-origin HTTP. The remote seat has
neither bearer capability. OFFER, original confirmed rows and END travel over
the actual SignalFish binary relay. The viewer stays outside the seated roster.

Both seats verify each original input byte and status and independently check
their repaired final state. At the SDK send boundary the host refuses one
seated relay packet and the first spectator row. The real socket must accept
both exact byte sequences on retry, including spectator frame zero. The viewer checks every canonical boundary,
buffers a paused tail, catches up within its step budget and consumes END.
A healthy room checks all 48 original rows and confirmation 47. The controller
observes each participating WebSocket close before publishing a successful room receipt.
The receipt binds the SDK, server, engine, Web template, Chromium, launched
scripts, export and retained logs to the result.

### Coordinated peer drop

Run the same launcher and server arguments with `--browser-viewer --browser-fault coordinated-drop`
on both pinned Godot editors. A fourth context supplies a third seated player.
All three seats confirm the same first seven original rows, then the third seat
stops rollback traffic. Its original SDK socket and roster entry stay present.
The two surviving seats exchange the ready certificate and commit over SignalFish
relay, agree cut frame 6, and finish with confirmation 47.

The production host publishes all 48 rows to the viewer. The viewer checks the
authenticated stream identity, original input bytes, and finalized status of each
row. The departed slot repeats its input at the cut with `DISCONNECTED` status
starting at frame 7. Independent canonical state checks run at each playback
boundary. The viewer consumes END before the completion POST, and the
controller verifies closure of all four sockets.

Repeat with `--browser-fault coordinated-drop-status-control`. This changes
only the 41 disconnected statuses to confirmed and signs the altered rows for the
same stream. The first wire mismatch must be row 7 and the first canonical
mismatch boundary 8. Every altered playback checkpoint must match the separate
reference for those statuses. The expected rejection sends no completion POST.
These cells are opt-in.

Add `--browser-fault initial-state` for a controlled altered admission state,
or `--browser-fault room-identity` for admission naming a foreign room.
Both must reach the exported viewer's state/membership rejection before ACCEPT or
playback. Independent control state remains unaccepted before host teardown and
after HTTP shutdown; typed viewer observations prove zero simulation callbacks,
including rejected attempts. A healthy control must complete all canonical comparisons. CI runs
the healthy, altered-state, foreign-room, viewer-departure and host-departure cells on Godot 4.3 and 4.7.2 with pinned Chromium.

Add `--browser-fault viewer-departure` to close the exported viewer's actual
WebSocket from Chromium after a canonical pause with at least two buffered rows.
The browser must report the SDK disconnect, terminated playback, discarded ingress
and unchanged frame, canonical bytes and simulation count after another driver call.
These synchronous effects are checked before relay polling can discover the closed socket.
The browser controller closes the viewer's socket once the paused viewer
and host are ready. The host observes the server departure at frame 20,
stops publication and records its first successful step from that frame.
Both seats confirm the remaining original samples and reach boundary 48.
The browser controller separately proves it closed a live socket; a synthetic SDK
signal or receipt field alone cannot satisfy this cell.

Add `--browser-fault host-departure` to close the selected exported host's
socket after the viewer reports an authenticated canonical buffered pause.
Both seats verify their original confirmed prefix through boundary 20 before
closure. The remaining seat and viewer each observe the exact host UUID depart
through the server. Before explicit relay polling, the viewer
attempts another driver step and requires terminated playback, discarded ingress,
unchanged frame, canonical bytes and simulation count. Its own socket stays connected.
The host independently requires disconnected transport and stopped publication.
Both engine pins run this cell in CI. A mutation disabling only the selected-host
lifetime callback must fail the before-poll playback check; later polling cannot
supply the immediate-callback evidence.

Add `--browser-fault host-replacement` or `--browser-fault viewer-replacement`
to use a fourth Chromium context. Its export boots before the original game.
It starts the SDK only after the selected original socket is observed closed.
The SDK must assign a fresh identity in the same room while the original
surviving sockets stay live. The new participant replays the original room or viewer
registration. The application control returns HTTP 409 `occupied`.
The host capability attempts to admit the actual replacement UUID. HTTP 400
`invalid_admission` refuses the change, and the original viewer capability reads
back the same selected admission. The original exact ACCEPT returns HTTP 403
`wrong_lifetime`.
The host replacement also checks that `/take` returns an empty result.

A replacement host sends the original buffered row to the surviving viewer.
For a viewer replacement, the original host sends the same observed row to the
replacement socket. The receiving SDK reports the expected sender and original
bytes. The original viewer proves playback remains terminated while the
replacement socket is still live. The surviving seat also verifies its original
confirmation before the controller closes the replacement socket. The receipt
records the adopted SDK room identity, both participant identities and the row hash.

Pass `--late-signal SIGNAL` with `--browser-viewer` to inject one SDK callback
after the viewer compares all 48 original rows and consumes END. The three
controls emit `spectator_join_failed` or `spectator_left` on the viewer SDK,
or `spectator_disconnected` on the host SDK for the selected viewer UUID.
The viewer stays connected through rejection. The browser report requires
the exact final-audit failure, a nonzero exit, and no completion POST.
Both seats keep confirmation 47 and verify 48 original rows. All three
sockets close. The merge-group qualification runs these controls and the
healthy room on both engine pins.

Add `--browser-fault lifecycle` with `--browser-viewer` to exercise two
successive rooms on the same owned SignalFish server. Before startup, the
first viewer polls its SDK without servicing the relay. Four identical OFFERs
from the original host publisher occupy one 88-byte queue slot. The first
poll processes one OFFER and generates one ACCEPT. The fixture drops that
ACCEPT after reporting successful delivery to the relay. No further ACCEPT
appears until the host's next OFFER. That OFFER produces the same ACCEPT,
which crosses the authenticated admission service and enables row publication.
The viewer compares both original frame-zero inputs and the canonical state.

The first host confirms 48 original rows and publishes authenticated END.
After admission, the viewer
holds relay service while its SDK receives row zero and one keepalive, then row
one and four copies of the same keepalive. A marker on the same socket closes
each receive window without entering the spectator queue. Each hold retains one keepalive
ahead of the original row. Service drains both packets and the viewer later checks
the confirmed input bytes, statuses and canonical state for both frames.

The witness withholds
only row 44 while the later rows travel over the real relay. After draining
the available prefix, the viewer verifies 42 original canonical states.
An extra driver step stalls with no change to state or simulation count.

The remote seat sends the exact held row through its SDK socket. The viewer
rejects its sender and verifies that liveness did not change. The selected
host then sends those same bytes. The viewer verifies the live receive queue
contains that row, one retained keepalive after receiving four identical copies,
and the exact startup OFFER.
It polls exactly at the original host deadline. The
preceding poll at deadline minus one microsecond still succeeds. Expiry
discards all three queued packets, leaves playback unchanged and generates
neither an ACCEPT nor a completion request. The test injects monotonic protocol time at the boundary and uses
the live SDK to establish actual packet arrival and attribution.

The second room starts only after the first browser and all three sockets
close. Independent admission issues fresh room, player, viewer and stream
identities. The new viewer holds and services a single OFFER as the startup
control, then returns its first ACCEPT through the admission service.
The new selected host sends the exact retired row before any
new gameplay. The new viewer records the envelope rejection, unchanged
liveness and unchanged initial state. It then verifies all 48 fresh
canonical states. The receipt binds the one row digest across both rooms.
The same merge-group lane runs the healthy control and lifecycle case on
both pinned editors.

The Chromium qualification covers two seated players and one viewer on both
engine pins.
The [browser matrix](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/39)
tracks additional browser and player-count coverage. The application owns its
production identity policy.
