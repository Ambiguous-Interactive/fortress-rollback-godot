# SignalFish WebRTC byte delivery

`FortressSignalFishWebRTC` delivers the existing rollback protocol through the
optional SDK's `SFWebRTCMesh.get_multiplayer_peer()` byte interface. It uses the
same frozen [membership](signalfish-membership.md), peer handshake and simulation
engine as [binary relay](signalfish-relay.md).

The adapter also accepts [a receiver callback](signalfish-fallback.md#use-a-different-rollback-backend).

## Configure and service direct delivery

Install the pinned SignalFish SDK separately. Configure membership and attach
the plan adapter after joining the room, before its first plan. Wait for a validated mesh plan and
the SDK multiplayer peer before configuring byte delivery:

```gdscript
const Direct = preload("res://addons/fortress_rollback/transport/signalfish_webrtc.gd")
var direct: Direct = Direct.new()
var options: Direct.Options = Direct.Options.new()
options.max_packet_bytes = 1024
var code: int = direct.configure(mesh, membership, plan_adapter, peer, options)
if code != Direct.Code.OK:
    return ERR_UNAVAILABLE
```

Set the handshake options' `max_packet_bytes` no higher than the transport's. The peer session sizes input
batches from it, and the transport refuses larger packets, which stalls the match after a long backlog.

Keep SDK Nodes alive. The application owns SDK and mesh polling; direct delivery
services the multiplayer peer. Reserve packet consumption for this adapter.
Assigning the peer to a `MultiplayerAPI`, or calling `get_packet()` elsewhere,
can steal protocol packets and invalidate the ownership contract.

Retain a drained peer batch until `enqueue_batch()` accepts it in full. This is
the same ownership rule as the relay adapter:

```gdscript
var retry_batch: Array[Peer.Packet] = []

func service_direct(now_us: int) -> void:
    client.poll()
    mesh.poll()
    if retry_batch.is_empty():
        retry_batch = peer.drain_outbox()
    var accepted: int = direct.enqueue_batch(retry_batch)
    if accepted == Direct.Code.OK:
        retry_batch.clear()
    elif accepted != Direct.Code.BACKPRESSURE:
        handle_transport_failure(accepted)
        return
    var result: Direct.Result = direct.poll(now_us, next_handshake_token)
    if result.code not in [Direct.Code.OK, Direct.Code.BACKPRESSURE]:
        handle_transport_failure(result.code)
```

An outgoing batch larger than the empty queue's packet or byte capacity returns
`TOO_LARGE`. Split it in order if each packet fits on its own. A fitting batch
that must wait for current output to drain returns `BACKPRESSURE`.

`Peer` is the `FortressPeerSession` preload from the membership guide.
`next_handshake_token(from_uuid)` supplies unique owned 16-byte tokens for
multi-round handshakes; a single-round handshake can omit the callback.
The callback may return `null` or exactly 16 bytes. Other values latch
`INVALID_ARGUMENT` before copying or retaining token data.
Continue polling/stepping the peer, and drain its events and transitions.
Protocol clocks remain injected and monotonic. WebRTC does not advance gameplay.

Valid packets from a different session, sender or connection incarnation are
discarded and counted in `status().rejected`. They cannot refresh peer liveness
or terminate the current match. Receive work remains bounded, and rejected
bytes and callback tokens are released. Malformed current-channel packets
retain the existing `PEER_FAILURE` policy.

## Channels and readiness

The pinned SDK calls `create_mesh()` with default channel configuration and
`add_peer()` without overriding its unreliable lifetime. Godot creates three
default channels. Direct rollback bytes select transfer channel zero with
`TRANSFER_MODE_UNRELIABLE`, which chooses the built-in unordered channel.
Protocol control packets use that same path; handshake retries, cumulative ACKs
and retained input redundancy provide recovery.

[Godot 4.3 documents](https://docs.godotengine.org/en/4.3/classes/class_webrtcmultiplayerpeer.html)
the default unreliable lifetime as one millisecond, passed as `maxPacketLifetime`.
This is not `maxRetransmits = 0`. The SDK's introductory single-channel comment
does not describe the actual engine configuration.

The real browser audit found an engine option spelling mismatch: its default
`maxPacketLifetime` is ignored by the browser, which expects `maxPacketLifeTime`.
Install the shipped connection factory before any mesh plan creates connections:

```gdscript
const Connection = preload("res://addons/fortress_rollback/transport/signalfish_webrtc_connection.gd")
const Multiplayer = preload("res://addons/fortress_rollback/transport/signalfish_webrtc_multiplayer_peer.gd")
mesh.peer_connection_factory = Connection.create
mesh.multiplayer_peer_factory = Multiplayer.create
```

Each connection wrapper owns one native lifetime. The SDK creates a fresh wrapper
through this factory when rebuilding a peer. Calling `initialize()` again on a used
wrapper closes the old connection and returns `ERR_ALREADY_IN_USE`, including after
failed initialization. Use `Connection.create()` for the replacement. Closed wrappers
refuse signaling and suppress late SDP, ICE and data-channel callbacks. This prevents
old callbacks from entering a replacement connection's signaling lifetime.

The GDScript wrapper delegates to the actual browser peer connection and
corrects the channel option at creation. The direct adapter verifies channel
properties before sending. The multiplayer peer factory also makes SDK removal
idempotent when Godot already removed a failed channel's peer. Present peers still
use the engine's normal removal path. Install both factories before the first plan.
Browser constructor observations, rather than the
configured dictionary alone, establish the resulting reliability policy.

SignalFish relays ICE candidate strings without their media identifier. The
connection wrapper resolves an omitted identifier from the current remote SDP
section at the supplied index after Godot accepts the description call. Firefox requires this identifier; Chromium's
acceptance of an empty identifier does not establish interoperable delivery.
Explicit identifiers and native error codes keep their normal delegation.
Initialization, close and synchronous description refusals clear the lookup.
Godot's Web API returns before the browser finishes applying SDP. The wrapper
preserves that asynchronous error contract; an accepted call does not prove
that the browser later accepted the description.

The lookup retains at most 64 sections, 256 ASCII characters per identifier and
65,536 SDP characters. These bounds govern omitted-identifier recovery; an
explicit identifier still goes directly to the engine. Missing, duplicate,
malformed or out-of-range mappings return `ERR_INVALID_PARAMETER`.

An endpoint must have all default channels open before publication. Queue and
socket pressure preserve the exact outgoing FIFO head for retry. Packet and byte
limits bound application ownership; send and receive budgets bound each service
call. Recoverable peer publication pressure retains the incoming packet and its
handshake token. It must not starve bounded outgoing ACK service.

The default packet limit is 1,200 bytes. Larger protocol configurations must
fit that direct-path limit; relay has a different size budget. The adapter retains
one refused incoming packet. Remaining packets stay in the engine's channel
buffers; the receive budget limits application reads per call, not engine polling.

Size send and receive work together for the roster and actual polling interval.
Slow full-mesh service can receive both retry inputs and their ACKs from every
remote peer. Raising only the send budget can grow a FIFO of stale packets even
without network loss. The browser witness exercises both default 8-send/8-receive
and selected 32-send/32-receive budgets, with eight bounded transport polls per
yielded host turn. The deterministic delayed-delivery integration test exercises
default budgets at 300 ms host turns. A single poll at that cadence accumulates
stale retries and ACKs; these measurements do not guarantee arbitrary caller throughput.

## Identity, lifetime and failures

Packets are attributed by the multiplayer peer's numeric sender ID and resolved
through frozen UUID membership before entering the peer decoder. Unknown/local
IDs, oversized packets and unexpected channels are refused. The core decoder
still validates session, connection and protocol sender identity.

Direct delivery belongs to one validated plan generation and multiplayer-peer
instance. A monotonic local revision also fences replacements that return to the
same generation or change offerer roles. A replacement plan or mesh teardown fences queued bytes. Disconnect,
room replacement and membership changes require an explicit new rollback session.
Call `direct.detach()` before releasing SDK objects, then detach the plan adapter.

The [fallback coordinator](signalfish-fallback.md) switches individual failed links
to relay and restores ready direct links within the same peer session. Exported
Chromium verifies mixed delivery under single-link send pressure and across
physical channel loss and replacement within the accepted plan. With the pinned
SDK, set `SFWebRTCMesh.pair_recovery_enabled` before attachment to enable same-plan
replacement. The GDScript online example gives each replacement attempt eight
seconds in mesh rooms with more than two seats so offers, answers and ICE can
finish while the affected pair continues over relay. Retain the existing peer session and its confirmed history as
the link goes through relay and returns to direct service. A different room,
plan lifetime or SDK connection still requires explicit recovery as described
in [S4](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/38).

## Platform and evidence limits

Browser exports use the browser's WebRTC implementation. Native Godot requires
an independently installed WebRTC implementation; the GDScript addon supplies
none. Native injected tests establish adapter behavior, not native ICE support.
Use a single-threaded Compatibility-renderer export and serve its `.wasm` with
the correct MIME type. HTTPS production pages require compatible secure
SignalFish WebSocket hosting. Loopback development evidence does not prove
internet traversal, TURN availability or the full release browser matrix.

The real-browser witness and scoped acceptance evidence are recorded in
[session 013](../progress/session-013-webrtc.md).

Run the development witness after building the pinned server with the
[relay guide](signalfish-relay.md)'s source-bound build command:

```sh
SERVER_SOURCE=".cache/reference/$(python3 -c 'import json; print(json.load(open("docs/reference/pins.json"))["sources"]["server"]["root"])')"
python3 scripts/reference/signalfish_webrtc_probe.py \
  --server .cache/reference/results/signalfish-server-build/target/debug/signal-fish-server \
  --server-source "$SERVER_SOURCE" \
  --build-receipt .cache/reference/results/signalfish-server-build/build-receipt.json \
  --output .cache/reference/results/signalfish-webrtc
```

The launcher verifies pinned engines, templates and selected browser archives. It runs
both engine pins by default; `--godot` requires one matching `--version`.
Independent Chromium processes run 2/4/8-player matches and observe actual
channel traffic and closure. Synthetic send drops/delays exercise recovery;
snapshot corruption must fail at an original-input canonical comparison.

The clean two-peer Chromium/Chromium room holds the first original input at
the browser receiver after a predicted step. Three consecutive SDK and
application polls must admit that input once with its original bytes and
sender, then consume nothing on the next two polls. Sends stay within the
queue and per-poll limits. The game keeps the same frame, state bytes and
rollback load count throughout the polls.

After the channels, peer connections and signaling sockets close, both pages
dispatch a synthetic late message using input bytes seen during direct play. Subsequent SDK and adapter polls admit no traffic, leave the
queues empty and preserve confirmed state. This covers application polling
after teardown in [#37](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/37).
For the established ICE failure qualification in
[#612](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/612),
add `--ice-failure` to the command above and use a separate output directory.
This opt-in Chromium run requires `turnserver` on PATH. Use UDP by default or
add `--ice-turn-protocol tcp` to test a lost TURN socket. Each run uses the
same local TURN listener for three independent two-player rooms. These rooms
exercise healthy play, unreliable-channel closure, and termination of the
TURN process during a pending correction. Chromium reports the client-to-TURN
protocol as `relayProtocol` and the relayed candidate's protocol as `udp`.
The launcher checks both endpoints' selected candidates and keeps SignalFish
connected through the interruption.

The `signalfish-webrtc-ice.json` receipt records trusted events from
`RTCPeerConnection` and the selected `RTCIceTransport`, plus channel
readiness, adapter refusal and session expiry. The last valid receive and
two endpoint polls bracket the strict disconnect deadline. Each refused
enqueue records the exact caller-owned batch through acceptance or expiry,
including packets appended before a retry. Qualification requires ICE
`failed`, lost channel readiness, and adapter refusal in that order before
expiry. The command exits 1 for unqualified outcomes and retains both peers'
observed sequences.

With Chromium 156.0.8078.4 and both editor pins, each healthy peer compared
38 original canonical states. Each channel-only room reported backpressure
after its first channel closed with ICE still connected. Every route-cut
peer kept the confirmed prefix and the pending correction at frame 7.

| Browser to TURN | Route-cut observation | First adapter refusal after action | Peak pending per peer |
| --- | --- | ---: | ---: |
| UDP | ICE stayed connected and all channels stayed open until expiry. | Absent | 1 packet, 62 bytes |
| TCP | Both ICE state APIs reported `disconnected`, then `connectionState` reported `failed` and channels closed. | 186–203 ms | 18 packets, 1,242 bytes |

Both editor legs printed `session_expired_before_ice_failed` for UDP and
`connection_failed_before_ice_failed` for TCP. The local receipts under
`.cache/scratch/session311-ice-final-{udp,tcp}/` have these SHA-256 digests.

| Route | Receipt SHA-256 |
| --- | --- |
| UDP | `5f188cb811d17ce10f2bd2c367a36766eb6cf5b96be94fdae4c77f8330bace5d` |
| TCP | `470859f6c6e2d2382617e3c987a76d6f248882707cd6a8d1775ca7d28279bd20` |

Chromium 156.0.8078.4 reports revision `f842f52ef39fd97b449eb27cff414bf05a98ddce`.
At that revision, Blink maps every native ICE `failed` notification to
`disconnected` before updating the public transport state. The peer
connection's public ICE state derives from those transport states during
route loss. A route cut on this pin cannot expose `failed` on the selected
public `RTCIceTransport`.
[Transport state mapping](https://chromium.googlesource.com/chromium/src/+/f842f52ef39fd97b449eb27cff414bf05a98ddce/third_party/blink/renderer/modules/peerconnection/rtc_ice_transport.cc#220) ·
[Peer connection ICE state](https://chromium.googlesource.com/chromium/src/+/f842f52ef39fd97b449eb27cff414bf05a98ddce/third_party/blink/renderer/modules/peerconnection/rtc_peer_connection.cc#3014)

A separate browser-only run selected the same local TURN TCP route type and
exchanged data after end-of-candidates. After the fixture cut, Chromium
logged the remap twice. The selected transports emitted trusted public
`disconnected` events 18.7 and 20.0 ms after the cut mark. Both still
reported `disconnected` after 23 seconds.

Pinned Firefox 157.0 also missed the existing two-second game deadline for
both route cuts in a browser-only run with ongoing channel sends. TCP
reported DTLS failure and channel closure about 6 ms after the cut mark.
Both public ICE APIs still reported `connected` after 23 seconds. UDP
first reported public ICE `disconnected` about 9.62 seconds after the cut
mark. Neither Firefox route produced a public ICE `failed` event.

Issue #612 remains open for a trusted public ICE `failed` event before
teardown. These browser observations leave the launcher qualification and
session deadline intact.

The clean Chromium pair also covers one real SDK generation change in the
same room. After the match confirms frame 38, one page sends an
original frame-40 INPUT and the recipient holds it at the browser message
listener. A third SDK client joins the finalized room through the public
join-only operation. Both original clients stay signed in and receive the
new server generation on their original sockets. The fixed roster requires
an explicit restart. The recipient verifies that Godot clears the receive
callback observed during the live control while the channel remains open
and before the first channel close call. Dispatching the exact
held bytes on the retired channel yields zero calls to that callback. Three
polls refuse service with empty queues and preserve the endpoint frontiers,
confirmed history and game state. The earlier live control dispatches its
held bytes through the same seam and records one Godot callback and one
admission.

The pinned server exercises this
[late-join plan contract](https://github.com/Ambiguous-Interactive/signal-fish-server/blob/3cd1173f6f6ecb758c7f672f00fa65cac4cfa2b1/src/server/ready_state_tests.rs#L2760-L2771).

For the retained-roster cases in
[#37](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/37),
run the clean Chromium command with `--label clean --plan-replacement roundtrip`
or `--label clean --plan-replacement offerer`. Use a separate output directory
for each case. Both replace only the two-player room's late-join scenario.

The harness captures each page's original plan from the fixture server and
dispatches controlled copies at the browser WebSocket listener after a real RTC
input has arrived. The stock Godot socket and SDK decoder consume these plans.
Each case repeats the original plan first. The round trip then changes the
generation and returns to the original. The offerer case reverses both roles at
the same generation. The controller waits for the applied revision and offerer
map after each plan. It withholds signaling for the synthetic intermediate
generation and releases the final negotiation after both peers apply its plan.

Both pages must retain the same SDK multiplayer peer, open a new set of three
physical channels, and keep the original signaling socket and frozen roster.
The old input handler must detach before the first channel close. Once the new
channels open, the adapter bound to the initial plan must refuse three polls.
The receiver stages the observed datagram in the old native receive queue
and replays it on the retired channel after replacement. The retained
multiplayer peer must have no packet waiting on its replacement link. The
sender queues the exact same bytes on the old adapter and reclaims them after
three refused polls. Both confirmed histories must match the original inputs.
A standalone application must explicitly restart its rollback transport after
either authority change.

On a Chromium pair the launcher overlaps independent labels while their live
pages stay within one eight-player room's page count, the busiest shape a
hosted runner already proves (the packed wave still multiplies browser
processes, so the constrained-CPU measurement in the job-time record pins
the packed gates on two CPUs). Every label keeps its own rooms, validators,
logs and timeouts, and the receipt lists records in label order. An interrupt
in the joining caller cancels every active label's tree before the workers
join, so the wave ends within cleanup time instead of at each member's own
deadline; ordinary per-label failures keep the join-all naming in label
order. A Firefox pair keeps the fully serial run its shared display
placement pins. Label walls, not receipts, are what shrink.
Mixed runs use both default and selected work budgets. They inject one-link send
pressure and correlate the same input bytes across physical direct and addressed
relay delivery. A fallback-disabled control must fail the gameplay watchdog.
Automatic CI retains source, tool, export and log inventories with its receipts.

Select `--browser-pair firefox` for two independent Firefox processes or
`--browser-pair chromium-firefox` for alternating Chromium and Firefox peers.
Both selections retain the baseline player counts, fault controls, canonical
comparisons, rollback, queue bounds and physical teardown checks. The repeated
poll and late-message checks run in the clean two-peer Chromium/Chromium room.
The receipt records both pinned process versions and each peer's browser.

Firefox uses the pinned Playwright Ubuntu 24.04 archive and needs a display for
WebGL. Install dependencies with `playwright install-deps chromium firefox`, then
install `xdotool`, then prefix the command above with `xvfb-run -a` and select the desired browser pair.
Chromium continues to use headless rendering. Firefox headless mode lacks WebGL
in the tested Linux environment. Xvfb changes display availability, while all
WebRTC and signaling traffic still uses real browser sockets. The launcher places
each owned Firefox window 80 pixels to the right of the previous client. This
keeps a visible strip of every window, since fully obscured X11 WebGL windows
stop rendering even when `document.hidden` is false. A unique page title selects
only the launcher's own windows before navigation. Receipts record the verified
window geometry, display bounds and WebGL preferences. Hidden-tab suspension and
operating-system behavior remain separate lifecycle acceptance work.

For the asymmetric recording label, use two independent headed Playwright
WebKit processes on Ubuntu 24.04. Install Xvfb and Coturn, then use the
[locked Playwright install](reference/README.md) to install the packages.
Install the WebKit bundle and its system dependencies with the WebKit CLI.

```sh
node .cache/reference/browser/node_modules/playwright-webkit/cli.js install --with-deps webkit
```

With the pinned server built as above, run both Godot pins with this command.

```sh
build=.cache/reference/results/signalfish-server-build
server_source=".cache/reference/$(jq -er .sources.server.root docs/reference/pins.json)"
xvfb-run -a -s '-screen 0 1920x1080x24' python3 scripts/reference/signalfish_webrtc_probe.py \
  --browser-pair webkit --label recording-asymmetric \
  --server "$build/target/debug/signal-fish-server" --server-source "$server_source" \
  --build-receipt "$build/build-receipt.json" --output .cache/reference/results/webkit-asymmetric-recording
```

The local STUN listener enables direct ICE before the scheduled relay phases.
The default WebKit fixture disables scene drawing while the Godot Web runtime,
browser ICE, SignalFish sockets and console error checks continue to run.
The launcher checks the installed wrapper and all GTK files against the
repository-pinned runtime digest from the published bundle. It lists those paths
and records the native version separately from Playwright's compatibility
version. For rendered runs, the selected Node package decodes screenshots
independently of the browser launch.

Append `--render-profile pinned` to qualify rendering on the official
single-threaded release templates. The launcher verifies the exported
JavaScript and WASM against each official template and records both hashes.
Each peer must present the initial scene and the color derived from its
verified history. The withheld room shows the last common confirmed
boundary. Browser errors, history, relay and teardown checks still apply.
Use the same profile with `--browser-pair chromium` for the Chromium control.

Run the three recording profiles on hosted Ubuntu 24.04 x86_64 for both
Godot pins with a focused Nightly Axes dispatch.

```sh
gh workflow run nightly.yml --ref main -f webkit_recording=true
```

Each engine artifact includes native CPU, GTK, Mesa and Xvfb details, the
display geometry and depth, and separate logs and receipts for rendered
WebKit, draw-disabled WebKit, and rendered Chromium.

Playwright Core 1.65.1 selects WebKit revision 2388 for this lane. On Ubuntu
24.04.3 ARM64, the stock Godot 4.3 and 4.7.2 animated exports changed their
compositor pixels from red to blue with zero WebGL errors. Godot 4.8 RC 1
also passed this minimal scene. The runs used headed WebKitGTK 2.55.0,
GTK 4.14.5, Mesa 25.2.8 and Xvfb 21.1.12 at 1920×1080×24.
[Playwright source pin](https://github.com/microsoft/playwright/blob/v1.65.1/browser_patches/webkit/UPSTREAM_CONFIG.sh) ·
[Stock WebKit acceptance](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/567)

The rendered witness passed the changing, neutral and withheld rooms on
both engine pins. Each of the twelve endpoints showed the initial marker
and the expected canonical final pixel. The changing and neutral rooms each
submitted 257 frames per peer, checked 255 confirmed prefixes and compared
the decoded replay with the original inputs. The withheld room stopped at
frame 151 and showed the last common boundary at 144. Every endpoint closed three data
channels, two peer connections and its one WebSocket. The receipt rejects
any browser errors and retains the original asymmetric negative controls.

Both Godot pins also passed the three rooms with rendered and draw-disabled
WebKit on native Ubuntu 24.04 x86_64. The hosted jobs used AMD EPYC 9V45 CPUs,
WebKitGTK 2.55.0, GTK 4.14.5, Mesa 25.2.8 and Xvfb 21.1.12 at
1920×1080×24. They recorded the same frame cutoffs and compositor checks.
[Hosted WebKit receipts](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/actions/runs/46471341109)

The same official 4.3 and 4.7.2 exports logged a framebuffer self-blit on
Playwright WebKit revisions 2287, 2359 and 2370. The
[standalone WebGL page](reference/webkit-animated-blit.html) isolates the
failure from Godot. Serve the checkout locally and open
`/docs/reference/webkit-animated-blit.html` in a headed browser.

```sh
python3 -m http.server 8000 --bind 127.0.0.1
```

On revision 2370 the page records a successful first blit and 19 results of
`1282` (`INVALID_OPERATION`) across animation callbacks. Each one-variable
control records zero errors across 20 blits. Use `?mode=same-frame` to run all blits in
one callback, `?mode=texture` to target another user framebuffer, or
`?mode=discard` to omit drawing-buffer preservation. Revision 2388 and the
pinned Chromium reported zero errors in all four cases. The WebKit source
between the Playwright pins includes an ANGLE update. The exact change
responsible for the result remains unverified.
[WebKit ANGLE update](https://github.com/WebKit/WebKit/commit/c1cc89887139ed4e99d55797349b9b1617271aca).

Merge qualification runs the complete Chromium witness against both engine
pins. Nightly runs the Firefox witness and the eight original gameplay and
negative controls with alternating Chromium–Firefox peers on both pins.

For alternating peers, install Coturn alongside Xvfb and xdotool. The launcher
starts a verified UDP STUN-only listener on the host's IPv4 interface. Set
`FORTRESS_STUN_EXECUTABLE` to use a specific `turnserver` binary or
`FORTRESS_STUN_ADDRESS` to select a local IPv4 interface. The receipt includes
the listener binary digest, SignalFish ICE settings, and STUN log digest.
Browser release qualification stays in [S5](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/39).
