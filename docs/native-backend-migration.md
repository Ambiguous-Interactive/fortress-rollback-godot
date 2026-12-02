# Native backend migration contract

[Issue #444](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/444) owns the switch to upstream Fortress.
Use this contract to qualify a native candidate and review changes to the release scope.
The [supported features](supported.md) still apply to projects using the GDScript addon.

## Session boundary

The game owns simulation, input encoding, and complete deterministic state.
The native class owns prediction, confirmation, rollback requests, snapshot cells, and upstream packet encoding.
The Godot driver owns the tick loop, transport routing, callback dispatch, and game-facing lifecycle.
Keep input data and game snapshots in byte arrays. Do not depend on native memory layout or object identity across callbacks.

Use the existing driver shape as the migration entry point. Keep game callbacks synchronous and ordered.
A save returns the complete snapshot of the requested frame before that frame advances.
A load restores the requested snapshot and reports success. Advance consumes one ordered row of input bytes and statuses.
The native adapter copies snapshot bytes at the boundary. A failed callback stops the step and ends the match.
Corrective load and advance callbacks can run during a waiting tick. Only a newly completed frame consumes the pending local input.
Publish lifecycle events after stepping, so application callbacks cannot start a second step inside the current one.

| Contract | Experiment evidence | Candidate gate |
| --- | --- | --- |
| Session construction | Two slots, one local slot and one remote address, zero input delay, upstream default prediction window | Validate a frozen roster of 2–8 total slots. Qualify multiple local slots and document the accepted prediction and delay settings before exposing them. |
| Inputs | Exactly four bytes per slot. The witness encodes its sample as little-endian u32. | Begin driver qualification with the four-byte schema. Identify the schema and game rules before session start. Projects using other widths stay on the legacy addon until they adopt a compatible schema or an additional width qualifies. |
| Sync test | Two through eight local slots, check distance two, checksummed snapshots | Preserve divergence reporting and qualify local sync tests with real game callbacks. The checksum-free experiment entry point is for benchmarking. |
| Transport | Bounded queues for one pre-associated endpoint. The exported test uses an HTTP-to-UDP bridge. | Preserve authenticated endpoint association, receive and send bounds, and draining during synchronization and stalls. Qualify direct, relay, and mixed routes separately. |
| Disconnect | The callback status can represent disconnected input. | Define how the driver reports interruptions, prediction stalls, room departure, and history loss. A disconnected input status alone gives no guarantee about coordinated drop. |

See the [experiment API](../experiments/gdextension/README.md) for the methods that exist today.

The opt-in driver entry point is `FortressDriver.configure_native(endpoints, game, snapshot_limit)`.
The input array lists endpoint IDs in frozen slot order. Use zero for local slots
and assign every authenticated remote endpoint a stable ID from 1 to 8. An
endpoint can own multiple slots. Supply four bytes per local slot in ascending
slot order through `step_local(now_us, inputs)`. The installed-addon witness
covers consecutive and interleaved shared slots, including sparse endpoint IDs.
After a waiting result, pass the same sample or omit it with an empty byte array.
Drain and route native datagrams with `drain_native_packets()` and
`receive_native()` even during waits.
`receive_native_result()` distinguishes full queues from rejected packets
so a transport can retry the original datagram after servicing the driver.
`native_terminal_endpoint()` returns the configured remote endpoint ID from
the first native disconnect. It returns zero until an endpoint is known,
including after a room departure or when running with an older native addon.
The driver uses the existing `save_state`, `load_state` and
`simulate_frame` callbacks and expires views when each callback returns.
Calling `terminate(reason)` during a callback aborts the step with `TERMINATED`
and emits `step_completed` at the last committed frame after the callback returns.
Later `step_local()` calls also return `TERMINATED`. Read `StepResult.reason`
for the original cause, including when a callback or the backend stopped the match.

For a local check, use `configure_native_sync_test(players, game, snapshot_limit)`
with the matching native addon. It accepts 2–8 local slots, four bytes per slot,
zero input delay and an upstream check distance of two. Call `step_local()` with
one sample per slot. No datagrams are exchanged. The confirmed frame is the
last completed local input frame. A step can replay earlier frames before advancing.
The binding hashes saved bytes inside upstream Fortress. A mismatch stops the
driver with `DESYNC` and the earliest mismatched frame reported by upstream. A
failed game callback gives `CALLBACK_FAILED` with the callback frame and kind.
Older addon binaries that lack the mismatch query return `UNSUPPORTED` at setup.

The installed Linux package witness runs each roster twice with the same 48
input rows. It compares saved and completed state bytes against uninterrupted
execution, requires two-frame restores and detects separately omitted PRNG and
pending-event state. It also checks failure and cancellation during a restore.
Use the [platform qualification command](../experiments/gdextension/README.md#reproduce).

On both Godot pins, the Chromium release export runs the same fixture twice
at two and eight local slots using the installed Web addon. Each run compares
48 completed frames and 93 saves against uninterrupted state. It records 45
two-frame restores and 90 resimulated inputs. The separate omission controls
report `DESYNC` at frame 2 without consuming the next forward input.
The canceled restore reports frame 1 and expires its reader during the callback.
The workflow uploads the browser, callback and module evidence per editor.

The [playable example](online-example.md#try-the-native-backend) selects the
backend explicitly and uses one local slot per participant. The SignalFish
room namespace includes the pinned backend, input and game schema, room size
and initial route. Both byte routes add the same 16-byte room/roster tag.
The raw binding used for stock Rust interoperability carries no room tag.

The exported four-player cases cover a missing startup link, a sustained
gameplay outage and temporary direct closes. Each compares at least 40
confirmed input rows and canonical snapshots. The sustained outage holds
gameplay on both routes until native disconnect while the SDK roster stays
intact. The temporary close holds replacement signaling while the pair
exchanges gameplay over relay. Once released, a fresh reciprocal channel
carries gameplay over WebRTC without changing the accepted plan or room.
Unaffected links stay direct throughout.

The overlapping close cell closes two pairs in one match, discards the first
replacement Offer for one pair, and requires gameplay on both fresh links.
It runs in the full room suite for each selected profile on both Godot pins.
The receipt identifies each replacement by its exact signaling envelope and
reciprocal ICE credentials. A local control withholds all replacement Offers
for the second pair. It reports the missing pair after proving traffic on the
first replacement and checking any WebKit send failures against the exact
reciprocal channels that closed.

WebKit receipts distinguish application channel close calls, channel close
events and peer connection close calls. Each observation keeps its browser
timestamp and controller receipt, even when the final page read times out.
Tagged send diagnostics list the matching reciprocal route and the possible
gap to each observed stage when the page clocks are bounded. The exact send
attempt also carries the channel's readiness and queued bytes sampled immediately
before calling the browser send. Missing samples leave this evidence empty.
Ordinary mesh departures require each survivor to acknowledge that gameplay
has stopped before the leaver closes its connections. The witness checks that
the SDK removes the intended peer. WebKit also records the SDK's `player_left`
signal, the peer factory's `remove_peer` entry and whether the peer was still
registered. The receipt joins these observations to the exact reciprocal route.
Nonce-matched same-origin HTTPS exchanges bracket each page clock with
controller receipt and response timestamps. The receipt keeps the HTTPS and
debugger samples so an ambiguous interval can be reproduced. For an ordinary
departure, a fresh SCTP abort on the tagged sending channel qualifies when
its reciprocal connection has closed. The clock-order proof requires at least
2 ms between the latest possible connection close and the earliest possible
send.

To isolate a hosted browser failure on both Godot pins, select the room in the
manual workflow dispatch.

```sh
gh workflow run gdextension-experiment.yml -f qualification=chromium-webkit -f cell=relay:8
gh workflow run gdextension-experiment.yml -f qualification=chromium-firefox -f cell=mesh-recovery-overlap:4
```

The run name identifies the browser profile and room. Keep the default `cell=all`
for full browser qualification. Selecting one room with the default platform
profile runs that room in Chromium on Web.

Use the traced server for an exact packet comparison on the same cell.

```sh
gh workflow run gdextension-experiment.yml -f qualification=firefox -f cell=relay:8 -f relay_trace=true
```

To bound browser frame arrival against native expiry, select a receive mode
with `relay_trace=true` and an explicit relay cell.

```sh
gh workflow run gdextension-experiment.yml -f qualification=chromium-firefox -f cell=relay:8 -f relay_trace=true -f relay_receive=chromium-frames
gh workflow run gdextension-experiment.yml -f qualification=firefox -f cell=relay:8 -f relay_trace=true -f relay_receive=firefox-frames
```

Use `chromium-frames` for Chromium or Chromium–Firefox. In mixed rooms it
collects both Blink and Gecko observations. Use `firefox-frames` for a profile
with Firefox when you only need Gecko observations. The default
`relay_receive=none` keeps the wire-only trace. Use the CPU affinity in the
room receipt when comparing with a local expiry on a fixed mask.

On Linux, run a matched four-seat Chromium pair to qualify a slow addressed
recipient. `TRACE_BUILD_RECEIPT` names the receipt from
`scripts/reference/signalfish_build_trace_server.py`. `ADDON` names the complete
pinned Web addon archive. Use a fresh `OUTPUT` directory.

```sh
for version in 4.3 4.7.2; do
  for mode in healthy held; do
    python3 scripts/reference/native_online_probe.py --version "$version" --cell relay:4 \
      --browser-pair chromium --trace-chromium-socket --physical-relay "$mode" \
      --relay-trace-server "$TRACE_BUILD_RECEIPT" --addon "$ADDON" --output "$OUTPUT/$version/$mode"
  done
  python3 scripts/reference/validate_physical_relay.py \
    "$OUTPUT/$version/healthy/native-online.json" "$OUTPUT/$version/held/native-online.json"
done
```

The validator binds the proxy socket to its seated UUID and the exact addressed
carrier. The proxy holds that carrier after reading it. Repeated TCP samples
measure later bytes queued behind the hold. The validator requires an unaffected
link to admit input during the hold and measures browser message to native
admission separately from server queue residence. It counts sender attempts and
requires zero local refusals for this scenario. The separate `partitioned_batch`
control checks the refused destination, exact bytes, FIFO ownership, and
successful retry. [Online example test](../tests/unit/test_online_example.gd)

The validator checks the corrective LOAD
and full ADVANCE snapshot before the later input hold against an independent
replay of the original inputs. The healthy room, wrong UUID, and wrong proxy
socket must all fail the congestion check.

The traced run builds the pinned server with receipt hooks on each Godot pin.
Its build command sets optimization level 1 for the instrumented server crate
to reduce the time spent encoding a full receipt.
The job artifact includes the build receipt and log, the browser log, and any
published server scope and packet snapshot. Pair each traced run with a stock
run at the same revision, browser profile, and room size to measure overhead.
The browser receipt counts valid native room broadcasts separately from
addressed packets. Validate the native header before filtering and decode
sender identity only for the recipient's own traffic.

The per-room server log prints one `relay receipt timing` JSON row for
each completed publication attempt. Match its request generation and selected
links to the controller's `controller_timing`. The server row records request
observation, the locked state cutoff, snapshot completion, buffered JSON
serialization and the result of rechecking the request and renaming the
snapshot. A superseded request has `published: false`.

The matched eight-player Firefox 4.3 captures used CPUs 0–2 and the same
three-second controller deadline.
[Original receipt](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/blob/8d7cf5c30e9369a6a72a1752d36e43c987bd8152/before-relay-8-server-trace.json.gz)
[Optimized receipt](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/blob/8d7cf5c30e9369a6a72a1752d36e43c987bd8152/after-relay-8-server-trace.json.gz)
[Server and controller timings](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/blob/8d7cf5c30e9369a6a72a1752d36e43c987bd8152/README.md)

On deadline failure, the browser log retains `relayServerControllerTiming`
and any `relayServerRecoveryTiming`. The matching generation may have opened
before the deadline and then missed it during read, close or parse.
The reader checks its deadline before calling the selection predicate and
records when that predicate returns.
A timely open proves the atomically published snapshot was already available. A late open
or an older generation alone leaves publication timing unresolved. Use the
server row to locate time spent waiting for the snapshot lock, collecting the
snapshot, serializing it or publishing it. Compare elapsed intervals within
each clock and join the observations by generation and links. The interval
from server request observation to serialization completion is before the
rename. If it equals or exceeds the controller interval from request start
to the deadline, the publication missed the deadline. The server can observe
the request only after the controller starts writing it.

Ordinary receipts include up to 128 records per directed link and stage.
When a native expiry identifies links to diagnose, the browser and server
publish only those links. Browser SDK and native histories expand to 512
records per link and family. Browser wire and server limits are described
below. Counts and omissions still describe the full stream.
The reporter pins the latest natively accepted input and quality report
on each directed link. The expiry checkpoint publishes those original
stamps and any earlier raw arrival and SDK observations. The failure
receipt joins them to retained sender and server evidence and lists
each missing stage. The expiry checkpoint also preserves the SDK queue
depth and the current and peak intervals between Godot service starts.
These timings use the reporting page's Godot clock. A pre-poll depth of
`-1` means this service turn did not sample the queue before expiry.
A later expiry can fall outside the upstream link
selection. Its receipt identifies that scope, and its original browser
observations remain available independently of the general relay trace.

`releaseEvidence.expiries` follows the controller receipt order. Each row
lists the pages whose release completions and target-frame history responses
reached the controller before that expiry receipt. The reporter's target-frame publication is
compared with its own expiry on the page clock, even if the console message
reaches the controller later. An absent, mismatched or equal-time publication
leaves that comparison unknown. The same receipt records the first SDK removal
observation and intentional Leave dispatch on the controller clock.

For each pinned packet with a unique retained server write, `relayExpiryTraffic`
lists subsequent retained writes on the same directed link and packet family.
The server write ordinals order those writes. The browser observations list
which message, decoder, SDK and native ordinals came strictly before expiry
or at or after expiry, using the recipient's page clock. Inspect the joined
receipt for the corresponding timestamps and native admission codes. Empty
lists show the limits of retained evidence. Multiple possible anchor writes
or an unavailable page are reported explicitly. When a packet has possible
writes on both sides of the anchor, the receipt preserves all candidates and
marks its observation-to-write association ambiguous.

During the traced gameplay hold, the `relayHold` receipt covers both directions
between the first two UUIDs in the sorted frozen roster. Each page publishes its
first 512 quality sends and raw arrivals per stage in console batches. Capture
ends at release, terminal failure, the hold cap, or 45 seconds of page time.
Previously received batches survive a final page-read timeout. The regular
hold summaries still cover every link.

Each packet row names its directional endpoints, token and any known delivery
stamp. Join a browser send to ingress by its single socket's ordinal and exact
envelope. Join ingress, addressed writes and raw arrivals by stamp and exact
envelope. The reply's recorded native acceptance candidates identify matching
report stamps on the reverse link. All observed candidates stay visible,
including when a candidate has no joined report row during the hold. Empty
stages can reflect an observation gap or eviction. Compare ingress and write
on the server clock. Compare sends and arrivals from the same page on its
page clock. The receipt preserves each clock and includes no cross-clock
duration.

A local traced server run also publishes `relayReceive`. The development
TLS proxy observes complete addressed WebSocket messages at its TCP inlet and
records the completion of the TLS socket write. The browser records the
message bytes before the relay decoder runs. Match the addressed envelope to
the server write by room, endpoints, epoch, sequence and envelope SHA-256.
The complete carrier SHA-256 joins the same proxy observation to the browser
event. A TLS write callback describes the proxy's local write.
The browser receipt supplies the independent delivery observation.
The receipt freezes retained bytes in the browser and hashes the exact
envelopes and carriers in the Node controller. This leaves the renderer free
of export-time digest work while preserving its capture cutoff.

Each proxy socket retains 8,192 addressed records, with a cap of 16 sockets.
Each page retains 8,192 addressed message events. Capture stops retaining
bytes for individual messages larger than 2,048 bytes. Forwarding preserves
the original stream, including fragmented WebSocket messages and ping frames.
The `coverage_gap` field identifies an omitted archive, an unavailable page,
invalid proxy framing, or a TLS write after the browser read began.
`first_unobserved` identifies a stage at the measured cutoff.
For a focused decoder check, the page receipt preserves the sample cutoff.
Input and quality packets require the selected sender's raw eviction
watermark. The join can name the decoder when every matching page event
falls within the sample and the sender had no raw eviction at or after those
events. Sync packets require a valid cutoff and zero aggregate raw omissions.
A carrier or raw decoder record after the cutoff leaves the decoder stage unresolved.
Use the proxy and page timestamps within their respective clock domains.

Add `--trace-chromium-socket` to an instrumented Chromium relay cell to
record decrypted TLS reads before the page callback. The
`relaySocketReceive` receipt matches the full addressed carrier digest
on the proxy connection tagged for the frozen recipient. The observation
records the NetLog socket source, proxy ordinal, and Chromium monotonic
timestamp of the read that completed the message.

On Linux, the controller and Chromium NetLog share the system monotonic
clock. The witness brackets each Chromium page's clock with a controller
round trip before gameplay. The reporter then records the start of the
native service turn and the expiry callback on that same page. The receipt
checks the document time origin and preserves the clock samples in
`chromiumClocks` and `postRelease`.
[Chromium clock implementation](https://chromium.googlesource.com/chromium/src/+/refs/heads/main/base/time/time_now_posix.cc)

The failure supplement's `expiries` give the possible extent of the turn on
the NetLog clock. An exact carrier on the expired directed link includes
signed bounds that allow for NetLog's whole-millisecond timestamps. An
entirely negative or positive interval proves that its TLS read completed
before or after expiry, respectively. An overlapping interval, missing
calibration or changed document leaves the order unresolved.

Chromium retains a rolling 32 MiB capture. The witness reads it after
browser shutdown and discards the raw log. A retained exact observation
can survive startup-log eviction. Unavailable, truncated and ambiguous
observations leave delivery unresolved. Capture status does not determine
the gameplay verdict. On failure, the browser log publishes the original phase
receipt before cleanup and can append a `relaySocketFailure` receipt after
Chromium closes. Its `failure_sha256` hashes the exact original JSON line
without its newline.

Use `--trace-chromium-frames` with the trace server and the `chromium` or
`chromium-firefox` profile to add a page-scoped DevTools observer. The
`renderer` receipt in `relaySocketReceive` or `relaySocketFailure` joins the
complete assembled binary message to the exact carrier on its tagged
proxy connection. Blink observes it before handing it to the DOM socket.
The generated room uses bounded relay payloads. After DevTools delivers
the event, the controller limits payload decoding to 2,048 bytes and
retains 8,192 digests per page. It records source TimeTicks and controller
callback time separately and uses the same expiry window as TLS. The
pre-teardown receipt reports its controller callback cutoff. A proxy
inlet at or after that cutoff falls outside the capture. A missing
observer, early detach, rejected candidate or possible eviction leaves
the renderer stage unresolved. In mixed rooms this mode also collects Gecko frame evidence.
Use `--trace-mixed-receive` to repeat the mixed profile without the additional
DevTools observer.
[Chromium's Blink receive path](https://github.com/chromium/chromium/blob/156.0.8078.4/third_party/blink/renderer/modules/websockets/websocket_channel_impl.cc#L1058-L1087)

The archived Godot 4.3 mixed warmup failure reported expiry on Chromium page
2 for traffic from Firefox page 5. The page observed one traced WebSocket
with 520 binary messages and zero omissions or skips. After the last exact
message from the failed link, quality sequence 515 at 78375.015 ms, the page
recorded 44 distinct message digests. The last arrived 610.200 ms before
the expiry callback on the page clock. Using the recorded clock bracket
with 2 ms of page-clock allowance and 1 ms of NetLog quantization, 31
callbacks occurred after the first affected TLS read in each packet family.
The final callback followed both first reads by at least 1,077.580 ms. The
server snapshot covers the failed link, so the senders and TLS order of
the other messages remain unresolved. The archive predates the Blink observer.
[Warmup incident and archive hashes](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/561)

Add `--trace-firefox-frames` to an instrumented relay cell with Firefox
to collect Gecko frame timestamps through the pinned Playwright debugger.
Each Firefox page retains 8,192 addressed carrier digests. Each match requires
the exact carrier on the proxy connection tagged for that frozen recipient.
The `relayFirefoxReceive` receipt records Gecko frame time and controller
callback time on their own clocks. In mixed rooms it covers the Firefox pages.
The debugger can deliver a frame late or lose its notification during teardown.
Missing and ambiguous observations leave delivery unresolved.

On failure, the witness waits for the original phase receipt write before
browser cleanup. After cleanup, `relayFirefoxFailure` can supplement an
acknowledged write. Match it to the original JSON line using `failure_sha256`.
The callback marker uses the controller's acknowledgement of that write.

For a native expiry, the reporting Firefox page brackets the service turn
with wall-clock reads on Gecko's frame clock. The receipt checks elapsed time
against the page's monotonic clock and allows for Firefox timer precision.
The comparison assumes the host wall clock stays continuous between the frame
and the service turn. Each exact carrier on the expired directed link can
report signed `min_gap_ms` and `max_gap_ms` relative to that turn. An entirely
negative interval establishes frame receipt before expiry. An entirely positive
interval establishes receipt after expiry. Overlap, invalid samples, and
evicted frame candidates leave the order unresolved. Use the original phase
receipt to check subsequent page message, decoder, SDK, and native observations.

The archived Godot 4.3 Firefox `relay:8` run on Linux ARM64 CPUs 0–2
recorded a natural expiry on page 1 for traffic from page 3. The controller
received eight release receipts and seven history receipts before it received
expiry. All eight histories eventually matched 40 original input rows and
canonical snapshots. On the controller clock, the first SDK removal and
intentional Leave followed the expiry receipt by 612.475 ms and 1,063.463 ms,
respectively. The reporting page's SDK queue was empty before polling and
at expiry. Its service gap was
36.599 ms, and its last native admission was 2,005.941 ms before the expiry
report on the Godot clock.
[Archived Firefox room and receipt hashes](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/498#issuecomment-7210640752)

For this archive, the same recipient and proxy connection join the last
accepted input and quality report at epoch 1, sequences 3104 and 3105. Use
the exact quality carrier as the timing anchor. Its Gecko frame precedes
native admission. The Godot interval from the last admission to the start
of the expiry service turn supplies a lower bound on the time from that
frame to expiry. The proxy inlet precedes the Gecko frame, and the
controller expiry receipt follows native expiry. Their controller interval
supplies an upper bound. The debugger callback time supplies neither bound.

With a continuous host wall clock and at most 10 ms of combined elapsed-clock
disagreement and timestamp precision error, those bounds place expiry
1,994.620–2,884.203 ms after the quality anchor's Gecko frame. The first
later input-family carrier, sequence 3134, arrived between 2,251.115 and
1,361.533 ms before expiry. The first later quality-family carrier, sequence
3133, arrived between 2,251.120 and 1,361.538 ms before expiry. The complete
page capture had no WebSocket message for any of the 15 exact later carriers
with strictly negative intervals. Ordering remains unresolved for the other
20 exact carriers. Each classified carrier remained at least 451 ms before
expiry at the selected error bound. The archive predates direct same-page wall samples, so
its bounds are conditional on the stated elapsed-clock limit. The live
qualification still needs that direct calibration on a natural expiry.
The causal bounds enclosed each matched carrier's direct wall-clock interval
in two deliberate Godot 4.7.2 Firefox controls. The comparisons verified
172 and 179 exact carriers, using each control's exact quality anchor.
[Release-to-history expiry](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/529)
[Gecko clock qualification](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/542)

Use `--trace-mixed-receive --browser-pair chromium-firefox` with the trace
server to collect both receipts in one relay room. Each engine observes
its own frozen recipients. On failure, both supplemental receipts refer
to the same original line. The witness rechecks proxy matches after teardown.
A later duplicate is ambiguous. If the proxy capture has gaps, the
supplements leave exact attribution unresolved. Use the browser's own
expiry interval to compare times. The controller receipt orders room
checkpoints and commands separately.

Keep `native-online.json` with the logs from the same run. After export, a
room failure exits nonzero and can publish a receipt with `passed: false`.
The receipt identifies the selected and attempted cells, the control, CPU
affinity where available, input and export hashes, and SHA-256 for retained
logs. Compare those hashes before using a failure log for attribution.
Input or export drift invalidates the receipt.

A traced relay room that reaches process cleanup can retain its completed
observations under `cleanup_room` in the failed run receipt. That section
contains the canonical comparisons, correlated Leave commands, failed
close owners and receive evidence with its capture limits. Chromium TLS
evidence requires that Chromium's close complete within its deadline.
Renderer evidence keeps its own cutoff.

To exercise the failure, use a headed mixed room with the pinned trace
server. Expect a nonzero exit and a failed run receipt whose `cleanup_room`
identifies Firefox as process 1 and records all eight Leaves.
Omit `--hold-browser-close` for the passing control.

```sh
xvfb-run -a python3 scripts/reference/native_online_probe.py --version "$GODOT_PIN" \
  --browser-pair chromium-firefox --cell relay:8 --trace-chromium-frames \
  --relay-trace-server "$TRACE_BUILD_RECEIPT" --hold-browser-close firefox \
  --addon "$WEB_ADDON" --output "$OUTPUT"
```

Use the same-link pressure control with a local traced server build receipt.
The control drops addressed packets after raw arrival for one link while
the sender sends 520 inputs and 520 quality reports. It freezes the original
acceptance marks at gate resume, joins them across all stages, and verifies
each injected packet stops at raw arrival. Then it runs the normal correction,
confirmed-history and departure checks. Focused receipts keep up to 1,024
browser sends, raw arrivals, server ingresses and addressed writes per directed
link and packet family for inputs and quality traffic. The ordinary receipt still
publishes the latest 128 per link and family. Evidence beyond the archive can
remain missing even when a receiver kept its acceptance mark.

```sh
python3 scripts/reference/native_online_probe.py --version "$GODOT_PIN" --cell relay:8 \
  --relay-trace-server "$TRACE_BUILD_RECEIPT" --relay-same-link-control \
  --addon "$WEB_ADDON" --output "$OUTPUT"
```

Eight-player relay receipts include warmup checkpoints from each browser.
A checkpoint records exact sampled quality-report bytes at browser receipt,
SDK delivery, and native enqueue on the same page clock. Its recipient,
observation interval, queue samples, and cutoff remain available if the final
renderer read times out. A focused failure receipt records the reporting page's sample cutoff in
`relayExpiryTraffic.page_stage_coverage.capture_at_ms`. Its
`evicted_through_ms` values identify the latest discarded observation on
that direction in the raw, SDK and native stages. A null value means all
recorded observations for that stage are retained. An absent value leaves
retention unknown. The receipt marks `page_coverage` partial when a stage
lost observations, its retention is unknown, or the sample cutoff does
not strictly follow expiry. Retained observations still support positive
matches in a partial capture.

`relayExpiryTraffic.message_coverage` describes the independent WebSocket
message ring. A `retained` result requires one observed socket, its exact
accepted message before expiry, and a post-expiry sample with zero
omissions or skips. Other coverage states leave a missing WebSocket
message unresolved. Place each exact proxy carrier before expiry using
its browser clock interval before interpreting an empty `before_expiry.message` list.

A missing observation can reflect sampling, eviction,
or the end of observation. Identical repeated bytes can obscure per-packet
latency. Native enqueue represents accepted input to the native socket queue.
For the first two UUIDs in the sorted frozen roster, the second page also
retains the first and latest distinct gameplay input at raw arrival, SDK
delivery, and native admission, plus the corresponding direction's outgoing
ACK observations. The first page samples that same reverse direction in
`ack_link` at raw arrival, SDK delivery, and native inbox enqueue. This
separates missing ACK receipt from ACKs that reached the native inbox while
confirmation remained stalled. Each stage keeps exact bytes. Joining a raw observation to
the addressed write requires both a matching decoded transport stamp and the
payload digest. When delivery decoding cannot match the packet, the collector
keeps its browser bytes with `epoch` and `seq` set to `null`. An ACK describes
the receiver's protocol frontier across all prior inputs on that link. Inbox
acceptance alone does not establish application to the sender's native
confirmation state.

When the addon exposes the optional confirmation diagnostics, each page keeps
one recent post-service native frontier while prediction is ahead. It records
direct receipt frames, pending native output counts, and the remote gossip
fold bound by frozen slot. A low direct receipt identifies local input progress;
a lower gossip bound identifies a separate confirmation constraint. Both may
occur in one room. Older addons omit the sample and still run the same gates.

The `releaseTiming` receipt follows each prepared request by its unique path.
The controller records request dispatch, receipt, header preparation,
handoff to `end()`, and HTTP finish. The page records the fetch continuation
and the matching Resource Timing entry. Fetch start follows controller
dispatch. Network request start precedes controller receipt, and response
end follows host handoff. The `offset_ms` bracket uses these causal edges
with 2 ms allowed for page clock precision. A missing network request start
falls back to fetch start. The receipt retains response start for diagnosis.

`write_to_response_end_ms` starts at header preparation.
`handoff_to_response_end_ms` starts at the call to `end()`. Both include the
clock uncertainty and cap the latest possible response end at controller
receipt of its record. They require the matching HTTP 204. Missing or
inconsistent evidence leaves a delivery interval `null`. The hold-cap,
response-end and continuation observations share the same page clock.

The native browser workflow accepts `qualification=firefox`, `cell=relay:8`,
and `release_controls=true`. On each Godot pin, one runner executes the stock
eight-player room, Firefox relay:4, Chromium relay:8, and both delay controls.
Each attempt writes to its own directory and a failing room leaves the workflow
red. The delivery control waits 450 ms between preparing the response and
ending it. The continuation control waits 450 ms after Fetch resolves and
before the page starts releasing packets. Both require a measured interval
at the selected boundary and use the regular packet cap and correction deadline.

Run one control locally with the normal pinned browser setup.

```sh
python3 scripts/reference/native_online_probe.py --version "$GODOT_PIN" --browser-pair firefox --cell relay:8 \
  --release-delay "$DELAY" --addon "$WEB_ADDON" --output "$OUTPUT"
```

Set `DELAY` to `delivery` or `continuation`. A room that stops during warmup
or prediction stall has yet to apply either delay.

Relay receipts separate the first corrected confirmation, the next advancing
physics turn, and history publication. The normal 40-frame target is observed
immediately. If the comparison expands to cover later samples, the page uses
its bounded turn history to report the original crossing. Compare controller
receipt against the controller deadline. The page's observation and emission
timestamps show how long a backfilled observation waited on that page.

Departure receipts name the remote UUID and its one-based endpoint in the
frozen roster. Native expiry is sampled before failure cleanup. SignalFish
player removal is sampled when the SDK emits `player_left`. Compare their order
within each survivor's clock, and use controller receipt times to relate the
survivor events to the leaving page's command. Missing receipts leave the
corresponding event unobserved.

## Protocol and saved data

Native gameplay packets use the codec in the [pinned upstream crate](reference/pins.json).
A stock Rust peer must use the same pin, input schema, slot map, and compatible session settings.
The [experiment results](experiments/upstream-binding.md) qualify that combination for two players with four-byte inputs and the documented settings.
A room must choose the backend and wire schema before delivering gameplay bytes. Refuse mixed legacy and native rosters at admission.
Finish an existing match on the backend on which it began. Upgrade the room server configuration and participating clients together before starting a native match.

Legacy gameplay datagrams and runtime snapshots belong to their original backend. There is no in-place session conversion.
Application save bytes can move if the new game callbacks preserve the application's snapshot format and rules. Prove it with old saved bytes before claiming compatibility.
Recording, spectator and diagnostic formats have their own version and checksum domains. A codec change in the gameplay layer cannot silently replace those formats.

| Existing surface | Migration and acceptance |
| --- | --- |
| Driver, expert API, typed lifecycle and external-input sessions | Adapt the driver first. Keep expert batches and external-input callers on the legacy path until their ordered request, error and ownership guarantees have replacements. See [local sessions](session.md), [fixed peers](peer-session.md), and [#40](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/40). |
| Delay increases and advisory measurement | Preserve fixed delay in the initial driver contract if qualified. Keep callers that rely on live retuning or delay suggestions on the legacy path pending dedicated tests. |
| SignalFish membership, binary relay, WebRTC, and fallback | Keep the SDK optional and reuse the room and transport boundaries where possible. Qualify backend agreement at admission, opaque upstream gameplay bytes on each route, path switching and browser recovery. See [#38](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/38) and [#75](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/75). |
| Coordinated drop and donor repair | Existing matches keep the legacy barrier. Pin the native disconnect behavior first. Keep the coordinated feature behind its agreement, history and live-browser gates. See [#48](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/48) and [#166](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/166). |
| Existing recording files and playback navigation | Keep the legacy reader and playback path available. Before changing the writer or default player, compare old recording fixtures, final state, frame navigation, and browser downloads. See [#45](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/45) and [#290](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/290). |
| Authenticated spectator playback | Keep existing v3 streams on the legacy path. A native publisher must export confirmed inputs, finalized statuses and startup state that legacy readers can validate, or introduce a separately negotiated format and keep old playback available. See [#47](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/47) and [#245](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/245). |
| Diagnostics and desync files | Preserve the legacy reader and export path. Expose versioned native reports with enough frame, checksum and input history to diagnose failed agreement, and test browser downloads. |
| Redundant spectator hosts and hot join | Keep as independently gated work. See [#49](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/49) and [#50](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/50). |

## Delivery and retirement

The experiment qualified fresh addon archives on both Godot pins across Linux, Windows, Apple Silicon macOS, Web, Android emulator and iOS Simulator.
Keep the Godot 4.3 floor and test both pins. Require installation from a prebuilt archive and an exported game for each claimed target.
The native archive installs the GDScript runtime and the platform extension together. Qualification installs both from that archive in clean projects.
The SignalFish SDK and example projects are separate inputs. See the [installation instructions](../experiments/gdextension/README.md#install-and-use).
Qualify physical devices and signing under [#452](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/452) before claiming mobile release support.
Qualify real 2/4/8-peer browser rooms, Linux Chromium, Firefox, WebKit and mixed browsers against [#39](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/39) and [#44](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/44).
The [playable Web qualification](experiments/upstream-binding.md#playable-web-rooms) runs the installed native addon through actual SignalFish rooms.
The single-threaded Web experiment establishes extension loading and rollback against a standalone Rust peer.

For each claimed behavior, link evidence at the affected roadmap issue before superseding its acceptance criteria.
Use the pinned upstream tests for engine behavior and retain Godot tests for request order, the language boundary, transports, and compatibility with saved artifacts.
Apply the existing reviewed pin-upgrade process to the native dependency. Repeat package and interoperability qualification before switching pins.
After the replacement gates pass, switch the driver default, retire only the covered legacy runtime paths, and keep any compatibility readers and fixtures still in use.
