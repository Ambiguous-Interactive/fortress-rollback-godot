extends RefCounted

# Value: protects=fresh lobby lifetime; fails_when=retained old SDK callbacks mutate new state; seam=production connection callback routing
const Lobby = preload("res://examples/online/lobby.gd")
const Bridge = preload("res://scripts/reference/browser/online_bridge.gd")
const Callbacks = preload("res://examples/online/callbacks.gd")
const Match = preload("res://examples/online/match.gd")


class Client:
	extends Node
	signal protocol_info(info: RefCounted)
	signal room_joined(info: RefCounted)
	signal lobby_state_changed(value: int, players: PackedStringArray, ready: bool)
	signal protocol_error(reason: String)
	signal connection_failed
	signal authentication_error(reason: String)
	signal room_join_failed(code: int, reason: String)
	signal server_error(code: int, reason: String, extra: String)
	signal reconnection_failed
	signal disconnected(code: int, reason: String)
	signal going_away
	signal room_left
	signal reconnected


	func close(_code: int, _reason: String) -> Error:
		return OK


class Scene:
	extends Node2D
	var controller: Lobby = Lobby.new()


class JoiningClient:
	extends Client
	var polls: int = 0
	var closes: int = 0
	var deliver_room: bool = false


	func poll() -> void:
		polls += 1
		if deliver_room:
			room_joined.emit(RefCounted.new())


	func is_authenticated() -> bool:
		return false


	func close(_code: int, _reason: String) -> Error:
		closes += 1
		return OK


class JoiningMesh:
	extends Node
	var polls: int = 0


	func poll() -> void:
		polls += 1


func cases() -> PackedStringArray:
	return PackedStringArray(
		["stale_callbacks", "current_failure_payloads", "released_owner", "captured_target", "terminal_input_capture", "wide_capture", "join_deadline", "fresh_room_capture"]
	)


func run_case(name: String, context: RefCounted) -> void:
	if name == "wide_capture":
		_wide_capture(context)
		context.finish()
		return
	if name == "fresh_room_capture":
		_fresh_room_capture(context)
		context.finish()
		return
	if name == "join_deadline":
		_join_deadline(context)
		context.finish()
		return
	if name == "terminal_input_capture":
		_terminal_input_capture(context)
		context.finish()
		return

	if name == "captured_target":
		var bridge: Bridge = Bridge.new()
		var scene: Scene = Scene.new()
		bridge.scene = scene
		var lobby: Lobby = scene.controller
		lobby.client = Client.new()
		lobby._info = RefCounted.new()
		lobby._connect_callbacks()
		var unrelated: Callbacks = Callbacks.new(lobby, lobby._connection_revision)
		lobby.client.protocol_info.connect(unrelated.on_info)
		bridge._command({ "kind": "capture_callbacks" })
		context.equal(bridge.old_callbacks.size(), 4, "actual observer captures all required SDK callback kinds")
		lobby.disconnect_room()
		lobby.client = Client.new()
		lobby._connect_callbacks()
		lobby.state = "playing"
		for callback: Dictionary in bridge.old_callbacks:
			context.equal(callback.callable.is_valid(), true, "actual capture retains the old callback target after replacement")
			if callback.kind == "protocol_error" and callback.callable.is_valid():
				callback.callable.call("retained old error")
		context.equal(lobby.state, "playing", "the retained old callback executes but cannot stop the fresh lifetime")
		lobby.disconnect_room()
		bridge.free()
		scene.free()
	elif name == "released_owner":
		var owner: Lobby = Lobby.new()
		var weak: WeakRef = weakref(owner)
		var callback: Callbacks = Callbacks.new(owner, 0)
		owner = null
		context.equal(weak.get_ref(), null, "callback routing does not keep the owning controller alive")
		callback.on_protocol_error("released")
		context.equal(weak.get_ref(), null, "late delivery to a released owner is inert")
	elif name == "stale_callbacks":
		var lobby: Lobby = Lobby.new()
		lobby.client = Client.new()
		lobby._connect_callbacks()
		var old: Callbacks = lobby._callbacks
		var old_revision: int = lobby._connection_revision
		lobby.disconnect_room()
		context.equal(lobby._connection_revision > old_revision, true, "Leave invalidates callbacks before freeing the client")
		lobby.client = Client.new()
		lobby._connect_callbacks()
		lobby.state = "playing"
		lobby.message = "fresh game"
		lobby.has_readied = true
		lobby.all_ready = true
		lobby._joined = true
		var current_info: RefCounted = RefCounted.new()
		lobby._info = current_info
		old.on_info(RefCounted.new())
		old.on_room(null)
		old.on_lobby(0, PackedStringArray(), false)
		old.on_failure("stale", 23, "old room")
		old.on_protocol_error("stale protocol error")
		context.equal(lobby.state, "playing", "old room and error callbacks cannot stop a fresh game")
		context.equal(lobby.message, "fresh game", "old error cannot overwrite the current message")
		context.equal(lobby.has_readied and lobby.all_ready, true, "old ready state cannot change fresh readiness")
		context.equal(lobby._info, current_info, "old protocol info cannot replace the new configuration")
		lobby.client.protocol_error.emit("current failure")
		context.equal(lobby.state, "failed", "current lifetime failure still stops the game")
		context.equal(lobby.message.begins_with("SignalFish: current failure"), true, "current failure retains its actual reason")
		lobby.disconnect_room()
	else:
		for count: int in 4:
			var lobby: Lobby = Lobby.new()
			var client: Client = Client.new()
			lobby.client = client
			lobby._connect_callbacks()
			lobby.state = "connecting"
			match count:
				0:
					client.connection_failed.emit()
				1:
					client.authentication_error.emit("failed")
				2:
					client.room_join_failed.emit(23, "failed")
				3:
					client.server_error.emit(23, "failed", "payload")
			context.equal(lobby.state, "failed", "current SDK failure preserves arity %d" % count)
			lobby.disconnect_room()
	context.finish()


# Value: protects=connection expiry before buffered SDK work; fails_when=RoomJoined wins on an expired turn; seam=production lobby service and callbacks
func _join_deadline(context: RefCounted) -> void:
	for phase: String in ["connecting", "joining"]:
		for offset: int in [-1, 0, 1]:
			var lobby: Lobby = Lobby.new()
			var client: JoiningClient = JoiningClient.new()
			var mesh: JoiningMesh = JoiningMesh.new()
			lobby.client = client
			lobby.mesh = mesh
			lobby._connect_callbacks()
			lobby.state = phase
			lobby._deadline = Lobby.JOIN_TIMEOUT_US
			client.deliver_room = phase == "joining"

			lobby.tick(lobby._deadline + offset, 0)

			var label: String = "%s at deadline offset %d" % [phase, offset]
			var live: bool = offset < 0
			context.equal(lobby.state, ("lobby" if client.deliver_room else phase) if live else "failed", label)
			context.equal(lobby._joined, live and client.deliver_room, "accepted room: " + label)
			context.equal(client.polls, int(live), "SDK polls: " + label)
			context.equal(mesh.polls, int(live), "mesh polls: " + label)
			context.equal(client.closes, int(not live), "socket close requests: " + label)
			if not live:
				context.equal(lobby.message.begins_with("Connection or room join timed out."), true, label)
				lobby.tick(lobby._deadline + offset + 1, 0)
				context.equal(lobby.state, "failed", "close polling preserves failure: " + label)
				context.equal(lobby._joined, false, "close polling cannot accept a late room: " + label)
				context.equal(client.polls, 1, "close polling still services the socket: " + label)
				context.equal(client.closes, 1, "close polling leaves the original close request in place: " + label)
			lobby.disconnect_room()


# Value: protects=last sender input survives shutdown before render capture; fails_when=observer requires a live transport; seam=actual observer boundary.
func _terminal_input_capture(context: RefCounted) -> void:
	var config: Bridge.Session.Config = Bridge.Session.Config.new()
	config.max_snapshot_bytes = Bridge.Simulation.SNAPSHOT_BYTES
	config.storage_budget_bytes = config.required_storage_bytes()
	var core: Bridge.Session = Bridge.Session.new()
	context.equal(core.configure(config), Bridge.Session.Code.OK, "source session configures")
	var bridge: Bridge = Bridge.new()
	bridge.observed = Bridge.ObservedGame.new()
	var lobby: Bridge.ObservedLobby = Bridge.ObservedLobby.new()
	lobby.game_match.peer._core = core
	lobby.game_match.local_slot = 0
	lobby.game_match.has_started = true
	var driver: Bridge.Driver = Bridge.Driver.new(core, bridge.observed)
	for frame: int in 2:
		var samples: Array[Bridge.Driver.LocalInput] = [
			Bridge.Driver.LocalInput.new(0, frame, PackedByteArray([frame + 1])),
			Bridge.Driver.LocalInput.new(1, frame, PackedByteArray([4])),
		]
		context.equal(driver.step(frame, samples).code, Bridge.Session.Code.OK, "source submits actual input")
		if frame == 0:
			bridge._capture_inputs(lobby)
	context.equal(bridge.inputs, [1], "first render captures first input only")
	lobby.game_match.detach()
	bridge._capture_inputs(lobby)
	context.equal(bridge.inputs, [1, 2], "shutdown before next render retains the final actual input")
	bridge.free()


# Value: protects=slow wide-mesh rooms beyond 256 frames;
# fails_when=observer truncates inputs or drops sparse checkpoints after the dense window;
# seam=actual observer capture
func _wide_capture(context: RefCounted) -> void:
	var config: Bridge.Session.Config = Bridge.Session.Config.new()
	config.sync_test = false
	config.check_distance = 0
	config.max_snapshot_bytes = Bridge.Simulation.SNAPSHOT_BYTES
	config.storage_budget_bytes = config.required_storage_bytes()
	var core: Bridge.Session = Bridge.Session.new()
	context.equal(core.configure(config), Bridge.Session.Code.OK, "wide source session configures")
	var bridge: Bridge = Bridge.new()
	bridge.observed = Bridge.ObservedGame.new()
	bridge.observed.wide_mesh = true
	var lobby: Bridge.ObservedLobby = Bridge.ObservedLobby.new()
	lobby.observe_wide_mesh = true
	lobby.game_match.peer._core = core
	lobby.game_match.local_slot = 0
	lobby.game_match.has_started = true
	var driver: Bridge.Driver = Bridge.Driver.new(core, bridge.observed)
	for frame: int in 258:
		var samples: Array[Bridge.Driver.LocalInput] = [
			Bridge.Driver.LocalInput.new(0, frame, PackedByteArray([frame % 16])),
			Bridge.Driver.LocalInput.new(1, frame, PackedByteArray([4])),
		]
		context.equal(driver.step(frame, samples).code, Bridge.Session.Code.OK, "wide source submits actual input")
		bridge._capture_inputs(lobby)
	context.equal(bridge.inputs.size(), 258, "wide capture keeps input history beyond the dense 256-frame window")
	context.equal(bridge.observed.saves.has(255), true, "dense canonical boundary is retained")
	context.equal(bridge.observed.saves.has(256), true, "sparse canonical checkpoint is retained after the dense window")
	context.equal(bridge.observed.saves.has(257), false, "non-checkpoint frame beyond the dense window is omitted")
	context.equal(Bridge.confirmed_snapshots(core, bridge.observed.saves).has("256"), true, "long canonical checkpoint is published")
	context.equal(Bridge.snapshot_ceiling(core) >= 256, true, "long canonical publication reports its effective ceiling")
	context.equal(Bridge.snapshots_through({ "0": "aa", "200": "bb", "208": "cc" }, 200), { "0": "aa", "200": "bb" }, "publication drops checkpoints above the effective ceiling")
	context.equal(Bridge.snapshots_through({ "0": "aa", "200": "bb" }, -1), { }, "publication hides checkpoints while no horizon is safe")
	lobby.game_match.detach()
	bridge.free()


# Value: protects=one room's captured relay and queue summary; fails_when=a publish after a new match reports the previous room; seam=actual publish guard.
func _fresh_room_capture(context: RefCounted) -> void:
	var lobby: Bridge.ObservedLobby = Bridge.ObservedLobby.new()
	lobby._observed_match = lobby.game_match
	lobby.mesh_relay_peers = { "first-room-peer": true }
	lobby.mesh_queue_samples = { "relay_received": 9, "relay_pending": 8, "direct_pending": 7, "coordinator_pending": 6 }
	lobby.turn_queue_bytes = { "relay_received": 5, "relay_pending": 4, "direct_pending": 3, "coordinator_pending": 2 }
	lobby.reset_if_new_room()
	context.equal(lobby.mesh_relay_peers, { "first-room-peer": true }, "a publish in the same room keeps its relay history")
	context.equal(lobby.mesh_queue_samples.relay_received, 9, "a publish in the same room keeps its queue peaks")
	for room: int in 2:
		lobby.game_match = Match.new()
		lobby.reset_if_new_room()
		context.equal(lobby._observed_match, lobby.game_match, "the observer adopts new match %d" % room)
		context.equal(lobby.mesh_relay_peers.is_empty(), true, "new match %d clears the previous room's relay history" % room)
		for key: String in ["relay_received", "relay_pending", "direct_pending", "coordinator_pending"]:
			context.equal(lobby.mesh_queue_samples[key], 0, "new match %d clears the sampled queue peak %s" % [room, key])
			context.equal(lobby.turn_queue_bytes[key], 0, "new match %d clears the turn queue peak %s" % [room, key])
		lobby.mesh_relay_peers = { "next-room-peer": true }
		lobby.mesh_queue_samples.relay_received = 9
		lobby.turn_queue_bytes.relay_received = 5
