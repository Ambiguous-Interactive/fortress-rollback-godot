extends Node

# Development observer: actual scene/UI and actual driver remain the execution path.
const Scene = preload("res://examples/online/online.tscn")
const Simulation = preload("res://examples/offline/simulation.gd")
const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
const Writer = preload("res://addons/fortress_rollback/core/snapshot_writer.gd")
const Reader = preload("res://addons/fortress_rollback/core/snapshot_reader.gd")
const Queue = preload("res://addons/fortress_rollback/core/input_queue.gd")
const Lobby = preload("res://examples/online/lobby.gd")
const Fallback = preload("res://addons/fortress_rollback/transport/signalfish_fallback.gd")
const SocketTransport = preload("res://addons/fortress_rollback/transport/signalfish_websocket_transport.gd")
const Session = preload("res://addons/fortress_rollback/core/session.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")
const Replay = preload("res://addons/fortress_rollback/core/replay.gd")
const ReplayPlayer = preload("res://addons/fortress_rollback/core/replay_player.gd")
# A 16 KiB replay becomes 32 KiB of hex; reserve bounded JSON field overhead.
const MAX_COMMAND_CHARS: int = 2 * 16384 + 1024
# Wide rooms keep playing over relay while replacement signaling retries. Keep
# every canonical boundary through the dense window and sparse checkpoints after
# it so a slow replacement still has bounded post-recovery evidence.
const MAX_OBSERVED_FRAMES: int = 8192
const DENSE_SNAPSHOT_FRAMES: int = 256
const SPARSE_SNAPSHOT_INTERVAL: int = 16


## Bounded summary of the host's service cadence and of its confirmation waits.
## The clock is injected: the exported page passes the real host clock, native suites pass their own.
## The summary never enters the canonical game state, the retained diagnostics or a recording.
class Scheduling:
	var turns: int = 0
	var max_gap_us: int = 0
	var max_gap_turns: int = 1
	var max_gap_transport_us: int = 0
	var confirmation_max_gap_us: int = 0
	var confirmation_max_gap_turns: int = 1
	var confirmed_frames: int = 0

	var _last_turn_us: int = -1
	var _last_transport_us: int = 0
	var _last_current: int = -1
	var _last_confirmed: int = -1
	var _submitted: Dictionary = { }


	## A new room starts a new summary: the counters describe one room, not the page.
	func reset() -> void:
		turns = 0
		max_gap_us = 0
		max_gap_turns = 1
		max_gap_transport_us = 0
		confirmation_max_gap_us = 0
		confirmation_max_gap_turns = 1
		confirmed_frames = 0
		_last_turn_us = -1
		_last_transport_us = 0
		_last_current = -1
		_last_confirmed = -1
		_submitted.clear()


	## One service turn: the host clock, the elapsed transport clock and the local/confirmed frames.
	## A turn outside a running match stamps no frame, so room setup is not a confirmation wait.
	func record_turn(now_us: int, transport_us: int, current: int, confirmed: int, running: bool = true) -> void:
		if now_us < _last_turn_us:
			return
		if _last_turn_us >= 0:
			var gap: int = now_us - _last_turn_us
			if gap > max_gap_us:
				max_gap_us = gap
				max_gap_turns = _nominal_turns(gap)
				# A new room restarts the transport clock, so the covered time never goes backwards.
				max_gap_transport_us = maxi(0, transport_us - _last_transport_us)
		turns += 1
		_last_turn_us = now_us
		_last_transport_us = transport_us
		if not running:
			return
		# A running session starts with no confirmed frame: the frames it submits are
		# stamped anyway, so the first confirmation still reports its wait.
		if current > _last_current:
			for frame: int in range(_last_current + 1, current + 1):
				_submitted[frame] = now_us
		_last_current = maxi(_last_current, current)
		if confirmed > _last_confirmed:
			for frame: int in range(_last_confirmed + 1, confirmed + 1):
				var gap: int = now_us - int(_submitted.get(frame, now_us))
				if gap > confirmation_max_gap_us:
					confirmation_max_gap_us = gap
					confirmation_max_gap_turns = _nominal_turns(gap)
				_submitted.erase(frame)
			confirmed_frames += confirmed - _last_confirmed
			_last_confirmed = confirmed
		# Only the frames between the confirmed frontier and the current frame stay retained.
		for frame: Variant in _submitted.keys():
			if int(frame) <= confirmed:
				_submitted.erase(frame)


	## The nominal fixed-tick turns a pause covered.
	func _nominal_turns(gap_us: int) -> int:
		return maxi(1, gap_us * maxi(1, Engine.physics_ticks_per_second) / 1000000)


	func summary() -> Dictionary:
		return {
			"turns": turns,
			"ticks_per_second": maxi(1, Engine.physics_ticks_per_second),
			"max_gap_us": max_gap_us,
			"max_gap_turns": max_gap_turns,
			"max_gap_transport_us": max_gap_transport_us,
			"confirmation_max_gap_us": confirmation_max_gap_us,
			"confirmation_max_gap_turns": confirmation_max_gap_turns,
			"confirmed_frames": confirmed_frames,
		}


class TurnMultiplayer:
	extends "res://addons/fortress_rollback/transport/signalfish_webrtc_multiplayer_peer.gd"

	var sdk_client: Node
	var mesh_script: Script


	@warning_ignore("native_method_override")
	func add_peer(
		connection: WebRTCPeerConnection,
		peer_id: int,
		unreliable_lifetime: int = 1,
	) -> Error:
		for player: RefCounted in sdk_client.call("get_players"):
			var uuid: String = player.get("id")
			if mesh_script.call("uuid_to_peer_id", uuid) == peer_id:
				JavaScriptBridge.eval("window.fortressTurnMesh.configurePeer(" + JSON.stringify(uuid) + ")")
				return super.add_peer(connection, peer_id, unreliable_lifetime)
		return ERR_INVALID_DATA


class ObservedRelay:
	extends "res://addons/fortress_rollback/transport/signalfish_relay.gd"

	const RelayTypes = preload("res://addons/fortress_rollback/transport/signalfish_relay_types.gd")

	var repair: Dictionary = { }
	var turn_mesh: bool = false
	var _repair_frame: int = -1
	var _repair_slot: int = -1
	var _absent_at_poll: bool = false
	var _queued_capture: Incoming
	var _carriers: Dictionary = { }


	func _on_binary(from_uuid: String, encoding: int, bytes: PackedByteArray) -> void:
		var before: int = _received.size()
		super._on_binary(from_uuid, encoding, bytes)
		if turn_mesh or not repair.is_empty() or _received.size() <= before:
			return
		var target: String = str(JavaScriptBridge.eval("window.fortressRelayReconnect.repairSender ?? ''"))
		if from_uuid.replace("-", "") != target:
			return
		var incoming: Incoming = _received.back()
		var missing: int = int(JavaScriptBridge.eval("window.fortressRelayReconnect.repairFrame ?? -1"))
		if _covers(incoming.payload, missing):
			_repair_frame = missing
			_repair_slot = _membership.slot(from_uuid)
			_queued_capture = incoming


	# The SDK emits game_data_binary_received synchronously during this transport signal.
	func capture_carrier(bytes: PackedByteArray, is_text: bool) -> void:
		if _queued_capture != null and not is_text:
			_carriers[_queued_capture] = bytes.hex_encode()
		_queued_capture = null


	func poll(now_us: int, next_token_factory: Callable = Callable()) -> RelayTypes.Result:
		if _repair_frame >= 0 and repair.is_empty() and _peer != null:
			_absent_at_poll = _peer._core.retained_input(_repair_slot, _repair_frame).is_empty()
		return super.poll(now_us, next_token_factory)


	func _consume_incoming(accepted_at_us: int = -1) -> void:
		var incoming: Incoming = _received[0]
		var carrier: String = _carriers.get(incoming, "")
		_carriers.erase(incoming)
		super._consume_incoming(accepted_at_us)
		if accepted_at_us < 0 or not repair.is_empty():
			return
		var missing: int = _repair_frame
		var slot: int = _repair_slot
		if turn_mesh:
			missing = int(JavaScriptBridge.eval("window.fortressTurnMesh.repair?.frame ?? -1"))
			if incoming.sender != str(JavaScriptBridge.eval("window.fortressTurnMesh.target")) or not _covers(incoming.payload, missing):
				return
			slot = _membership.slot(incoming.sender)
		elif missing < 0 or slot < 0:
			return
		var sample: PackedByteArray = _peer._core.retained_input(slot, missing)
		if sample.is_empty():
			return
		var wire: String = incoming.payload.hex_encode()
		var input: String = sample.hex_encode()
		var accepted: bool = turn_mesh or (_absent_at_poll and not carrier.is_empty())
		repair = { "slot": slot, "frame": missing, "wire": wire, "input": input, "accepted": accepted, "at_us": accepted_at_us }
		if not turn_mesh:
			# The first retained original owns the verdict even if the delivery lacks a private carrier.
			repair["was_absent"] = _absent_at_poll
			repair["carrier_observed"] = not carrier.is_empty()
			if accepted:
				JavaScriptBridge.eval("window.fortressWideMesh.recordRelayRepair(...%s)" % JSON.stringify([wire, input, carrier, _absent_at_poll]))


	static func _covers(payload: PackedByteArray, frame: int) -> bool:
		if payload.size() < 54 or payload.decode_u16(6) != 3:
			return false
		var first: int = payload.decode_s32(44)
		return first <= frame and frame < first + payload.decode_u16(52)


class ObservedFallback:
	extends Fallback

	func _activate_relay(uuid: String, trigger: String, readiness: int = -1) -> void:
		var watch: Dictionary = _direct_since.get(uuid, { })
		var observation: Dictionary = {
			"local_slot": _membership.slot(_membership.local_uuid()),
			"remote_slot": _membership.slot(uuid),
			"trigger": trigger,
			"transport_us": _last_now,
			"revision": _revision,
		}
		if trigger == "receive_silence":
			observation.merge(
				{
					"direct_since_us": watch.since,
					"direct_channel_instance_id": watch.channel,
					"last_direct_us": _direct.last_received_us(uuid),
					"last_relay_us": _relay.last_received_us(uuid),
					"silence_limit_us": _options.direct_silence_us,
				}
			)
		elif trigger == "send_unavailable":
			observation.merge({ "unavailable_since_us": _unavailable_since[uuid], "fallback_after_us": _options.fallback_after_us, "readiness": readiness })
		elif trigger == "plan_revision":
			observation["next_revision"] = _adapter.status().lifetime_revision
		super._activate_relay(uuid, trigger, readiness)
		JavaScriptBridge.eval("window.fortressWideMesh.recordRelayActivation(" + JSON.stringify(observation) + ")")


class ObservedLobby:
	extends Lobby
	var resume: Dictionary = { }
	var label: String = ""
	var scheduling: Scheduling = Scheduling.new()

	var _observed_match: Variant = null
	var relay_room: bool = false
	var observe_wide_mesh: bool = false
	var turn_mesh: bool = false
	var turn_watch_us: int = -1
	var turn_disconnect_us: int = -1
	var turn_expiry_clocks: Dictionary = { }
	var _previous_turn_clocks: Dictionary = { }
	var _previous_turn_host_us: int = -1
	var turn_queue_bytes: Dictionary = { "relay_received": 0, "relay_pending": 0, "direct_pending": 0, "coordinator_pending": 0 }
	var mesh_setup: Dictionary = { }
	var mesh_queue_samples: Dictionary = { "relay_received": 0, "relay_pending": 0, "direct_pending": 0, "coordinator_pending": 0 }
	var mesh_relay_peers: Dictionary = { }
	var reconnect_info: RefCounted
	var prepare_finalized_match: bool = false
	var promotion: Dictionary = { }
	var promotion_mesh_boundary: Dictionary = { }


	## A new room starts a new summary, so the counters describe one room.
	func connect_room(endpoint: String, player_name: String, room: String, now_us: int, slots: int = 2) -> Error:
		return _observe_connection(super.connect_room(endpoint, player_name, room, now_us, slots))


	func connect_relay_room(endpoint: String, player_name: String, room: String, now_us: int, slots: int) -> Error:
		return _observe_connection(super.connect_relay_room(endpoint, player_name, room, now_us, slots))


	func _reset_room_summary() -> void:
		scheduling.reset()
		mesh_relay_peers.clear()
		for key: String in mesh_queue_samples:
			mesh_queue_samples[key] = 0
		for key: String in turn_queue_bytes:
			turn_queue_bytes[key] = 0


	## A new room starts a new summary; every publish and tick calls this first.
	func reset_if_new_room() -> void:
		if game_match != _observed_match:
			_observed_match = game_match
			_reset_room_summary()


	func _observe_connection(code: Error) -> Error:
		if code == OK and OS.has_feature("web"):
			# Read the underlying pinned SDK socket before the first poll.
			var transport: RefCounted = client.get("transport")
			var wrapper: RefCounted = transport.get("_peer")
			var socket: WebSocketPeer = wrapper.get("_peer")
			if socket.inbound_buffer_size != SocketTransport.RECEIVE_BYTES or socket.outbound_buffer_size != WebSocketPeer.new().outbound_buffer_size:
				push_error("The shipped online example opened a WebSocket with the wrong receive or send reservation.")
				disconnect_room()
				return ERR_INVALID_DATA
			if turn_mesh or bool(JavaScriptBridge.eval("window.fortressWideMesh?.exactRepair === true")):
				var relay: ObservedRelay = ObservedRelay.new()
				relay.turn_mesh = turn_mesh
				game_match.relay = relay
				if not turn_mesh:
					transport.connect("packet_received", relay.capture_carrier)
			if bool(JavaScriptBridge.eval("Boolean(window.fortressWideMesh?.recordRelayActivation)")):
				game_match.fallback = ObservedFallback.new()
			if turn_mesh:
				mesh.set("multiplayer_peer_factory", _turn_multiplayer.bind(client, mesh.get_script()))
			if observe_wide_mesh:
				# Capture the shipped setup before the fixture installs its observing game.
				mesh_setup = {
					"game_slots": game_match.game.x.size(),
					"configured_poll_packets": _config.get("max_inbound_packets_per_poll"),
					"socket_poll_packets": transport.get("max_packets_per_poll"),
				}
		reset_if_new_room()
		return code


	func _turn_multiplayer(sdk_client: Node, mesh_script: Script) -> WebRTCMultiplayerPeer:
		var peer: TurnMultiplayer = TurnMultiplayer.new()
		peer.sdk_client = sdk_client
		peer.mesh_script = mesh_script
		return peer


	func _maybe_start_transport(route: String, now_us: int, revision: int) -> void:
		super._maybe_start_transport(route, now_us, revision)
		if turn_mesh and state == "playing":
			var options: RefCounted = game_match.fallback.get("_options")
			if bool(JavaScriptBridge.eval("window.fortressTurnMesh.watchDisabled")):
				options.set("direct_silence_us", 0)
			turn_watch_us = options.get("direct_silence_us")
			turn_disconnect_us = game_match.peer._lifecycle.disconnect_timeout_us


	func _turn_clocks(peers: Dictionary) -> Dictionary:
		var clocks: Dictionary = { }
		for identity: String in peers:
			var uuid: String = game_match.membership.uuid_for_remote_identity(identity.hex_decode())
			var endpoint: Dictionary = peers[identity]
			clocks[uuid] = { "identity": identity, "state": endpoint.state, "now_us": endpoint.now_us, "last_recv_us": endpoint.last_recv_us }
		return clocks


	func _fail(reason: String) -> void:
		if turn_mesh and state == "playing":
			turn_expiry_clocks = _turn_clocks(game_match.peer.network_status().peers)
			for uuid: String in turn_expiry_clocks:
				turn_expiry_clocks[uuid]["previous"] = _previous_turn_clocks.get(uuid, { })
				turn_expiry_clocks[uuid]["previous_host_us"] = _previous_turn_host_us
			JavaScriptBridge.eval("window.fortressTurnMesh.terminal()")
		super._fail(reason)


	func _on_room(info: RefCounted) -> void:
		super._on_room(info)
		if relay_room and state == "lobby":
			reconnect_info = info
		if prepare_finalized_match:
			_prepare_promoted_room()


	func watch_finalized_roster() -> void:
		client.connect(
			"player_joined",
			func(_player: RefCounted) -> void:
				_prepare_promoted_room(),
			CONNECT_ONE_SHOT,
		)


	func _prepare_promoted_room() -> void:
		# The fixture's temporary seat finalized the room. Freeze the new game
		# roster before the following real SessionPlan reaches the SDK listeners.
		var roster: PackedStringArray = []
		for player: RefCounted in client.call("get_players"):
			roster.append(player.get("id"))
		if state != "lobby" or roster.size() != player_count:
			push_error("The finalized fixture roster is incomplete.")
			return
		game_match.follow_transport_plans = true
		var code: Error = game_match.freeze(client, mesh, roster, Crypto.new().generate_random_bytes(8))
		if code != OK:
			push_error("Could not freeze the finalized fixture roster (%d)." % code)
			return
		has_readied = true
		client.connect("session_plan", _observe_promotion_plan)


	func _observe_promotion_plan(plan: RefCounted) -> void:
		var route: Dictionary = game_match.adapter.status()
		if route.route != "mesh" or route.generation != plan.get("generation") or not promotion_mesh_boundary.is_empty():
			return
		var core: Session = game_match.peer._core
		promotion_mesh_boundary = { "generation": route.generation, "submitted": core.received_frames()[game_match.local_slot], "confirmed": core.status().confirmed_frame }


	func promote_to_mesh() -> Error:
		var code: Error = super.promote_to_mesh()
		promotion["code"] = code
		return code


	func _record_promotion(result: RefCounted) -> void:
		var data: Dictionary = result.get("data")
		promotion["operation_id"] = result.get("operation_id")
		promotion["result_type"] = result.get("result_type")
		promotion["generation"] = data.get("generation", "")
		promotion["error_code"] = data.get("error_code", "")


	func _poll_client() -> int:
		var budget: int = super._poll_client()
		if observe_wide_mesh and state == "playing":
			mesh_queue_samples.relay_received = maxi(mesh_queue_samples.relay_received, game_match.relay.status().received_packets)
			if turn_mesh:
				turn_queue_bytes.relay_received = maxi(turn_queue_bytes.relay_received, game_match.relay.status().received_bytes)
		return budget


	func tick(now_us: int, buttons: int) -> void:
		reset_if_new_room()
		var armed: String = str(JavaScriptBridge.eval("window.fortressOnlineResumeLabel || ''"))
		if armed != label:
			label = armed
			resume.clear()
		var before: int = game_match.peer.status().current_frame
		var clock_before: int = _last_now
		var network_before: Dictionary = game_match.peer.network_status()
		var protocol_before: int = network_before.last_now_us
		var was_playing: bool = state == "playing"
		if turn_watch_us == 0 and was_playing:
			_previous_turn_clocks = _turn_clocks(network_before.peers)
			_previous_turn_host_us = clock_before
		super.tick(now_us, buttons)
		if observe_wide_mesh and state == "playing":
			var routes: Dictionary = game_match.fallback.status()
			mesh_queue_samples.direct_pending = maxi(mesh_queue_samples.direct_pending, routes.direct.get("pending_packets", 0))
			mesh_queue_samples.coordinator_pending = maxi(mesh_queue_samples.coordinator_pending, routes.pending_packets)
			mesh_queue_samples.relay_pending = maxi(mesh_queue_samples.relay_pending, routes.relay.pending_packets)
			if turn_mesh:
				turn_queue_bytes.direct_pending = maxi(turn_queue_bytes.direct_pending, routes.direct.get("pending_bytes", 0))
				turn_queue_bytes.relay_pending = maxi(turn_queue_bytes.relay_pending, routes.relay.pending_bytes)
				turn_queue_bytes.coordinator_pending = maxi(turn_queue_bytes.coordinator_pending, routes.pending_bytes)
			for uuid: String in routes.relay_peers:
				mesh_relay_peers[uuid] = true
		if was_playing and not label.is_empty() and now_us - clock_before > int(resume.get("gap_us", 0)):
			resume = {
				"label": label,
				"host_before_us": clock_before,
				"host_after_us": now_us,
				"gap_us": now_us - clock_before,
				"protocol_before_us": protocol_before,
				"protocol_after_us": game_match.peer.network_status().last_now_us,
				"frame_before": before,
				"frame_after": game_match.peer.status().current_frame,
				"state": state,
				"message": message,
			}
		var playing: bool = state == "playing"
		var status: Variant = game_match.peer.status()
		scheduling.record_turn(now_us, game_match.peer.network_status().last_now_us, status.current_frame, status.confirmed_frame, playing)


class ObservedGame:
	extends Simulation
	var saves: Dictionary = { }
	var restores: int = 0
	var first_restore_frame: int = -1
	var report_mesh_load: bool = false
	var is_corrupt: bool = false
	var predicted_frame: int = -1
	var predicted_boundary: String = ""
	var lifetime: int = 0
	var predicted_inputs: Dictionary = { }
	var wide_mesh: bool = false


	func simulate_frame(input_frame: int, frame_inputs: Types.FrameInputs) -> bool:
		var predicted: bool = false
		if input_frame >= 2:
			for player: int in frame_inputs.player_count():
				var sample: Types.InputResult = frame_inputs.read(player)
				if sample.code == Types.Code.OK and sample.status == Queue.Status.PREDICTED:
					predicted = true
					predicted_inputs[str(player)] = maxi(predicted_inputs.get(str(player), -1), input_frame)
		var accepted: bool = super.simulate_frame(input_frame, frame_inputs)
		if accepted and predicted and predicted_frame < 0:
			predicted_frame = input_frame
		return accepted


	func save_state(saved_frame: int, writer: Writer) -> Driver.SaveResult:
		var result: Driver.SaveResult = super.save_state(saved_frame, writer)
		var kept: bool = (
			saved_frame >= 0 and saved_frame < MAX_OBSERVED_FRAMES and (saved_frame < DENSE_SNAPSHOT_FRAMES or (wide_mesh and saved_frame % SPARSE_SNAPSHOT_INTERVAL == 0))
		)
		if result.ok and kept:
			var bytes: String = canonical_bytes().hex_encode()
			saves[saved_frame] = bytes
			if restores == 0 and predicted_frame >= 2 and saved_frame == predicted_frame + 1 and predicted_boundary.is_empty():
				predicted_boundary = bytes
		return result


	func load_state(saved_frame: int, reader: Reader) -> bool:
		var accepted: bool = super.load_state(saved_frame, reader)
		if accepted:
			if restores == 0:
				first_restore_frame = saved_frame
			restores += 1
			if report_mesh_load:
				JavaScriptBridge.eval("window.fortressWideMesh.recordLoad(%d, %d)" % [saved_frame, restores])
			if is_corrupt:
				x[0] = 20 + (x[0] - 20 + 1) % 441
		return accepted


var scene: Node2D
var observed: ObservedGame
var inputs: Array[int] = []
var snapshots: Dictionary = { }
var last_snapshot_ceiling: int = -1
var command_id: int = 0
var old_callbacks: Array[Dictionary] = []
var stale_callbacks: Dictionary = { }
var replay_playback: Dictionary = { }
var replay_observation: Dictionary = { }
var observe_replay_interruption: bool = false
var diagnostic_scene: Node2D
var viewer_scene: Node2D
var game_lifetime: int = 0
var reconnected_client: Node
var reconnect_result: Dictionary = { }
var relay_sample: Dictionary = { }


func _ready() -> void:
	# The eight-seat relay witness shares a host without measuring rendering.
	if bool(JavaScriptBridge.eval("window.fortressDisableRenderLoop || false")):
		RenderingServer.render_loop_enabled = false
	observe_replay_interruption = bool(JavaScriptBridge.eval("Boolean(window.fortressReplayInterruption)"))
	scene = Scene.instantiate()
	scene.controller = ObservedLobby.new()
	scene.controller.turn_mesh = bool(JavaScriptBridge.eval("Boolean(window.fortressTurnMesh)"))
	scene.controller.observe_wide_mesh = scene.controller.turn_mesh or bool(JavaScriptBridge.eval("Boolean(window.fortressWideMesh)"))
	add_child(scene)
	JavaScriptBridge.eval("window.fortressOnlineReady = true")


func _process(_delta: float) -> void:
	# Commands cross the browser bridge as bounded JSON, never as executable snippets.
	var text: String = JavaScriptBridge.eval("JSON.stringify(window.fortressOnlineCommand || {})")
	if text.length() <= MAX_COMMAND_CHARS:
		var value: Variant = JSON.parse_string(text)
		if value is Dictionary and int(value.get("id", 0)) > command_id:
			command_id = int(value.id)
			_command(value)
	var lobby: ObservedLobby = scene.controller as ObservedLobby
	lobby.reset_if_new_room()
	if is_instance_valid(reconnected_client):
		reconnected_client.call("poll")
	if not lobby.has_readied and not lobby.game_match.game is ObservedGame:
		observed = ObservedGame.new(lobby.player_count)
		game_lifetime += 1
		observed.lifetime = game_lifetime
		observed.wide_mesh = lobby.observe_wide_mesh
		observed.is_corrupt = JavaScriptBridge.eval("window.fortressOnlineCorrupt || false")
		observed.report_mesh_load = bool(JavaScriptBridge.eval("Boolean(window.fortressWideMesh?.recordLoad)"))
		lobby.game_match.game = observed
		inputs.clear()
		snapshots.clear()
		last_snapshot_ceiling = -1
	var current: int = lobby.game_match.peer.status().current_frame
	var confirmed: int = lobby.game_match.peer.status().confirmed_frame
	var slot: int = lobby.game_match.local_slot
	var session_id: String = ""
	var observed_ceiling: int = last_snapshot_ceiling
	if lobby.has_readied:
		session_id = lobby.game_match.membership.handshake_message().session_id.hex_encode()
	if lobby.game_match.has_started and observed != null:
		current = lobby.game_match.peer.status().current_frame
		confirmed = lobby.game_match.peer.status().confirmed_frame
		var core: Session = lobby.game_match.peer._core
		snapshots.merge(confirmed_snapshots(core, observed.saves), true)
		var live_ceiling: int = snapshot_ceiling(core)
		if live_ceiling >= 0:
			last_snapshot_ceiling = live_ceiling
		observed_ceiling = last_snapshot_ceiling
	var published_snapshots: Dictionary = snapshots_through(snapshots, observed_ceiling)
	_capture_inputs(lobby)
	var result: Dictionary = {
		"state": lobby.state,
		"message": lobby.message,
		"room": lobby.room_code(),
		"slot": slot,
		"session_id": session_id,
		"uuid": lobby.game_match.membership.local_uuid() if lobby.has_readied else "",
		"room_id": lobby.client.call("get_room_id") if lobby.client != null else "",
		"direct_rejected": lobby.game_match.direct.status().rejected,
		"pending": lobby.game_match.fallback.status().pending_packets,
		"relay_pending": lobby.game_match.relay.status().pending_packets,
		"frame": current,
		"confirmed": confirmed,
		"pending_rollback_frame": lobby.game_match.peer.status().pending_rollback_frame,
		"failure": lobby.game_match.failure,
		"inputs": inputs,
		"snapshots": published_snapshots,
		"snapshot_ceiling": observed_ceiling,
		"terminal_reason": lobby.game_match.peer.status().reason,
		"failure_diagnostic": lobby.game_match.peer.diagnostics() if lobby.state == "failed" else { },
		"failure_clocks": failure_clocks(lobby) if lobby.state == "failed" else [],
		"restores": observed.restores if observed != null else 0,
		"predicted_frame": observed.predicted_frame if observed != null else -1,
		"game_lifetime": observed.lifetime if observed != null else 0,
		"predicted_lifetime": observed.lifetime if observed != null and observed.predicted_frame >= 2 else 0,
		"corrupt": observed.is_corrupt if observed != null else false,
		"all_ready": lobby.all_ready,
		"ready_enabled": not scene.ready_button.disabled,
		"start_enabled": not scene.start_button.disabled,
		"command_id": command_id,
		"replay_enabled": not scene.replay_button.disabled,
		"replay_captured": lobby.game_match.replay_captured,
		"replay_capture_code": lobby.game_match.replay_capture_code,
		"replay_playback": replay_playback,
		"viewer": viewer_report(),
		"diagnostic_viewer": diagnostic_viewer_report(),
		"stale_callbacks": stale_callbacks,
		"resume": lobby.resume,
		"scheduling": lobby.scheduling.summary(),
		"host_now_us": lobby._last_now,
		"epoch_us": lobby._epoch,
	}
	if observe_replay_interruption:
		result["replay_finish_enabled"] = not scene.finish_replay_button.disabled
		result["replay_resume_enabled"] = scene.resume_match_button.visible
		result["replay_finishing"] = lobby.game_match.replay_finishing
		var viewport: Vector2 = scene.get_viewport_rect().size
		var finish_center: Vector2 = scene.finish_replay_button.get_global_rect().get_center() / viewport
		var resume_center: Vector2 = scene.resume_match_button.get_global_rect().get_center() / viewport
		var download_center: Vector2 = scene.replay_button.get_global_rect().get_center() / viewport
		result["replay_finish_center"] = [finish_center.x, finish_center.y]
		result["replay_resume_center"] = [resume_center.x, resume_center.y]
		result["replay_download_center"] = [download_center.x, download_center.y]
		result["replay_status_text"] = scene._status.text
		result["replay_observation"] = replay_observation
	if lobby.relay_room:
		result["relay_route"] = lobby.game_match.adapter.status().route
		result["relay_boundary"] = _relay_boundary(lobby)
		result["reconnect"] = reconnect_result
		result["reconnect_observer_active"] = is_instance_valid(reconnected_client)
		result["relay_sample"] = relay_sample
		result["physics_paused"] = not scene.is_physics_processing()
		result["prediction_save"] = observed.saves.get(observed.predicted_frame + 1, "") if observed != null else ""
	if bool(JavaScriptBridge.eval("Boolean(window.fortressReplans)")):
		var plan: Dictionary = lobby.game_match.adapter.status()
		result["replan"] = { "route": plan.route, "generation": plan.generation, "revision": plan.lifetime_revision }
		result["physics_paused"] = not scene.is_physics_processing()
	if bool(JavaScriptBridge.eval("Boolean(window.fortressMeshPromotion)")):
		var plan: Dictionary = lobby.game_match.adapter.status()
		result["replan"] = { "route": plan.route, "generation": plan.generation, "revision": plan.lifetime_revision }
		result["promotion"] = lobby.promotion
		result["mesh_boundary"] = lobby.promotion_mesh_boundary
		result["predicted_boundary"] = observed.predicted_boundary if observed != null else ""
		result["first_restore_frame"] = observed.first_restore_frame if observed != null else -1
	if lobby.observe_wide_mesh:
		var route: Dictionary = lobby.game_match.fallback.status()
		var plan: Dictionary = lobby.game_match.adapter.status()
		result["mesh_setup"] = lobby.mesh_setup
		result["mesh_observation"] = {
			"route": plan.route,
			"generation": plan.generation,
			"revision": plan.lifetime_revision,
			"relay_peers": route.relay_peers,
			"relay_peers_seen": lobby.mesh_relay_peers.keys(),
			"sampled_queue_peaks": lobby.mesh_queue_samples,
			"predicted_inputs": observed.predicted_inputs if observed != null else { },
		}
	var observed_relay: ObservedRelay = lobby.game_match.relay as ObservedRelay
	if observed_relay != null and not lobby.turn_mesh:
		result["mesh_repair_acceptance"] = observed_relay.repair
	if lobby.turn_mesh:
		result["turn_watch_us"] = lobby.turn_watch_us
		result["turn_disconnect_us"] = lobby.turn_disconnect_us
		result["turn_expiry_clocks"] = lobby.turn_expiry_clocks
		result["turn_queue_bytes"] = lobby.turn_queue_bytes
		result["turn_repair"] = observed_relay.repair if observed_relay != null else { }
		var core: Session = lobby.game_match.peer._core
		result["received_frames"] = core.received_frames() if core != null else PackedInt32Array()
		var frame: int = int(JavaScriptBridge.eval("window.fortressTurnMesh.repair?.frame ?? -2"))
		result["repair_boundary"] = observed.saves.get(frame + 1, "") if observed != null else ""
	JavaScriptBridge.eval("window.fortressOnline = " + JSON.stringify(result))


func _capture_inputs(lobby: ObservedLobby) -> void:
	var slot: int = lobby.game_match.local_slot
	var core: Session = lobby.game_match.peer._core
	if observed == null or core == null or slot < 0:
		return
	var receipt: int = core.received_frames()[slot]
	var limit: int = MAX_OBSERVED_FRAMES - 1 if lobby.observe_wide_mesh else DENSE_SNAPSHOT_FRAMES - 1
	while inputs.size() <= mini(receipt, limit):
		var actual: Queue.Result = core._queues[slot].retained_confirmed_input(inputs.size())
		if actual.code != Queue.Code.OK:
			break
		inputs.append(actual.bytes[0])


static func snapshot_ceiling(core: Session) -> int:
	if core == null or core._mutation_code() != Session.Code.OK or not core._config.checksums_enabled:
		return -1
	var status: Session.Types.Status = core.status()
	# Completed callbacks have saved every boundary below the current frame.
	var ceiling: int = mini(status.current_frame - 1, status.confirmed_frame - 1)
	if status.pending_rollback_frame != -1:
		ceiling = mini(ceiling, status.pending_rollback_frame)
	return maxi(ceiling, -1)


static func snapshots_through(snapshots: Dictionary, ceiling: int) -> Dictionary:
	if ceiling < 0:
		return { }
	for frame: String in snapshots:
		if int(frame) > ceiling:
			var result: Dictionary = { }
			for kept: String in snapshots:
				if int(kept) <= ceiling:
					result[kept] = snapshots[kept]
			return result
	return snapshots


static func confirmed_snapshots(core: Session, saves: Dictionary) -> Dictionary:
	var result: Dictionary = { }
	var ceiling: int = snapshot_ceiling(core)
	# Callback bytes outlive the nine-slot game ring; receipt alone never proves repair.
	for frame: int in saves:
		if frame >= 0 and frame < MAX_OBSERVED_FRAMES and frame <= ceiling:
			result[str(frame)] = saves[frame]
	return result


func _command(value: Dictionary) -> void:
	match value.get("kind", ""):
		"create", "join":
			var lobby: ObservedLobby = scene.controller
			lobby.relay_room = value.get("relay", false)
			lobby.prepare_finalized_match = value.get("prepare_finalized", false)
			lobby.promotion.clear()
			lobby.promotion_mesh_boundary.clear()
			scene.backend_choice.select(scene.GDSCRIPT_RELAY if value.get("relay", false) else 0)
			scene.room_size.value = value.get("seats", 2)
			scene.endpoint.text = str(value.get("endpoint", ""))
			scene.player_name.text = str(value.get("name", "Player"))
			scene.room_code.text = str(value.get("room", ""))
			var button: Button = scene.create_button if value.kind == "create" else scene.join_button
			if not button.disabled:
				button.pressed.emit()
		"replay":
			if not scene.replay_button.disabled:
				scene.replay_button.pressed.emit()
		"finish_replay":
			if not scene.finish_replay_button.disabled:
				scene.finish_replay_button.pressed.emit()
		"watch_replay":
			viewer_scene = load("res://examples/online/replay.tscn").instantiate()
			scene.hide()
			scene.set_physics_process(false)
			add_child(viewer_scene)
			if bool(JavaScriptBridge.eval("window.fortressDisableRenderLoop || false")):
				RenderingServer.render_loop_enabled = true
		"inspect_diagnostic":
			diagnostic_scene = load("res://examples/online/diagnostic.tscn").instantiate()
			scene.hide()
			scene.set_physics_process(false)
			add_child(diagnostic_scene)
		"diagnostic_control":
			for button: Node in diagnostic_scene.find_children("*", "Button", true, false):
				if button is Button and button.text == value.get("button", "") and not button.disabled:
					button.pressed.emit()
		"viewer_target":
			for field: Node in viewer_scene.find_children("*", "SpinBox", true, false):
				if field is SpinBox:
					field.value = int(value.get("frame", 0))
		"viewer_control":
			for button: Node in viewer_scene.find_children("*", "Button", true, false):
				if button is Button and button.text == value.get("button", "") and not button.disabled:
					button.pressed.emit()
		"sample_replay":
			if observe_replay_interruption:
				var game_match: Lobby.Match = (scene.controller as Lobby).game_match
				var recording: Replay = game_match.peer.replay()
				replay_observation.clear()
				if recording != null:
					replay_observation = {
						"bytes": recording.to_bytes().hex_encode(),
						"frames": recording.frame_count(),
						"terminal_checksum": recording.checksum(recording.frame_count()).hex_encode(),
					}
		"validate_replay":
			replay_playback = _play_replay(str(value.get("hex", "")))
		"diagnostics":
			if not scene.diagnostics_button.disabled:
				scene.diagnostics_button.pressed.emit()
		"ready":
			if not scene.ready_button.disabled:
				scene.trace_checkbox.button_pressed = value.get("capture_trace", false) == true
				scene.replay_checkbox.button_pressed = value.get("record_replay", false) == true
				scene.ready_button.pressed.emit()
		"start":
			if not scene.start_button.disabled:
				scene.start_button.pressed.emit()
		"seed_ready":
			_seed_operation("set_ready")
		"seed_start":
			_seed_operation("start_game")
		"watch_finalized_roster":
			(scene.controller as ObservedLobby).watch_finalized_roster()
		"promote_to_mesh":
			var lobby: ObservedLobby = scene.controller as ObservedLobby
			lobby.promotion = { "code": ERR_UNAVAILABLE }
			if lobby.is_connected("mesh_promotion_result", lobby._record_promotion):
				lobby.disconnect("mesh_promotion_result", lobby._record_promotion)
			lobby.mesh_promotion_result.connect(lobby._record_promotion, CONNECT_ONE_SHOT)
			var button: Button = scene.get("promote_button") as Button
			if button != null and not button.disabled:
				button.pressed.emit()
		"capture_callbacks":
			var lobby: Lobby = scene.controller as Lobby
			old_callbacks.clear()
			for signal_name: String in ["protocol_info", "room_joined", "lobby_state_changed", "protocol_error"]:
				for connection: Dictionary in lobby.client.get_signal_connection_list(signal_name):
					if connection.callable.get_object() != lobby._callbacks:
						continue
					old_callbacks.append({ "kind": signal_name, "callable": connection.callable, "receiver": connection.callable.get_object(), "info": lobby._info })
		"old_callbacks":
			var lobby: Lobby = scene.controller as Lobby
			var before: Dictionary = callback_boundary(lobby)
			var calls: int = 0
			var kinds: PackedStringArray = PackedStringArray()
			for callback: Dictionary in old_callbacks:
				if callback.callable.is_valid():
					match callback.kind:
						"protocol_info":
							callback.callable.call(callback.info)
						"room_joined":
							callback.callable.call(null)
						"lobby_state_changed":
							callback.callable.call(0, PackedStringArray(), false)
						"protocol_error":
							callback.callable.call("delayed old-room error")
					calls += 1
					kinds.append(callback.kind)
			stale_callbacks = { "calls": calls, "kinds": kinds, "before": before, "after": callback_boundary(lobby) }
		"leave":
			if not scene.leave_button.disabled:
				scene.leave_button.pressed.emit()
		"pause_lobby":
			scene.set_physics_process(false)
		"resume_lobby":
			scene.set_physics_process(true)
		"reconnect_seat":
			_reconnect_seat(scene.controller as ObservedLobby)
		"close_reconnect":
			if is_instance_valid(reconnected_client):
				reconnected_client.call("close", 1000, "Reconnect observation finished")
		"poll_relay_sample":
			var lobby: ObservedLobby = scene.controller as ObservedLobby
			# Drain ordinary traffic already delivered before this synchronous sample.
			lobby.client.call("poll")
			var before: Dictionary = _relay_boundary(lobby)
			var carrier: String = str(JavaScriptBridge.eval("window.fortressRelayReconnect.injectStale()"))
			lobby.client.call("poll")
			relay_sample = { "before": before, "after": _relay_boundary(lobby), "carrier": carrier }


func _seed_operation(method: StringName) -> void:
	var lobby: ObservedLobby = scene.controller
	var code: Error = lobby.client.call(method)
	if code != OK:
		push_error("Finalized-room fixture could not call %s (%d)." % [method, code])


func _reconnect_seat(lobby: ObservedLobby) -> void:
	var info: RefCounted = lobby.reconnect_info
	lobby.reconnect_info = null
	if info == null or lobby.state != "failed":
		reconnect_result = { "error": ERR_UNAVAILABLE }
		return
	reconnected_client = lobby.client.get_script().new()
	add_child(reconnected_client)
	reconnected_client.set("transport", SocketTransport.create(false))
	reconnected_client.connect("reconnected", _on_reconnected)
	reconnected_client.connect("reconnection_failed", _on_reconnect_failed)
	reconnected_client.connect("disconnected", _release_reconnected_client)
	var code: Error = reconnected_client.call("configure", lobby._config)
	if code == OK:
		code = reconnected_client.call("reconnect", info.get("player_id"), info.get("room_id"), info.get("reconnection_token"))
	if code != OK:
		reconnect_result = { "error": code }


func _on_reconnected(info: RefCounted, _events: Array) -> void:
	var uuid: String = info.get("player_id")
	var epoch: int = -1
	for player: RefCounted in info.get("current_players"):
		if player.get("id") == uuid:
			var raw: Dictionary = player.get("raw")
			epoch = int(raw.get("epoch", -1))
			break
	reconnect_result = { "room_id": info.get("room_id"), "uuid": uuid, "epoch": epoch }


func _on_reconnect_failed(_reason: String, code: int) -> void:
	reconnect_result = { "error": code }


func _release_reconnected_client(_code: int, _reason: String) -> void:
	reconnected_client.queue_free()
	reconnected_client = null


func _relay_boundary(lobby: ObservedLobby) -> Dictionary:
	var game: RefCounted = lobby.game_match
	var relay_status: Dictionary = game.relay.status()
	var status: Types.Status = game.peer.status()
	return {
		"frame": status.current_frame,
		"confirmed": status.confirmed_frame,
		"canonical": game.game.canonical_bytes().hex_encode(),
		"pending_packets": relay_status.pending_packets,
		"pending_bytes": relay_status.pending_bytes,
		"received_packets": relay_status.received_packets,
		"received_bytes": relay_status.received_bytes,
		"rejected": relay_status.rejected,
		"last_receive_code": relay_status.last_receive_code,
		"caller_pending": game._pending.size(),
		"coordinator_pending": game.fallback.status().pending_packets,
	}


func callback_boundary(lobby: Lobby) -> Dictionary:
	return {
		"state": lobby.state,
		"message": lobby.message,
		"all_ready": lobby.all_ready,
		"has_readied": lobby.has_readied,
		"session_id": lobby.game_match.membership.handshake_message().session_id.hex_encode(),
		"room_id": lobby.client.call("get_room_id"),
		"frame": lobby.game_match.peer.status().current_frame,
		"canonical": lobby.game_match.game.canonical_bytes().hex_encode(),
		"failure": lobby.game_match.failure,
		"info_id": str(lobby._info.get_instance_id()) if lobby._info != null else "",
	}


func _play_replay(hex: String) -> Dictionary:
	var recording: Replay = Replay.new()
	var decoded: int = recording.decode(hex.hex_decode(), 16384)
	if decoded != Replay.DecodeCode.OK or recording.frame_count() > 256:
		return { "decode_code": decoded }
	var game: Simulation = Simulation.new()
	var player: ReplayPlayer = ReplayPlayer.new()
	var code: int = player.configure(recording, game, Simulation.SNAPSHOT_BYTES)
	while code == Session.Code.OK:
		code = player.step()
	return { "decode_code": decoded, "code": code, "frames": player.current_frame(), "failure_frame": player.failure_frame(), "canonical": game.canonical_bytes().hex_encode() }


func viewer_report() -> Dictionary:
	if viewer_scene == null:
		return { }
	var viewer: RefCounted = viewer_scene.viewer
	var result: Dictionary = {
		"frame": viewer.current_frame(),
		"frames": viewer.frame_count(),
		"playing": viewer.is_playing,
		"message": viewer.message,
		"state": viewer.game.canonical_bytes().hex_encode(),
	}
	if viewer.player_count() > 2:
		var bounds: Rect2 = viewer_scene._game_rect()
		var viewport_size: Vector2 = viewer_scene.get_viewport_rect().size
		var encoded: Array[Array] = []
		for slot: int in viewer.player_count():
			# Sample above the player number, inside each colored circle.
			var point: Vector2 = bounds.position + Vector2(viewer.game.x[slot], viewer.game.y[slot] - 8) * (bounds.size.x / 480.0)
			encoded.append([point.x / viewport_size.x, point.y / viewport_size.y])
		result["draw_positions"] = encoded
	return result


func failure_clocks(lobby: Lobby) -> Array[Dictionary]:
	var clocks: Array[Dictionary] = []
	for endpoint: Dictionary in lobby.game_match.peer.network_status().peers.values():
		clocks.append({ "now_us": endpoint.get("now_us", -1), "last_recv_us": endpoint.get("last_recv_us", -1), "last_send_us": endpoint.get("last_send_us", -1) })
	return clocks


func diagnostic_viewer_report() -> Dictionary:
	if diagnostic_scene == null:
		return { }
	return { "status": diagnostic_scene.viewer.status(), "state": diagnostic_scene.viewer.game.canonical_bytes().hex_encode(), "message": diagnostic_scene.viewer.message }
