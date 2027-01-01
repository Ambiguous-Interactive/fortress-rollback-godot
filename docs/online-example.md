# Online rollback example

Open `examples/online/online.tscn` to play the existing integer movement game
with someone in another browser. The scene uses real SignalFish signaling,
WebRTC bytes and the bounded binary relay fallback coordinator. WASD or arrow
keys control your own numbered player. The sorted full player UUID roster
assigns numbers, so the room creator is not necessarily player one.

![The exported scene after actual online movement](online-example.png)

The SignalFish SDK is optional. Without it the scene opens and explains how to
install it. The [clean-project helper](package.md#install-in-a-game) stages this
scene and its replay and diagnostic viewers with the other examples; browser
play still follows the SDK and Web export setup below. Select **GDScript / WebRTC** and choose 2–8 players. Everyone uses
the same mode and room size. With a mesh plan, synchronization starts when
all direct links connect or after three seconds with a valid mesh still
waiting for links. The same rollback session can use binary relay while
direct links connect. A pending transport startup
expires after 30 seconds, before the example processes newly ready routes.
The default GDScript room also keeps playing when a fresh plan changes its
route with the same room and players. Relay carries inputs during negotiation.
[Live routing plan changes](signalfish-fallback.md#live-routing-plan-changes)
A direct link that stops delivering packets can also switch to relay while
its browser channel still reports open. Other links keep using WebRTC.
The initial SignalFish connection and room join share a separate 30-second
deadline. A buffered room response cannot complete an expired join.
For rooms with more than two players, pass `--max-players 8` when generating
the local server configuration below.

## Play over relay

Select **GDScript / relay** and choose 2–8 players. Use the same mode and
player count on every client. Set `--max-players 8 --route relay` when generating
the local server configuration below. The GDScript relay mode needs the optional
SignalFish SDK. Replay recording supports every room size. Detailed diagnostic
traces require a two-player GDScript room.

The match ends when the frozen room membership changes. To play again, leave
and share a fresh room code. The [reconnect qualification](signalfish-relay.md#browser-reconnect-qualification)
exercises both match lifetimes in exported browsers.

### Request mesh promotion

A GDScript WebRTC match on a server-issued relay plan can request a switch to
mesh. In the online example, the room creator presses **Request mesh** while
the match plays on relay; the status line reports the pending request and the
server's acceptance or refusal reason. An integration can call
`FortressOnlineLobby.can_promote_to_mesh()` to enable the same control and
`FortressOnlineLobby.promote_to_mesh()` on the room creator's active lobby.
The SDK and server must negotiate `room_operation_ids`. `OK` means the SDK
sent the request. Connect `FortressOnlineLobby.mesh_promotion_result(result)`
for the server decision: `SessionPromoted` carries the accepted generation and
`OperationFailed` carries the refusal reason.

The relay carries gameplay while the accepted WebRTC plan connects. The same
match switches each link to direct as it becomes ready. If a seat lacks WebRTC
support, the server refuses the request and the match continues on relay.
Rooms opened in **GDScript / relay** mode stay on relay, and a room that is
already on mesh has nothing to promote. Leaving or replacing the room clears a
pending request; the pinned SDK keeps its own request pending until the room
lifetime ends, so the lobby has no separate timeout.

## Try the native backend

Install the [native addon archive](../experiments/gdextension/README.md) for the
editor and export target. It includes the regular addon and the native extension.
Use the archive built from the same revision as the example. For Web, enable
**Extensions Support**, leave **Thread Support** off, and export with the matching
Web dynamic-linking, single-threaded template.

The example installer accepts the archive directly and performs those checks and
preset changes for a fresh project. With the variables from
[Install and run](#install-and-run), run:

```sh
python3 scripts/reference/online_install.py --project "$EXAMPLE_DIR" \
  --native-addon "$TOOLS_DIR/addon.zip"
```

Add `--fetch-sdk` (or `--sdk /path/to/extracted-sdk` for an already extracted copy)
to install the pinned SDK in the same command.
The installer validates the archive's runtime files, attribution, target and host
architecture before writing. It registers the extension and enables Web extensions
support only for a Web archive. Repeat with `--native-addon` on an installed example
project to replace both native addon directories together; omit the SDK option when
the SDK is already installed. Use `--native-target` to assert the expected target
explicitly.

Select **Native / WebRTC** or **Native / relay** and a room size from 2 to 8.
Everyone joining the room uses the same mode and player count. Each browser
controls one player. The app validates the backend and schema at room admission
and checks the frozen room and roster tag before handing any datagram to Rust.
**Native / WebRTC** starts as soon as every direct link connects. If some links
are still unavailable after three seconds, native synchronization begins and
the transport can send to those peers through relay. **Native / relay** starts
over relay, including when the server explicitly falls back to it.
Native synchronization has 30 seconds from transport startup. At that deadline,
the example stops before processing buffered traffic.
For the local server command below, pass `--max-players 8` to allow larger rooms
and add `--route relay` to host a relay-only room.

Native mode uses four-byte inputs and fixed zero input delay. The room ends
when membership changes or the upstream session reports a terminal failure.
In a WebRTC room, a closed direct link can continue over relay while the other
links stay direct. The pinned SignalFish SDK rebuilds the closed link in the
same room. When the replacement opens, the affected pair returns to WebRTC.
Older SDK installations keep affected traffic on relay until the match ends.
The native example gives the SignalFish WebSocket a bounded 1 MiB receive ring
to absorb broadcast bursts in larger rooms.
GDScript rooms support replay recording and delay adjustment. Detailed
diagnostic traces require two players. See the
[native migration contract](native-backend-migration.md) for qualification scope.

## Install and run

Start from this checkout, with Python 3 and a Godot **4.3** or **4.7.2** executable.
Install that editor's matching standard export templates using **Editor > Manage Export Templates**.
Set `GODOT` to its absolute executable path. Repeat the flow with each editor when checking both pins.
The following commands use a new project and a separate tools directory:

```sh
GODOT=/absolute/path/to/godot
EXAMPLE_DIR=$(mktemp -d)
TOOLS_DIR=$(mktemp -d)
python3 scripts/reference/online_install.py --project "$EXAMPLE_DIR"
"$GODOT" --headless --path "$EXAMPLE_DIR" --editor --quit
"$GODOT" --path "$EXAMPLE_DIR"
```

For a native project, add `--native-addon "$TOOLS_DIR/addon.zip"` to the installer
command. It validates the archive and configures the Web preset for the extension;
see [Try the native backend](#try-the-native-backend). Pass `--sdk` to the first
installer command to copy the extracted SDK in the same step.

The installer copies only the runtime addon, online/offline scenes and their dependencies,
licenses, a minimal project, and a Web export preset. It does not copy this checkout's
`.godot`, `.cache`, tests, server, compiler, scripts or native extensions. The project uses
60 physics ticks per second, the Compatibility renderer and a Web export without threads.
No plugin or autoload needs activation.

To include all five examples and the same Web export preset, start a fresh
[clean-project starter](package.md#install-in-a-game) with the online scene as
the main scene, then install the pinned SDK before exporting it:

```sh
CLEAN_DIR=$(mktemp -d)
WEB_DIR=$(mktemp -d)
python3 scripts/reference/clean_project.py --project "$CLEAN_DIR" \
  --main-scene res://examples/online/online.tscn
python3 scripts/reference/online_install.py --project "$CLEAN_DIR" --fetch-sdk
"$GODOT" --headless --path "$CLEAN_DIR" --editor --quit
"$GODOT" --headless --path "$CLEAN_DIR" --export-release Web "$WEB_DIR/index.html"
```

Before installing the SDK, press **Create room**. The scene must explain that SignalFish
is missing and name this guide. The [offline scene](offline-example.md) still runs:

```sh
"$GODOT" --path "$EXAMPLE_DIR" res://examples/offline/offline.tscn
```

Close the editor/game before adding files. Install the pinned optional SDK with
`--fetch-sdk`; it downloads the archive named in `docs/reference/pins.json`, verifies
its digest, and copies only its `addons/signal_fish` directory, including its license:

```sh
python3 scripts/reference/online_install.py --project "$EXAMPLE_DIR" --fetch-sdk
"$GODOT" --headless --path "$EXAMPLE_DIR" --editor --quit
```

The verified archive stays at `.cache/reference/downloads/sdk.tar.gz`, so a later run
can reuse it offline. To install an already extracted copy instead, pass
`--sdk /path/to/signal-fish-client-godot-<revision>`. Both paths refuse an existing
`addons/signal_fish` destination, and `--fetch-sdk` rejects a changed archive before
writing.
The pinned SDK needs no editor plugin or autoload. Use an existing compatible SignalFish
v3 deployment, or build the pinned local server below. Rust is needed only to build that
separate server; the installed Godot project needs neither Rust nor native WebRTC extensions.
Local browser ICE uses no STUN/TURN server and proves no public-network connectivity.

Fetch the pinned source archives with digest verification, then build and configure
the local server:

```sh
python3 scripts/reference/fetch.py
SERVER_SOURCE=".cache/reference/$(python3 -c 'import json; print(json.load(open("docs/reference/pins.json"))["sources"]["server"]["root"])')"
rustup toolchain install 1.99.1 --profile minimal
cargo +1.99.1 build --manifest-path "$SERVER_SOURCE/Cargo.toml" --locked --no-default-features \
  --bin signal-fish-server --target-dir "$TOOLS_DIR/server-target"
python3 scripts/reference/online_install.py --server-source "$SERVER_SOURCE" --port 8080 > "$TOOLS_DIR/server.json"
SIGNAL_FISH_CONFIG_JSON="$(cat "$TOOLS_DIR/server.json")" "$TOOLS_DIR/server-target/debug/signal-fish-server"
```

Keep that server running in its terminal. The generated configuration sets the application's
ID to `fortress-live-webrtc`, selects mesh/WebRTC, allows binary relay and removes external
ICE servers. The scene requests MessagePack binary game data. If the build needs system
packages, see the [server prerequisites](reference/README.md#setup-and-reproduction).

In another terminal with the same `GODOT`, `EXAMPLE_DIR` and `TOOLS_DIR` values,
export the production scene and generate a local development certificate:

```sh
EXPORT_DIR="$TOOLS_DIR/web"
mkdir -p "$EXPORT_DIR"
"$GODOT" --headless --path "$EXAMPLE_DIR" --export-release Web "$EXPORT_DIR/index.html"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=localhost \
  -addext subjectAltName=IP:127.0.0.1 -keyout "$TOOLS_DIR/localhost.key" -out "$TOOLS_DIR/localhost.crt"
node scripts/reference/browser/online_host.cjs "$EXPORT_DIR" ws://127.0.0.1:8080/v3/ws \
  "$TOOLS_DIR/localhost.crt" "$TOOLS_DIR/localhost.key" 8443
```

The development host needs Node.js, but has no npm dependencies. It serves the correct
WebAssembly MIME type and proxies WSS to the separate loopback server. Open
`https://127.0.0.1:8443/index.html` in two Chromium windows. Accept your own generated
local certificate in each browser profile. Use `wss://127.0.0.1:8443/v3/ws` in both clients.
A secure page, including Chromium's localhost secure context, requires WSS.
For public hosting, replace this loopback helper with trusted HTTPS/WSS hosting and
configure ICE/STUN/TURN for your deployment. Native editor networking needs a separately
installed WebRTC implementation.

1. In the first browser, enter the WebSocket endpoint and player name, then
   press **Create room**. Copy the displayed room code.
2. In each other browser, enter the same endpoint, a player name and that code,
   then press **Join room**.
3. Every player presses **Ready**. The creator presses **Start** once all seats are
   ready. Network synchronization must complete before movement advances.
   Click outside text fields if a field still has keyboard focus.
4. Move with WASD or the arrow keys. The display reports your player number,
   frame, confirmed frame, input delay, stalls, latest event and active relay links.
5. During active gameplay, click **Raise input delay (=)** or press **=** to add one frame.
   Moves then take effect a frame later, with fewer corrections. Raises cannot be undone in this match.
   When the measured connection needs more delay, the display shows a suggested delay.
   Click **Apply suggested delay (R)** or press **R** to apply it.

Ctrl, Alt and Command combinations leave delay controls unchanged.
Delay buttons, shortcuts and action prompts stop after Leave, failure or Finish replay.
Retained delay observations remain available for diagnostics.
When mixing expert input submission with the online controller, conflicting keyboard samples
leave gameplay and clocks unchanged. Retry the already-staged buttons to resume service.

## Diagnostics

The display shows completed rollback count, maximum restore depth, replayed frames and
active relay links. Press **Diagnostics** to download `fortress-diagnostics.json` in a browser
or copy JSON to the clipboard natively. Download before leaving a failed match.

The report includes frame/confirmation, completed-work counters, per-link backlog/RTT,
engine version and retained terminal causes. It excludes names, room/player/connection IDs,
SDK configuration and tokens. It uses no browser storage.

Game payloads stay excluded by default. To collect canonical evidence, select
**Include game state and inputs in diagnostics** before pressing **Ready**.
The choice freezes for that match. It retains at most 120 frames of local saved
state and applied inputs, with the game's seed and version. The first checksum
mismatch freezes that window; download it before leaving the failed match.
Review the game bytes before sharing. The checkbox affects only local diagnostics,
so the other player can keep capture disabled. New rooms use the checkbox's current
choice when you press Ready. See the [trace contract](peer-lifecycle.md#opt-in-canonical-divergence-evidence)
for payload bounds and missing-history limits.
A checksum mismatch includes both checksum hex strings and the first mismatching frame.

## Inspect a diagnostic file

After leaving the room, press **Inspect diagnostic file** and open a downloaded
`fortress-diagnostics.json`. The viewer restores the captured local state, applies
the retained inputs, and compares each available saved boundary. Play, pause, step
or restart without a server. It shows the capture's reported failure separately
from any playback difference. See [diagnostic viewer](diagnostic-viewer.md) for
window limits and interpretation.

![Diagnostic file viewer](images/diagnostic-viewer.png)

## Record and download a replay

Select **Record replay** before pressing **Ready** to retain the first 36,000 confirmed
gameplay frames: ten minutes at 60 Hz. Recording defaults off and freezes at Ready.
It works independently of diagnostic payload capture and includes every player's confirmed
inputs, available checksums, the fixed game seed and game version. It excludes names,
room identifiers, SDK configuration and tokens. Review game inputs before sharing.

Press **Download replay** once confirmed gameplay is available. Browsers download
`fortress-online.frrp`; native runs save `user://fortress-online.frrp`, replacing the
previous export, and display the full saved path or an error. Export remains available
after a failed match and after **Leave / new room**. Save it before creating or joining
the next room, which replaces the old match. At the recording limit,
gameplay continues while the recorded prefix stops growing; later exports contain that
same prefix.
The live status shows finalized frames against the recording limit and counts pending frames.
After the limit, it also counts later gameplay omitted from the recording.
During the last 300 simulated frames, the status prompts you to finish the replay before its limit.
Pending confirmation counts toward that limit. **Finish replay** stays available at the exact
limit. On the next frame it becomes unavailable, while gameplay and **Download replay** continue.

For a final-state checksum, press **Finish replay** before leaving. This stops your local
simulation, keeps transport delivery active, and applies pending corrections without another
input frame. Once the status says the final state was captured, download the replay and leave.
If the match is still synchronizing, the finish request waits for the handshake.
While capture is pending, press **Resume match** to keep playing. The recording keeps its
confirmed inputs, and you can request a final capture again at a later frame.
If the match ends before capture, the finish request reports the interruption and the
confirmed recording remains available for download.
The other player can continue sending while your final inputs settle; finishing is local,
not an agreement to end both players at the same frame.

Controller calls during a game callback, completion notification or manual request preserve the active operation.
Tick and clock service skip reentrant work; room setup, delay changes and replay finishing return BUSY.
Room setup also holds ownership across SDK getters and transport configuration; leaving during setup cancels completion.
Call them again after the operation completes. Busy service does not commit a new clock or stop the match.
Explicit leave and failure cleanup remain available. Leaving cancels outstanding game work immediately;
SDK nodes still executing a callback are released after it returns. Canceled startup cannot reopen the room.

A successful capture exports FRRP v6 and checks the state after the last recorded input.
Finishing before the first input can export the captured initial state with zero input frames.
Waiting for confirmation or drop repair does not certify a predicted boundary. If the
connection fails first, download the available v5 history without final-state evidence.
After the recording cap falls behind live gameplay, a new capture is unavailable; the
recorded prefix still downloads with its historical checksum coverage. There is no
automatic extra SAVE on ordinary ticks or downloads.

After leaving the room, press **Watch replay**, then **Open replay** and choose your
`fortress-online.frrp` or `fortress-spectator.frrp` file. Native builds use a file dialog; browsers use a local
file chooser without uploading the file or using browser storage. Native windows also accept one dropped replay file.
Opening the chooser pauses playback. Canceling or selecting an invalid file keeps the current recording paused; press **Play** to resume.
The existing [browser recording gate](experiments/buffer-ownership.md#received-browser-replay-downloads) observes trusted picker opening, empty selection, invalid files and replacement.
It crosses ordinary playback and selected Repeat. Scene service continues while the picker is pending.
Checks cover explicit resume, fractional cadence and owned-control refusal.
An accepted seek finishes at its selected boundary, including a Repeat range's pending start seek.
Dropped files use the same size and compatibility checks; failed imports preserve the previous recording.
File-read completions preserve timeline dragging and active game requests. If a read finishes during either, open the file again after releasing the control.
Playback needs
no SDK or server. Press **Play / Pause**, **Step**, or **Restart** to inspect the game.
Keyboard controls: **P** plays or pauses, **N** steps forward, **B** steps backward,
**R** restarts, and **Esc** cancels a seek. **J / L** jump five seconds; **Home / End** select the start or ending.
**Comma / Period** or **I / O** select the previous or next input change, using the chosen player and status filter.
Use unshifted **I / O** on layouts such as French AZERTY, where Period needs Shift.
**Page Up / Page Down** select the previous or next recorded checksum.
Shortcuts preserve text entry and file chooser input; modified and held-key repeats are ignored.
Use **Start**, **Back 5 seconds**, **Forward 5 seconds**, or **End** for coarse navigation.
Jumps clamp to the recording, pause playback, and validate the required history within the normal seek budget.
They preserve held timeline controls and active game work; **Cancel seek** stops a long jump.

![Replay five-second and start/end navigation](images/replay-time-navigation.png)

Use **Speed** to watch at ¼×, ½×, 1×, 2× or 4×. Every recorded frame and available checksum
is still processed; fast playback advances at most four frames per tick. **Step** always
advances exactly one frame and finishes paused. Step and Pause validate the displayed
state boundary immediately, including sparse recorded checksums, without consuming its input.
Press **S** to select the next slower speed or **F** for the next faster speed; the selector shows the accepted rate.
These unshifted shortcuts preserve text entry, file chooser input, held timeline controls and active game work.
Without a range selection, **Repeat** starts fresh playback after each clean ending at the selected speed.
Each whole-recording lap validates the original recorded history.
The final state remains visible until the next tick; Pause, Step and navigation finish paused.
Checksum or input-integrity failures stop repetition. Initial-state-only recordings cannot repeat.

To inspect a short sequence repeatedly, pause at its first frame and choose **Set repeat start**.
Navigate to its ending state and choose **Set repeat end**, then enable **Repeat** and Play.
The selection replays inputs from the start up to, but excluding, the end frame; the ending state is displayed and validated before rewinding.
Rewinds use bounded verified navigation, so a long initial prefix can take several ticks; **Cancel seek** leaves it paused.
Selection changes require paused playback. Ordinary navigation can still inspect any frame and finishes paused.
**Clear selection** restores whole-recording repetition. Restart preserves the selection; opening another recording clears it.

![Replay Repeat control beside the speed selector](images/session148-replay.png)

**Validate state** checks the paused boundary without advancing, including the initial or final state.
It checks available recorded checksums and input integrity; absent state checksums remain unverified.
Playback, seeking, held timeline controls and active game work disable this action.

![Validate the initial replay state without advancing](images/replay-validation.png)

Pause, stepping, seeking and speed changes clear any partial
slow-motion frame; restart and new imports keep your selected speed.
Press **Back one frame** to inspect the preceding state, including after completion or a checksum failure.
It pauses playback and uses the same bounded navigation as **Go**; **Cancel seek** can interrupt a long restore.
Use **Previous input change** and **Next input change** to inspect when either player's
recorded controls or confirmed/disconnected status changes. Each action selects a boundary
strictly before or after the displayed frame and finishes paused. The first input starts
at frame zero; the final state has no input. These actions use the same bounded,
verified navigation as **Go** and cannot skip corrupt history. Failed playback requires
**Restart** or an explicit **Go** before input-change navigation becomes available again.
Select **Status only** to skip ordinary control changes and jump directly to player status changes.
The actions become **Previous status change** and **Next status change**. Frame zero establishes
initial statuses; each later destination identifies a confirmed/disconnected transition for either player.
The filter preserves the same bounded verification and pause behavior as ordinary input-change navigation.
Select **Player 1** or **Player 2** beside it to inspect only that player's changes.
This also filters **Status only** destinations; **All players** restores the combined history.
The input display still shows both players, and navigation verifies the complete preceding history.
Player selection survives restart and file replacement. Seeking, timeline dragging and active game work hold the selector.

![Inspect a player disconnect without stopping at every control change](images/replay-status-navigation.png)

Use **Previous recorded checksum** and **Next recorded checksum** to find the recording's
state verification boundaries, including a recorded final state. These destinations are
available before playback visits them, even when checksums are sparse. Each action
validates the required input history and selected state, then finishes paused. It stops
at corrupt input or a mismatching checksum; finding a destination alone claims no validation.
A recording without state checksums has no such destinations. Failed playback requires
**Restart** or an explicit **Go** before these controls become available again.
Use **Previous checkpoint** and **Next checkpoint** to jump between retained, validated five-second boundaries.
When a recording includes a validated final-state checksum, its ending is also
retained within the checkpoint budget. **Next checkpoint** can return to that
ending after backward inspection, even between five-second boundaries.
These controls become available as playback builds its cache. They finish paused and cannot skip a playback failure.
Drag the timeline to preview an exact frame and recorded time, then release to navigate and pause.
The selected destination appears above the current playback status; the game stays at its actual frame until release.
Press **Download prefix** to save original inputs before the displayed frame as `fortress-replay-prefix-SOURCE-FRAME.frrp`.
The source fingerprint distinguishes prefixes from different recordings.
Native runs save under `user://`; browsers download the file. Reopening it reproduces that recorded prefix.
The export keeps original metadata and existing checksum evidence, including a v6 checksum at the selected ending.
It generates no new checksum and does not claim that unchecked history was validated.
After playback fails, you can still save the history preceding the failed boundary.
Seeking, timeline dragging and active game requests disable this action.
At frame zero, export requires an original v6 checksum that makes the empty prefix readable.

![Replay prefix download at the displayed frame](images/replay-prefix.png)

The [received-file browser gate](experiments/buffer-ownership.md#received-browser-replay-downloads)
checks actual prefix downloads and reopens their received bytes through this viewer.

The time display shows elapsed and total recorded minutes and seconds at 60 frames per second.
The timeline follows playback; dragging pauses it. You can select a new destination during a seek.
Enter a frame number and press **Enter** or **Go** for an exact forward or backward destination.
Accepted Enter navigation releases the frame field so playback shortcuts work again; a refused seek preserves editing focus. Navigation
uses bounded in-memory checkpoints from previously validated playback, then replays the
remaining inputs and checksums. A first visit still validates the full preceding history. Each UI tick processes at most 120 frames, and **Cancel seek**
pauses at the last validated boundary. Navigation finishes paused at the requested frame.
![Replay timeline selection previews a destination while the game remains at its displayed frame](images/replay-timeline.png)

Pausing at a seek destination validates that state through the same bounded snapshot callback as playback.
The recording row identifies the game and recorded engine. Hover over it for full engine, addon,
upstream, game and seed metadata, plus the selected file's byte count and SHA-256.
The tooltip separates the recorded engine from the engine running playback; metadata does not establish state validation.
Long metadata stays clipped in its row; hover reveals a width-limited plain-text tooltip that wraps long values.
A refused replacement keeps the current recording's identity.

![Replay provenance shown on hover](images/replay-provenance.png)

The display shows the current frame and stops at the first failed recorded checksum.
The selected-state line separately identifies a matching, unchecked or absent recorded state checksum.
The next-input line shows each player's recorded directions and confirmed or disconnected status
at the displayed frame. Combined directions remain visible, including opposing buttons.
It checks the row's stored input digest before showing controls, and hides mismatching values.
The final state has no next input; moving backward restores the selected row's display.
Advancing an input does not check its resulting state until you pause, step or finish a seek.
Input digests and cached snapshots do not count as recorded state checksums.
**Checksums checked** reports distinct matching state boundaries, the number of recorded checksums, and the recording length.
Repeated navigation does not count the same boundary twice; restart begins a fresh verification count.
Replay controls scroll within the upper part of the window, leaving the displayed game visible even after a failure.
Use vertical scrolling for later controls and error details; narrow windows also provide horizontal scrolling.
Wheel scrolling over the timeline scrolls the controls without seeking or clearing playback failures. Click or drag the timeline to seek.
Keyboard focus brings offscreen controls into view.

![Short replay window keeps failure details and the failed game visible](images/replay-layout-after.png)

Leaving the application pauses replay playback, including Repeat, and validates the displayed state.
Returning to the application does not resume automatically; press **Play** to continue.
An active seek still finishes at its selected paused destination. If game work is active, the pause waits for its owner to finish.

Playback controls, file selection and downloads disable while a game callback or manual replay request is active.
They become available again after the game releases its request; leaving the viewer remains available.
Restarting or opening another recording terminates the previous player, including retained handles.
Leaving either replay or diagnostic viewer also terminates its player and expires pending request views.
An earlier playback failure remains available; cancellation does not replace its cause.
Completion identifies whether the final state matched a recorded checksum. Historical recordings explicitly report
that their final state has no recorded checksum, even when every earlier checksum matched.
A recording with no checksums plays its inputs but explicitly reports that playback could not be verified.
Checksum failures show both the expected and actual values as hexadecimal strings, including failures at a seek target.
After a failure, press **Download failure** to retain `fortress-replay-failure.json`.
Browsers download the file; native runs save it under `user://`, replacing the previous report, and show its full path or an error.
The report includes the original replay file's SHA-256, recording and playback engine versions,
failure frame/code, failed request kind, comparison kind and hashes, checksum counts and the observed game state.
The message and report distinguish input integrity failures from state or restored-checkpoint mismatches.
Callback errors also name whether saving state, loading state or simulating input failed.
Keep the original `.frrp` with it: the report excludes the input history and cannot replay the match by itself.
The observed state is diagnostic evidence, not a claim that the failed boundary passed validation.
Reports are bounded to 16 KiB. Restart clears failure export; a rejected import retains the previous failure.
This report has a separate versioned schema and is not an input to **Inspect diagnostic file**.
![Replay failure report download](images/replay-failure.png)

**Back to online** returns to room setup.

The viewer accepts complete online integer recordings with seed 1701 for two to eight players.
It also accepts explicitly identified local spectator-example recordings for two players.
Both use one-byte inputs and support up to 36,000 frames. The selected game determines its initial state,
state callbacks and control names: spectator input shows Fire instead of Up. The file-size limit includes
every checksum and the maximum metadata header for that full ten-minute recording.
Other games, unknown game/addon/upstream versions, missing-input rows and invalid button bytes are rejected.
Recordings from the original Fortress baseline remain compatible after dependency-only baseline refreshes.
A failed import keeps the previous recording. Engine versions may differ; available
recorded checksums still must match. Checksums are not an authenticity guarantee.
For other games, use `FortressReplay.decode()` and `FortressReplayPlayer` with your
own initial state; see [replays](integration.md#record-and-replay-a-match).

## Leave and restart

**Leave / new room** detaches the fallback coordinator, direct and relay
adapters, membership adapter and SDK objects. In a native WebRTC match, Leave
stops gameplay immediately. The client uses SignalFish to ask other players to
stop sending and waits up to two seconds for their acknowledgments before
closing the local connections. Once Leave completes, join or create a fresh
room and ready again with the new room code.

A connection failure, membership change, reconnect or terminal rollback error
stops the old game and clears its gameplay queues. When SignalFish removes a
native mesh player, the survivors keep their signaling sockets and remaining
WebRTC connections until their own Leave. A waiting survivor closes its
connection if SignalFish still has not confirmed the departure after three
seconds. Other failures detach the mesh and close the SignalFish connection.
A failure during an active send finishes queue cleanup after the send unwinds.
Failed ticks service signaling without
advancing gameplay. The first failure message remains visible until Leave.
Automatic SDK reconnect is disabled.
Rejoining a server room cannot recover rollback
history or authorize a new session over old packet queues.

The application match identity is a domain-separated 16-byte SHA-256 prefix
of the fresh room UUID, sorted full player UUIDs and fixed game/config revision.
It is separate from the raw room UUID and each random transport-incarnation ID.
A new room changes that identity. The simulation uses the existing seeded,
fully snapshotted integer game; host clock and transport entropy never enter its
state. Keyboard input is retained across prediction or queue stalls until that
original frame is accepted.

## Suspension and expiry

The caller polls elapsed monotonic protocol time before retrying retained output
or receiving buffered gameplay. Running games also service their protocol clock
before SDK callbacks can end the room. Refused output never freezes that clock.
After a brief scheduling pause, a live session can resume through prediction
repair without replacing its identity or input history. Each caller tick advances
at most one new simulation frame; elapsed seconds never become invented inputs.
Godot also bounds physics catch-up to eight ticks per rendered frame by default.
Each of the eight service rounds permits one additional protocol poll after
draining diagnostic pressure, before receiving buffered bytes. Freeing a full
event or trace bank must not allow a completion reply to overtake expiry.
The service batch stops early once the transport is idle: a route that neither
moved bytes nor holds queued work has nothing left to do this frame, so the
remaining budget belongs to the game and the browser. A refused packet still
counts as traffic, so valid bytes queued behind it are never left unread.

The browser witness publishes the host's service cadence with the room state: the
largest wall-clock gap between consecutive service turns, the nominal fixed-tick
turns that pause covered, the transport time it spans and the longest wait from a
submitted local frame to its confirmed receipt. A starved host and a transport
that lost bytes therefore look different in the same room. The counters describe
one room and restart with the next one. The summary stays out of the canonical
game state, the retained diagnostics and any recording.

The running protocol expires after more than two seconds without an accepted
remote packet. Initial rollback synchronization has a 30-second application
deadline. Exact deadline boundaries remain eligible. A due handshake timeout
remains observable when token or outgoing-packet capacity prevents another retry.
An expired game stops before buffered packets can refresh liveness. Leave and
create a fresh room; returning to the tab cannot resurrect old history.

## Verification

The existing browser launcher now starts with the same `online_install.py` command above.
It uses a new project and empty engine configuration, cache and data directories for each
engine. Before installing the SDK, it checks the actual missing-SDK status label and runs
24 offline frames against an independent canonical replay. It then installs the optional
SDK, imports and exports the unmodified production scene using the documented preset.
Only afterward does it add a development observer for the five-room browser flow
and a separate live routing-plan case.
The observer records original submitted inputs and corrected state; it does not replace
simulation or transport implementation. The fixture uses the same HTTPS/WSS host as the
manual commands. Its owned server uses the same generated configuration with higher
traffic ceilings for repeated fault scenarios.

Run the regression after the [source-bound server build](signalfish-relay.md#reproduce-native-server-delivery):

```sh
SERVER_SOURCE=".cache/reference/$(python3 -c 'import json; print(json.load(open("docs/reference/pins.json"))["sources"]["server"]["root"])')"
python3 scripts/reference/signalfish_webrtc_probe.py --online-example \
  --server .cache/reference/results/signalfish-server-build/target/debug/signal-fish-server \
  --server-source "$SERVER_SOURCE" \
  --build-receipt .cache/reference/results/signalfish-server-build/build-receipt.json \
  --output .cache/reference/results/online-example
```

Both pinned engines run by default. Receipts record the exact install/export commands,
engine versions, source/tool hashes, clean installation inventories, offline canonical
state, browser input/rollback evidence and rendered `VERSION-online.png` screenshots.
CI runs the same command for Godot **4.3** and **4.7.2** with the pinned
Playwright and Chromium on Linux. Firefox, WebKit, mixed browsers, native WebRTC,
public hosting and WAN/NAT/TURN remain unverified release gates under
[browser coverage #39](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/39).
The harness can reuse verified tool archives; none of that development cache enters the
installed project or its fresh engine user directories.

Replace `--online-example` with `--online-replay-interruption` to run only the
paired Finish replay check. Both rooms hold original remote inputs and use the
shipped Finish replay control. One uses **Resume match** while the packets are still held,
checks the same confirmed prefix, then requests Finish again. Releasing the packets
allows it to capture the final-state checksum. The other closes the recorder's signaling socket and
verifies, before Leave, that the download contains the same confirmed bytes
observed while capture was pending.

Replace `--online-example` with `--online-wide-mesh` to exercise four- and
eight-player GDScript WebRTC rooms. It uses the shipped create, join and ready
controls in separate Chromium contexts. The witness closes one unreliable
channel and holds replacement signaling while the affected pair sends inputs
over private SignalFish relay. It checks confirmed state against original player inputs through
direct restoration and requires physical teardown of all channels and sockets.
The four-player silent room leaves and joins a second room on the same pages;
the second room's baseline relay capture must be empty.

Use `--online-turn-mesh` with Coturn (`turnserver`) on PATH to exercise physical
UDP TURN loss in a playable four-seat room. The witness verifies the selected
TURN candidates on the affected pair and stops the listener during a pending
rollback correction. It checks the accepted private SignalFish carrier, the
corrected boundary and later confirmed states on all seats, and fresh direct
inputs on the five unaffected pairs. A healthy control keeps TURN running and
repairs through WebRTC. A second cut disables the receive watch and must reach
the original protocol deadline while the affected browser connection is open.
This fixture qualifies local UDP loss and relay recovery.

Run the two-seat mixed-browser match with the pinned SDK, server and templates.
It uses headless Chromium, headed Firefox, local STUN and the shipped GDScript
online scene. On Ubuntu 24.04, install Xvfb, xdotool and Coturn, and prepare the
[pinned browsers](signalfish-webrtc.md#platform-and-evidence-limits).

```sh
build=.cache/reference/results/signalfish-server-build
server_source=".cache/reference/$(jq -er .sources.server.root docs/reference/pins.json)"
xvfb-run -a -s '-screen 0 1920x1080x24' python3 scripts/reference/signalfish_webrtc_probe.py \
  --online-mixed-browser --offline --server "$build/target/debug/signal-fish-server" \
  --server-source "$server_source" --build-receipt "$build/build-receipt.json" \
  --output .cache/reference/results/online-mixed-browser
```

The witness closes the original unreliable channel during a pending correction.
Both seats continue on addressed relay, then use replacement direct channels
on the same match. The receiving page observes the matching private carrier
while the original channel is closed and before the load that repairs the input.
Both seats match the canonical state after 40 original input rows. The receipt
includes bounded queues and physical teardown on both Godot pins.
The Chromium–Firefox mixed jobs also run this witness in Nightly Axes.

Replace `--online-mixed-browser` with `--online-wide-mixed-browser` and
use a new output directory to qualify four- and eight-seat mixed rooms.
Each size runs three fresh matches with alternating Chromium and Firefox seats.
The witness starts one browser instance per engine. Each seat has its own
browser context, page and physical connections. Every Firefox seat has a
visible window.
One keeps every original channel. The other two cut the original unreliable
channel while either Chromium or Firefox predicts the withheld input.

The receiver matches the exact private SignalFish carrier to the accepted
input and the rollback load. Untouched channels carry new input during repair.
Both affected seats then receive original input on replacement channels.
Each seat checks the canonical state after each of the first 40 original input
rows. The receipt records the frozen match, queue peaks, physical teardown,
and controls that remove the repair carrier or alter the corrected state.

Use `--online-promotion` to exercise server-issued relay-to-mesh promotion
through the example's **Request mesh** control. The witness qualifies a refusal
and a successful request after confirmed relay gameplay. It checks the server
result and reciprocal offerer roles and continues on relay while signaling waits. After release it blocks relay input
beyond each sender's recorded frontier. The original rollback match must
confirm newer inputs received over direct and match their canonical state.
Both rooms use a bounded 256-frame capture.

For each room, the witness holds bounded original input packets until both current
game instances have successfully simulated a predicted remote input. Only then does
it release the original keyboard inputs. Receipts bind this barrier to the room,
session and game lifetime; stale callbacks or channels cannot supply the proof.
Both peers must still restore, confirm and match the independent canonical state.


`tests/unit/test_online_example.gd` covers optional SDK scene loading, room
identity validation, real two-peer protocol startup over SDK transport doubles,
prediction stalls and held input recovery, caller-owned refusal retries and
terminal callback ordering. It runs through the ordinary headless test runner
with deterministic and fresh-process repeats. These injected tests establish
application behavior; exported browser evidence is a separate verification gate.

`tests/unit/test_online_startup.gd` delays one peer's final handshake reply
behind original gameplay on both direct and relay paths. Later keys change;
both peers must recover the exact earlier bytes. Valid early traffic is inert
until synchronization completes, and malformed traffic remains rejected.

`tests/unit/test_online_lifecycle.gd` covers exact expiry boundaries, retained
send pressure, saturated handshake tokens and bounded short-suspension recovery.
The browser witness pauses both actual Chromium page threads through acknowledged
CDP debugger commands. It measures host/protocol clock gaps, corrected original-input
prefixes after a short pause, and actual frozen frames after an overdue pause.
This controlled execution pause does not establish hidden-tab policies, operating
system sleep or Firefox/WebKit behavior.

The same exported witness verifies that overdue games close their signaling
sockets before Leave. It then cuts both actual signaling socket pairs during
another active game, requires frozen terminal frames and physical connection
cleanup before Leave, and plays a fresh room with a new rollback identity.
A separate fourth-room stage kills the owned server process during gameplay,
with retained relay sends and one delayed original input per peer. It verifies
the process exit, frozen failed frontiers, unchanged recovery messages and full
connection cleanup before Leave. The same binary/configuration restarts on the
same endpoint with a different live process handle and bounded readiness checks.
Both players explicitly Leave, then play a fifth room with fresh room and rollback
identities. Original old-room bytes sent over the new direct channels are counted
and discarded; corrected prefixes still match the new original keyboard inputs.
The witness also invokes captured old SDK info, room, ready and error callbacks
after the fifth game starts. Connection revisions fence those callbacks; they
cannot change the fresh game, readiness, protocol configuration or message.

This proves explicit fresh-room recovery after socket outage and server-process
death and requires a fresh match afterward. Within a live room, the mesh can
replace a closed direct link on the accepted plan while gameplay continues on
relay. In-place ICE restart, WAN/NAT/TURN and the full browser matrix
remain separate acceptance
cases under [the lifecycle issue](https://github.com/Ambiguous-Interactive/fortress-rollback-godot/issues/38).
