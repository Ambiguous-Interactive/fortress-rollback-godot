class_name FortressOnlineLobby
extends RefCounted

## Server decision for the latest mesh promotion request: SessionPromoted or OperationFailed.
signal mesh_promotion_result(result: RefCounted)

const Callbacks = preload("res://examples/online/callbacks.gd")
const Match = preload("res://examples/online/match.gd")
const Simulation = preload("res://examples/offline/simulation.gd")
const Multiplayer = preload("res://addons/fortress_rollback/transport/signalfish_webrtc_multiplayer_peer.gd")
const SocketTransport = preload("res://addons/fortress_rollback/transport/signalfish_websocket_transport.gd")
const SDK_PATH: String = "res://addons/signal_fish/signal_fish_client.gd"
const SDK_ERROR_CODES_PATH: String = "res://addons/signal_fish/protocol/sf_error_codes.gd"
const ROOM_OPERATION_IDS_CAPABILITY: String = "room_operation_ids"
const CONFIG_PATH: String = "res://addons/signal_fish/signal_fish_config.gd"
const MESH_PATH: String = "res://addons/signal_fish/webrtc/sf_webrtc_mesh.gd"
const JOIN_TIMEOUT_US: int = 30_000_000
const START_TIMEOUT_US: int = 30_000_000
const MESH_START_GRACE_US: int = 3_000_000
## SDK replacement-attempt budget for three- and four-seat meshes.
const WIDE_MESH_PAIR_RECOVERY_MS: int = 8000
## Rooms above four seats confirm the relay correction one frame per 0.5-1.5 s
## on the hosted x64 eight-page room, so a 24-frame correction window can hold
## replacement signaling longer than three eight-second attempts. The larger
## budget keeps an attempt in flight for the measured hold; relay continues play.
const LARGE_MESH_PAIR_RECOVERY_MS: int = 30000
const MESH_LEAVE_WAIT_US: int = 2_000_000
# Keep an additional second for signaling delivery after the initiator's full wait.
const MESH_SURVIVOR_WAIT_US: int = MESH_LEAVE_WAIT_US + 1_000_000
const MESH_DEPARTURE_SIGNAL: String = "fortress_mesh_departure_v1"
const STARTUP_INSTALL_SDK: String = "Install the optional SignalFish SDK, then create or join a room."
const STARTUP_SETUP: String = "Enter the SignalFish endpoint and a player name, then create or join a room."


## Replacement-attempt budget in milliseconds for rooms that enable SDK pair
## recovery. Two-seat rooms keep the SDK default; three and four seats use the
## wide-room attempt; larger rooms use the measured large-room attempt.
static func pair_recovery_timeout_ms(players: int) -> int:
	if players > 4:
		return LARGE_MESH_PAIR_RECOVERY_MS
	if players > 2:
		return WIDE_MESH_PAIR_RECOVERY_MS
	return 0


var game_match: Match = Match.new()
var client: Node
var mesh: Node
var state: String = "offline"
var message: String = ""
var all_ready: bool = false
var is_creator: bool = false
var has_readied: bool = false
var player_count: int = 2
var backend: String = "legacy"
var _native_name: String = ""
var _requested_route: String = "mesh"
var _config: RefCounted
var _info: RefCounted
var _sdk: Script
var _sdk_error_codes: Script
var _name: String = ""
var _room: String = ""
var _joined: bool = false
var _closing: bool = false
var _cleanup_pending: bool = false
var _deadline: int = -1
var _mesh_start_after: int = -1
var _epoch: int = 0
var _last_now: int = -1
var _connection_revision: int = 0
var _is_servicing: bool = false
var _callbacks: Callbacks
var _departure_generation: String = ""
var _departure_started_us: int = -1
var _leave_pending: PackedStringArray = []
var _quiesced_for: PackedStringArray = []
var _sending_departure_signal: bool = false
var _promotion_pending: bool = false


func _init() -> void:
	message = startup_message(missing_sdk_files())


## Guidance for the room setup screen; zero missing files means the pinned SDK is installed.
static func startup_message(missing_files: int) -> String:
	return STARTUP_SETUP if missing_files == 0 else STARTUP_INSTALL_SDK


static func missing_count(available: Array[bool]) -> int:
	var missing: int = 0
	for present: bool in available:
		if not present:
			missing += 1
	return missing


static func missing_sdk_files() -> int:
	return missing_count([ResourceLoader.exists(SDK_PATH), ResourceLoader.exists(CONFIG_PATH), ResourceLoader.exists(MESH_PATH)])


func connect_room(endpoint: String, player_name: String, room: String, now_us: int, slots: int = 2) -> Error:
	return _connect_selected(endpoint, player_name, room, now_us, "legacy", slots, "mesh")


func connect_relay_room(endpoint: String, player_name: String, room: String, now_us: int, slots: int) -> Error:
	return _connect_selected(endpoint, player_name, room, now_us, "legacy", slots, "relay")


func connect_native_room(endpoint: String, player_name: String, room: String, now_us: int, slots: int, route: String) -> Error:
	return _connect_selected(endpoint, player_name, room, now_us, "native", slots, route)


func _connect_selected(endpoint: String, player_name: String, room: String, now_us: int, backend_choice: String, slots: int, route: String) -> Error:
	if _is_busy():
		return ERR_BUSY
	_is_servicing = true
	var code: Error = _connect_room(endpoint, player_name, room, now_us, backend_choice, slots, route)
	_is_servicing = false
	return code


func _connect_room(endpoint: String, player_name: String, room: String, now_us: int, backend_choice: String, slots: int, route: String) -> Error:
	if client != null:
		return ERR_ALREADY_IN_USE
	if now_us < 0 or not (endpoint.begins_with("ws://") or endpoint.begins_with("wss://")) or player_name.strip_edges().is_empty():
		message = "Enter a ws:// or wss:// endpoint and a player name."
		return ERR_INVALID_PARAMETER
	if slots < 2 or slots > 8 or route not in ["mesh", "relay"]:
		message = "Choose a supported backend, room size and transport."
		return ERR_INVALID_PARAMETER
	var native_profile: String = ""
	if backend_choice == "native":
		native_profile = Match.Driver.Native.installed_profile()
		if native_profile.is_empty():
			message = "Install a supported native addon to use upstream Fortress Rollback."
			return ERR_UNAVAILABLE
	for path: String in [SDK_PATH, CONFIG_PATH, MESH_PATH]:
		if not ResourceLoader.exists(path):
			message = "SignalFish SDK is missing. See docs/online-example.md for installation."
			return ERR_UNAVAILABLE
	var socket_transport: RefCounted
	if backend_choice == "native" or route == "relay" or slots > 2 or OS.has_feature("web"):
		if not SocketTransport.is_available():
			message = "The SignalFish SDK is missing its WebSocket transport."
			return ERR_UNAVAILABLE
		socket_transport = SocketTransport.create(backend_choice == "native")
		if socket_transport == null:
			message = "The SignalFish SDK could not configure the WebSocket transport."
			return ERR_UNAVAILABLE
	_sdk = load(SDK_PATH)
	if backend_choice == "native" and route == "mesh" and ResourceLoader.exists(SDK_ERROR_CODES_PATH):
		_sdk_error_codes = load(SDK_ERROR_CODES_PATH)
	var config_script: Script = load(CONFIG_PATH)
	var mesh_script: Script = load(MESH_PATH)
	client = _sdk.new()
	if socket_transport != null:
		client.set("transport", socket_transport)
	mesh = mesh_script.new()
	if route == "mesh" and "pair_recovery_enabled" in mesh:
		mesh.set("pair_recovery_enabled", true)
		var recovery_ms: int = pair_recovery_timeout_ms(slots)
		if backend_choice == "legacy" and recovery_ms > 0 and "pair_recovery_timeout_msec" in mesh:
			mesh.set("pair_recovery_timeout_msec", recovery_ms)
	_config = config_script.new()
	_config.set("app_id", "fortress-live-webrtc")
	_config.set("endpoint_url", endpoint)
	_config.set("protocol_version", 3)
	_config.set("supported_transports", PackedStringArray(["relay", "webrtc"]))
	_config.set("supported_topologies", PackedStringArray(["relay", "mesh"]))
	if route == "relay":
		_config.set("supported_transports", PackedStringArray(["relay"]))
		_config.set("supported_topologies", PackedStringArray(["relay"]))
	if "requested_capabilities" in _config:
		var capabilities: PackedStringArray = _config.get("requested_capabilities")
		if (
			(route == "relay" or backend_choice == "legacy") and client.has_method("has_addressed_binary_game_data") \
					and client.has_method("send_game_data_binary_to")
			and not capabilities.has(Match.Relay.ADDRESSED_BINARY_GAME_DATA_CAPABILITY)
		):
			capabilities.append(Match.Relay.ADDRESSED_BINARY_GAME_DATA_CAPABILITY)
		if backend_choice == "legacy" and route == "mesh" and client.has_method("promote_to_mesh") and not capabilities.has(ROOM_OPERATION_IDS_CAPABILITY):
			capabilities.append(ROOM_OPERATION_IDS_CAPABILITY)
		_config.set("requested_capabilities", capabilities)
	_config.set("game_data_format", "message_pack")
	_config.set("decode_msgpack_payloads", false)
	_config.set("auto_poll", false)
	if backend_choice == "native" or route == "relay" or slots > 2:
		# Budget for room-wide copies when a room uses the broadcast path.
		_config.set("max_inbound_packets_per_poll", 256)
	mesh.set("multiplayer_peer_factory", Multiplayer.create)
	var connection_script: Script = load("res://addons/fortress_rollback/transport/signalfish_webrtc_connection.gd")
	mesh.set("peer_connection_factory", Callable(connection_script, "create"))
	client.call("set_auto_reconnect", false)
	_name = player_name.strip_edges()
	_room = room.strip_edges()
	is_creator = _room.is_empty()
	game_match = Match.new()
	backend = backend_choice
	player_count = slots
	_requested_route = route
	_native_name = ""
	if backend == "native":
		_native_name = "%s-%d-%s" % [native_profile, slots, route]
		game_match.game = Simulation.new(slots, Match.Driver.Native.INPUT_BYTES)
	elif slots != 2:
		game_match.game = Simulation.new(slots)
	_cleanup_pending = false
	all_ready = false
	has_readied = false
	_joined = false
	_info = null
	_epoch = now_us
	_last_now = now_us
	_deadline = now_us + JOIN_TIMEOUT_US
	_mesh_start_after = -1
	_connect_callbacks()
	var revision: int = _connection_revision
	state = "connecting"
	message = "Connecting to SignalFish…"
	var configured: Error = client.call("configure", _config)
	if revision != _connection_revision:
		return ERR_UNAVAILABLE
	if configured != OK:
		_fail("SDK configuration failed (%d)." % configured)
		return configured
	if state == "failed":
		return ERR_UNAVAILABLE
	var connected: Error = client.call("connect_to_server")
	if revision != _connection_revision:
		return ERR_UNAVAILABLE
	if connected != OK:
		_fail("Connection failed (%d)." % connected)
		return connected
	if state == "failed":
		return ERR_UNAVAILABLE
	return OK


func room_code() -> String:
	return client.call("get_room_code") if client != null else ""


func _room_game_name() -> String:
	if backend == "native":
		return _native_name
	if _requested_route == "mesh" and player_count == 2:
		return "fortress-online-integer"
	return "fortress-online-integer-%d-%s" % [player_count, _requested_route]


func ready() -> Error:
	if _is_busy():
		return ERR_BUSY
	_is_servicing = true
	var code: Error = _ready()
	_is_servicing = false
	return code


func _ready() -> Error:
	if state != "lobby" or has_readied:
		return ERR_UNAVAILABLE
	var revision: int = _connection_revision
	var players: Array = client.call("get_players")
	if revision != _connection_revision or players.size() != player_count:
		return ERR_UNAVAILABLE
	var roster: PackedStringArray = PackedStringArray()
	for player: RefCounted in players:
		roster.append(player.get("id"))
	# Host entropy belongs to the transport lifetime, never to simulation state.
	var incarnation: PackedByteArray = Crypto.new().generate_random_bytes(8)
	game_match.follow_transport_plans = _requested_route == "mesh"
	var frozen: Error = (
		game_match.freeze(client, mesh, roster, incarnation) if _native_name.is_empty() else (game_match.freeze_native(client, mesh, roster, incarnation, _native_name))
	)
	if revision != _connection_revision:
		return ERR_UNAVAILABLE
	if frozen != OK:
		_fail("Could not freeze the room (%d)." % frozen)
		return frozen
	if state == "failed":
		return ERR_UNAVAILABLE
	var code: Error = client.call("set_ready")
	if revision != _connection_revision:
		return ERR_UNAVAILABLE
	if code != OK:
		_fail("Ready failed (%d)." % code)
		return code
	if state == "failed":
		return ERR_UNAVAILABLE
	has_readied = true
	message = "Ready. The room creator can start when all players are ready."
	return OK


func start() -> Error:
	if _is_busy():
		return ERR_BUSY
	_is_servicing = true
	var code: Error = _start()
	_is_servicing = false
	return code


## True while this lobby's creator can ask the server to replace a relay plan with a mesh plan.
## The request is offered only for a GDScript WebRTC room playing on a negotiated relay plan.
func can_promote_to_mesh() -> bool:
	if _is_busy() or _promotion_pending:
		return false
	if state != "playing" or not is_creator or backend != "legacy" or _requested_route != "mesh" or client == null:
		return false
	if not client.has_method("promote_to_mesh") or not client.has_signal("mesh_promotion_result"):
		return false
	if not game_match.adapter.follows_transport_plans() or not _promotion_negotiated():
		return false
	return game_match.adapter.status().route == "relay"


func _promotion_negotiated() -> bool:
	if _info == null:
		return false
	var version: Variant = _info.get("protocol_version")
	var capabilities: Variant = _info.get("capabilities")
	return version is int and version >= 3 and capabilities is PackedStringArray and "room_operation_ids" in capabilities


## Requests a server-issued mesh plan for the current relay match.
## OK means the request was sent; mesh_promotion_result emits the server's decision.
## The existing adapter applies an accepted plan.
func promote_to_mesh() -> Error:
	if _is_busy() or _promotion_pending:
		return ERR_BUSY
	if not can_promote_to_mesh():
		return ERR_UNAVAILABLE
	_promotion_pending = true
	_is_servicing = true
	var revision: int = _connection_revision
	var code: Error = client.call("promote_to_mesh")
	_is_servicing = false
	if revision != _connection_revision or state != "playing":
		_promotion_pending = false
		return ERR_UNAVAILABLE
	if code != OK:
		_promotion_pending = false
	return code


func _start() -> Error:
	if not is_creator or not has_readied or not all_ready or state != "lobby":
		return ERR_UNAVAILABLE
	var revision: int = _connection_revision
	state = "starting"
	_deadline = _last_now + START_TIMEOUT_US
	var code: Error = client.call("start_game")
	if revision != _connection_revision:
		return ERR_UNAVAILABLE
	if code != OK:
		_fail("Start failed (%d)." % code)
	elif state == "failed":
		return ERR_UNAVAILABLE
	return code


## Monotonic host time services networking; gameplay advances only whole fixed ticks.
func tick(now_us: int, buttons: int) -> void:
	if _is_busy():
		return
	_is_servicing = true
	_tick(now_us, buttons)
	_is_servicing = false


func _tick(now_us: int, buttons: int) -> void:
	if client == null:
		return
	if state == "failed":
		# Service WebSocket control traffic and let any close handshake finish.
		_finish_cleanup()
		client.call("poll")
		return
	if now_us < _last_now:
		_fail("Host clock moved backwards.")
		return
	if state == "playing" and game_match._local_input_code(buttons) == Match.Types.Code.INPUT_ALREADY_SUBMITTED:
		return
	_last_now = now_us
	if state in ["leaving", "quiesced"]:
		if state == "leaving" and now_us - _departure_started_us >= MESH_LEAVE_WAIT_US:
			disconnect_room()
			return
		client.call("poll")
		if state == "leaving" and _leave_pending.is_empty():
			disconnect_room()
		elif state == "quiesced" and now_us - _departure_started_us >= MESH_SURVIVOR_WAIT_US:
			_fail("SignalFish did not confirm the player's departure.")
		return
	if state == "playing" and not game_match.poll_protocol_time(now_us - _epoch):
		_fail(game_match.failure)
		_finish_cleanup()
		return
	if now_us >= _deadline:
		match state:
			"connecting", "joining":
				_fail("Connection or room join timed out.")
				return
			"starting":
				_fail("Transport connection timed out. Check your endpoint and ICE configuration.")
				return
	var revision: int = _connection_revision
	_poll_client()
	if revision != _connection_revision or state in ["failed", "quiesced"]:
		return
	mesh.call("poll")
	if revision != _connection_revision or state == "failed":
		return
	var authenticated: bool = false
	if state == "connecting":
		authenticated = client.call("is_authenticated")
		if revision != _connection_revision:
			return
	if state == "connecting" and authenticated and _info != null:
		var params: RefCounted = _sdk.JoinRoomParams.new()
		params.set("game_name", _room_game_name())
		params.set("player_name", _name)
		params.set("room_code", _room)
		params.set("max_players", player_count)
		params.set("supports_authority", false)
		state = "joining"
		var code: Error = client.call("join_room", params)
		if revision != _connection_revision:
			return
		if code != OK:
			_fail("Room join failed (%d)." % code)
		if state == "failed":
			return
	if has_readied:
		var route: String = game_match.adapter.status().route
		if revision != _connection_revision:
			return
		if route in ["blocked", "restart_required"]:
			_fail("Room membership or transport lifetime changed.")
		elif not game_match.has_started and route in ["mesh", "relay", "relay_required"]:
			_maybe_start_transport(route, now_us, revision)
		if revision != _connection_revision:
			return
	if state == "playing":
		game_match.tick(now_us - _epoch, buttons)
		if not game_match.failure.is_empty():
			_fail(game_match.failure)
		_finish_cleanup()


func _poll_client() -> int:
	var transport: RefCounted = client.get("transport") if state == "playing" else null
	if transport == null or not "can_receive_packet" in transport:
		client.call("poll")
		return -1
	var budget: int = transport.get("max_packets_per_poll")
	var previous_guard: Callable = transport.get("can_receive_packet")
	transport.set("can_receive_packet", game_match.relay.can_receive_packet)
	client.call("poll")
	transport.set("can_receive_packet", previous_guard)
	return budget


func _maybe_start_transport(route: String, now_us: int, revision: int) -> void:
	var relay_fallback: bool = _requested_route == "relay" and route == "relay_required"
	if (backend == "native" or _requested_route == "relay") and route != _requested_route and not relay_fallback:
		_fail("The server did not select the room's requested transport.")
		return
	if state == "lobby":
		state = "starting"
		_deadline = now_us + START_TIMEOUT_US
	if route == "mesh":
		# Give direct links time to connect after the accepted mesh plan arrives.
		if _mesh_start_after < 0:
			_mesh_start_after = now_us + MESH_START_GRACE_US
		if not _mesh_can_start(revision, now_us >= _mesh_start_after):
			return
	var started: Error = game_match.start_transport(client, mesh, _config, _info, now_us - _epoch)
	if revision != _connection_revision:
		return
	if started != OK:
		_fail("Transport setup failed (%d)." % started)
	elif state != "failed":
		state = "playing"
		message = "Move with WASD or arrow keys. Leave to start a fresh room."


func _mesh_can_start(revision: int, allow_missing_links: bool) -> bool:
	var transport: Object = mesh.call("get_multiplayer_peer")
	if revision != _connection_revision or state == "failed":
		return false
	if transport == null:
		# A failed SDK connection can leave the mesh without a multiplayer peer.
		# The GDScript coordinator can synchronize over relay while direct is absent.
		return allow_missing_links and backend == "legacy"
	transport.call("poll")
	if revision != _connection_revision or state == "failed":
		return false
	if allow_missing_links:
		return true
	var peers: Dictionary = transport.call("get_peers")
	if revision != _connection_revision or peers.size() != player_count - 1:
		return false
	for peer: Dictionary in peers.values():
		if not peer.get("connected", false):
			return false
	return true


## Intentional native mesh Leave keeps the SDK mesh alive until peers stop sending.
func leave(now_us: int) -> void:
	if _is_busy() or state == "leaving":
		return
	var generation: String = _mesh_departure_generation()
	if generation.is_empty():
		disconnect_room()
		return
	var already_quiesced: bool = state == "quiesced"
	state = "leaving"
	message = "Leaving the room…"
	_departure_generation = generation
	_departure_started_us = maxi(now_us, _last_now)
	_leave_pending = game_match.membership.roster()
	_leave_pending.remove_at(_leave_pending.find(game_match.membership.local_uuid()))
	if not already_quiesced:
		game_match.detach(true)
	for player: String in _leave_pending.duplicate():
		_send_departure_signal(player, "prepare")
		if state != "leaving":
			return


func _mesh_departure_generation() -> String:
	if state in ["leaving", "quiesced"]:
		return _departure_generation
	if backend == "native" and client != null and state in ["lobby", "starting", "playing"] and client.has_method("send_signal"):
		var plan: Dictionary = game_match.adapter.status()
		if plan.route == "mesh":
			return plan.generation
	return ""


func _on_mesh_departure_signal(player: String, generation: String, payload: Variant) -> void:
	if not payload is Dictionary or payload.size() != 1 or not payload.get(MESH_DEPARTURE_SIGNAL) is String:
		return
	if generation.is_empty() or generation != _mesh_departure_generation() or player == game_match.membership.local_uuid() \
			or game_match.membership.slot(player) < 0:
		return
	match payload[MESH_DEPARTURE_SIGNAL]:
		"prepare":
			if _quiesced_for.has(player):
				return
			if state != "leaving" and state != "quiesced":
				state = "quiesced"
				message = "A player is leaving. Gameplay has stopped."
				_departure_generation = generation
				_departure_started_us = _last_now
				game_match.detach(true)
			_quiesced_for.append(player)
			_send_departure_signal(player, "quiesced")
		"quiesced":
			if state == "leaving":
				var pending: int = _leave_pending.find(player)
				if pending >= 0:
					_leave_pending.remove_at(pending)


func _send_departure_signal(player: String, kind: String) -> void:
	# An SDK refusal leaves that peer unacknowledged until the explicit Leave deadline.
	_sending_departure_signal = true
	client.call("send_signal", player, _departure_generation, { MESH_DEPARTURE_SIGNAL: kind })
	_sending_departure_signal = false


func disconnect_room() -> void:
	if _closing:
		return
	var defer_release: bool = _is_servicing or game_match._is_busy()
	_connection_revision += 1
	_closing = true
	var previous_mesh: Node = mesh
	var previous_client: Node = client
	mesh = null
	client = null
	_config = null
	_info = null
	_sdk_error_codes = null
	state = "offline"
	message = "Left the room. Create a new room and share its new code to restart."
	has_readied = false
	all_ready = false
	game_match.detach()
	_promotion_pending = false
	_departure_generation = ""
	_departure_started_us = -1
	_leave_pending.clear()
	_quiesced_for.clear()
	_cleanup_pending = false
	_release_node(previous_mesh, defer_release)
	if previous_client != null:
		previous_client.call("close", 1000, "Leaving example room")
		_release_node(previous_client, defer_release)
	_closing = false


func _release_node(node: Node, defer_release: bool) -> void:
	if not is_instance_valid(node):
		return
	if defer_release:
		node.queue_free()
	else:
		node.free()


func _connect_callbacks() -> void:
	_connection_revision += 1
	_callbacks = Callbacks.new(self, _connection_revision)
	if backend == "native":
		game_match.adapter.retain_mesh_on_player_departure = true
		game_match.adapter.mesh_departed.connect(_callbacks.on_mesh_departure)
		if client.has_signal("signal_received"):
			client.connect("signal_received", _callbacks.on_mesh_departure_signal)
	client.connect("protocol_info", _callbacks.on_info)
	client.connect("room_joined", _callbacks.on_room)
	client.connect("lobby_state_changed", _callbacks.on_lobby)
	client.connect("protocol_error", _callbacks.on_protocol_error)
	client.connect("server_error", _callbacks.on_server_error)
	if client.has_signal("mesh_promotion_result"):
		client.connect("mesh_promotion_result", _callbacks.on_mesh_promotion_result)
	for signal_name: String in ["connection_failed", "authentication_error", "room_join_failed", "reconnection_failed", "disconnected", "going_away", "room_left", "reconnected"]:
		client.connect(signal_name, _callbacks.on_failure)


func _on_info(info: RefCounted) -> void:
	if state != "failed" and not _closing:
		_info = info


func _on_room(info_value: RefCounted) -> void:
	if state == "failed" or _closing:
		return
	if _joined:
		_fail("Room baseline changed.")
		return
	if (backend == "native" or _requested_route == "relay") and (info_value == null or info_value.get("game_name") != _room_game_name()):
		_fail("This room uses a different backend, input schema, player count or transport.")
		return
	_joined = true
	state = "lobby"
	message = "Share the room code. Each player presses Ready, then the creator presses Start."


func _on_lobby(_value: int, _players: PackedStringArray, ready_value: bool) -> void:
	if state != "failed" and not _closing:
		all_ready = ready_value


# Variant arguments accommodate the optional SDK signals' different public payloads.
func _on_failure(_first: Variant = null, _second: Variant = null, _third: Variant = null) -> void:
	if not _closing:
		_fail("SignalFish connection or room operation failed.")


func _on_protocol_error(reason: String) -> void:
	if not _closing and not _sending_departure_signal:
		_fail("SignalFish: " + reason.left(256))


func _on_server_error(code: int) -> void:
	# A refused ACK cannot close a quiesced survivor before the original PlayerLeft.
	if state == "quiesced" and _sdk_error_codes != null:
		var token: String = _sdk_error_codes.call("to_wire_string", code)
		if token in ["SIGNAL_RATE_LIMITED", "SIGNAL_TARGET_NOT_FOUND"]:
			return
	_on_failure()


func _on_mesh_departure() -> void:
	_fail("Room membership or transport lifetime changed.")


func _on_mesh_promotion_result(result: Variant) -> void:
	if _closing or state != "playing" or not _promotion_pending or not result is RefCounted or not _valid_promotion_result(result):
		return
	_promotion_pending = false
	mesh_promotion_result.emit(result)


func _valid_promotion_result(result: RefCounted) -> bool:
	var kind: Variant = result.get("result_type")
	var data: Variant = result.get("data")
	if not kind is String or not data is Dictionary:
		return false
	if kind == "SessionPromoted":
		var generation: Variant = data.get("generation")
		return generation is String and not generation.is_empty()
	if kind == "OperationFailed":
		return data.get("reason") is String
	return false


func _fail(reason: String) -> void:
	if state in ["failed", "leaving"]:
		return
	_promotion_pending = false
	var keep_mesh: bool = game_match.adapter.has_retained_mesh()
	state = "failed"
	message = reason + " Leave, then create or join a fresh room."
	_cleanup_pending = true
	game_match.detach_for_protocol_failure(keep_mesh)
	if client == null:
		return
	if keep_mesh:
		# The current departure reaches the SDK mesh. Mute later callbacks while polling the socket.
		client.set_block_signals(true)
	else:
		client.call("close", 1000, "Online example failed")


func _finish_cleanup() -> void:
	if _cleanup_pending:
		# Busy adapters fence callbacks immediately and release owned queues after unwind.
		game_match.detach(game_match.adapter.has_retained_mesh())
		_cleanup_pending = false


func _is_busy() -> bool:
	return _closing or _is_servicing or game_match._is_busy()
