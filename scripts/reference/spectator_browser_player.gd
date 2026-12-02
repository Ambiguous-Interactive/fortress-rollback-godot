extends Node

const SDK = preload("res://addons/signal_fish/signal_fish_client.gd")
const SDKConfig = preload("res://addons/signal_fish/signal_fish_config.gd")
const SDKMesh = preload("res://addons/signal_fish/webrtc/sf_webrtc_mesh.gd")
const Adapter = preload("res://addons/fortress_rollback/transport/signalfish_adapter.gd")
const Membership = preload("res://addons/fortress_rollback/transport/signalfish_membership.gd")
const Relay = preload("res://addons/fortress_rollback/transport/signalfish_relay.gd")
const Peer = preload("res://addons/fortress_rollback/core/peer_session.gd")
const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
const H = preload("res://addons/fortress_rollback/protocol/handshake_types.gd")
const I = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")
const L = preload("res://addons/fortress_rollback/protocol/lifecycle_types.gd")
const T = preload("res://addons/fortress_rollback/protocol/protocol_types.gd")
const Game = preload("res://spectator_live_game.gd")
const Config = preload("res://addons/fortress_rollback/core/config.gd")
const Session = preload("res://addons/fortress_rollback/core/session.gd")
const S = preload("res://addons/fortress_rollback/core/session_types.gd")
const FRAMES: int = 48
const DEPARTURE_FRAME: int = 20
const GAME_NAME: String = "fortress-spectator-browser"
const BROWSER_HANDOFF_US: int = 30000000

var runtime: Dictionary
var started: int
var completed: bool = false
var client: SDK
var mode: SDKConfig
var protocol: RefCounted
var lobby_ready: bool = false
var game: Game = Game.new()
var peer: Peer = Peer.new()
var slot: int = -1
var received: int = 0
var token_sequence: int = 0
var mesh: SDKMesh = SDKMesh.new()
var adapter: Adapter = Adapter.new()
var membership: Membership = Membership.new()
var relay: Relay = Relay.new()
var pending_packets: Array[Peer.Packet] = []
var config: Config = Config.new()
var errors: Array[String] = []
var trace_membership: bool = false
var trace_previous_poll_us: int = -1
var trace_window_us: int = 0
var trace_polls: int = 0
var trace_max_gap_us: int = 0


func _ready() -> void:
	print("FORTRESS_SPECTATOR_STAGE loaded")
	started = Time.get_ticks_usec()
	runtime = JSON.parse_string(JavaScriptBridge.eval("JSON.stringify(window.fortressSpectatorRuntime)"))
	trace_membership = runtime.get("trace_membership", false)
	_run()


func _process(_delta: float) -> void:
	if client != null:
		if trace_membership:
			var now: int = _now()
			if trace_previous_poll_us < 0:
				trace_window_us = now
			else:
				trace_max_gap_us = maxi(trace_max_gap_us, now - trace_previous_poll_us)
			trace_previous_poll_us = now
			trace_polls += 1
		client.poll()
		if trace_membership and trace_previous_poll_us - trace_window_us >= 1000000:
			_trace_membership("poll")
			trace_window_us = trace_previous_poll_us
			trace_polls = 0
			trace_max_gap_us = 0
	if not completed and _now() >= 55000000:
		_fail("seated browser absolute watchdog")


func _run() -> void:
	pass


func _connect_seat(connection: SDK) -> bool:
	client = connection
	mode = SDKConfig.new()
	mode.app_id = "fortress-live-relay"
	mode.protocol_version = 3
	mode.game_data_format = "message_pack"
	mode.decode_msgpack_payloads = false
	mode.auto_poll = false
	client.protocol_info.connect(func(info: RefCounted) -> void: protocol = info)
	client.lobby_state_changed.connect(func(_state: int, _players: PackedStringArray, all_ready: bool) -> void: lobby_ready = all_ready)
	if trace_membership:
		client.room_joined.connect(func(_info: RefCounted) -> void: _trace_membership("room_joined"))
		client.player_joined.connect(func(player: RefCounted) -> void: _trace_membership("player_joined", player.id))
	for signal_name: String in ["protocol_error", "server_error", "authentication_error", "connection_failed", "disconnected", "room_join_failed"]:
		client.connect(signal_name, func(_a: Variant = null, _b: Variant = null) -> void: _error(signal_name))
	if client.configure(mode) != OK or client.connect_to_server(runtime.endpoint) != OK:
		_fail("seated SDK setup")
		return false
	if not await _wait(func() -> bool: return protocol != null and client.is_authenticated(), "seated login"):
		return false
	print("FORTRESS_SPECTATOR_STAGE authenticated")
	_trace_membership("authenticated")
	return true


func _join(room_code: String = "", join_only: bool = false) -> bool:
	var room: SDK.JoinRoomParams = SDK.JoinRoomParams.new()
	room.game_name = GAME_NAME
	room.player_name = runtime.role
	room.room_code = room_code
	room.join_only = join_only
	room.max_players = 2
	room.supports_authority = false
	_trace_membership("join_request", room_code)
	if client.join_room(room) != OK:
		_fail("seated room request")
		return false
	if not await _wait(func() -> bool: return not client.get_room_code().is_empty(), "seated room"):
		return false
	print("FORTRESS_SPECTATOR_STAGE joined")
	return true


func _attach() -> bool:
	if not await _wait(func() -> bool: return client.get_players().size() == 2, "seated room membership"):
		return false
	_trace_membership("roster_complete")
	trace_membership = false
	var roster: PackedStringArray = PackedStringArray()
	for player: RefCounted in client.get_players():
		roster.append(player.id)
	config.sync_test = false
	config.input_delay = 0
	config.max_prediction_frames = 8
	config.check_distance = 0
	config.queue_capacity = 64
	config.history_slots = 12
	config.max_snapshot_bytes = 24
	config.storage_budget_bytes = config.required_storage_bytes()
	var profile: T.Config = T.Config.new()
	profile.queue_capacity = config.queue_capacity
	var session_id: PackedByteArray = String(runtime.session).hex_decode()
	var incarnation: PackedByteArray = client.get_player_id().replace("-", "").hex_decode().slice(0, 8)
	if membership.configure(client.get_player_id(), roster, session_id, incarnation, profile) != OK or adapter.attach(client, mesh, membership) != OK:
		_fail("seated relay attachment")
		return false
	slot = membership.slot(client.get_player_id())
	return true


func _begin() -> bool:
	print("FORTRESS_SPECTATOR_STAGE waiting_for_relay_plan")
	if not await _wait(func() -> bool: return adapter.status().route == "relay", "seated relay plan"):
		return false
	var handshake: H.Options = H.Options.new()
	handshake.roundtrips = 1
	var lifecycle: L.Options = L.Options.new()
	lifecycle.enabled = false
	var options: Relay.Options = Relay.Options.new()
	options.max_packet_bytes = 1024
	if (
		membership.configure_peer(peer, config, game, handshake, I.Options.new(), lifecycle) != I.Code.OK
		or relay.configure(client, mode, protocol, membership, adapter, peer, options) != Relay.Code.OK
		or peer.begin(_now(), [_next_token()]) != I.Code.OK
	):
		_fail("seated relay configuration")
		return false
	return await _wait(func() -> bool: return _service() and peer.network_status().state == "running", "seated relay handshake")


func _service() -> bool:
	var now: int = _now()
	var code: int = peer.poll(now, [_next_token()])
	if code not in [I.Code.OK, I.Code.BACKPRESSURE]:
		_error("peer poll %d" % code)
		return false
	if pending_packets.is_empty():
		pending_packets = peer.drain_outbox()
	if not pending_packets.is_empty():
		code = relay.enqueue_batch(pending_packets)
		if code == Relay.Code.OK:
			pending_packets.clear()
		elif code != Relay.Code.BACKPRESSURE:
			_error("seated relay enqueue %d" % code)
			return false
	var result: Relay.Result = relay.poll(now, _next_token)
	if result.code not in [Relay.Code.OK, Relay.Code.BACKPRESSURE] or peer.status().lifecycle == S.Lifecycle.TERMINATED:
		_error("seated relay poll %d (peer %d)" % [result.code, result.peer_code])
		return false
	received += result.received
	peer.drain_events()
	peer.drain_transitions()
	return true


func _next_token(_sender_uuid: String = "") -> PackedByteArray:
	token_sequence += 1
	var token: PackedByteArray = PackedByteArray()
	token.resize(16)
	token.encode_s64(0, token_sequence)
	token[8] = slot + 1
	return token


func _step() -> int:
	var frame: int = game.frame
	var inputs: Array[Driver.LocalInput] = [Driver.LocalInput.new(slot, frame, _sample(frame, slot))]
	return peer.step(_now(), inputs).code


func _recover() -> bool:
	if not _service():
		return false
	var code: int = peer.recover(_now()).code
	if code not in [S.Code.OK, S.Code.NETWORK_BACKPRESSURE]:
		_error("seated recovery %d" % code)
	return code == S.Code.OK


func _verify_history(boundary: int) -> bool:
	var expected: PackedByteArray = PackedByteArray()
	expected.resize(24)
	expected.encode_s64(0, boundary)
	var sums: PackedInt64Array = PackedInt64Array([0, 0])
	for frame: int in boundary:
		var row: S.FrameInputs = peer.confirmed_inputs(frame)
		if row == null:
			_fail("missing seated confirmed input at %d" % frame)
			return false
		for player: int in 2:
			var input: S.InputResult = row.read(player)
			var original: PackedByteArray = _sample(frame, player)
			if input.code != S.Code.OK or input.status != Session.Queue.Status.CONFIRMED or input.bytes != original:
				_fail("incorrect seated confirmed input at %d, player %d" % [frame, player])
				return false
			sums[player] += original[0] * (frame + 1)
	for player: int in 2:
		expected.encode_s64(8 + 8 * player, sums[player])
	if game.canonical_bytes() != expected:
		_fail("seated original canonical repair")
		return false
	return true


func _receipt(boundary: int) -> Dictionary:
	return {
		"passed": true,
		"slot": slot,
		"seated_rows": boundary,
		"seated_relay_receives": received,
		"confirmed": peer.status().confirmed_frame,
		"frames": game.frame,
		"seated_players": client.get_players().size()
	}


func _sample(frame: int, player: int) -> PackedByteArray:
	return PackedByteArray([((frame * (3 if player == 0 else 7)) % 8) + 1])


func _now() -> int:
	return Time.get_ticks_usec() - started


func _wait(condition: Callable, label: String, timeout_us: int = 15000000) -> bool:
	var deadline: int = _now() + timeout_us
	while _now() < deadline and errors.is_empty() and not completed:
		if condition.call():
			return true
		await get_tree().process_frame
	_fail("seated browser deadline " + label)
	return false


func _error(reason: String) -> void:
	if not completed and errors.size() < 8:
		errors.append(reason)


func _trace_membership(event: String, detail: String = "") -> void:
	if not trace_membership or client == null:
		return
	var roster: PackedStringArray = PackedStringArray()
	var players: Array = client.get_players()
	for i: int in mini(players.size(), 3):
		roster.append(players[i].id)
	var observation: Dictionary = {
		"event": event,
		"unix_us": roundi(Time.get_unix_time_from_system() * 1000000.0),
		"elapsed_us": _now(),
		"room_id": client.get_room_id(),
		"room_code": client.get_room_code(),
		"seat_id": client.get_player_id(),
		"roster": roster,
		"roster_count": players.size(),
		"detail": detail,
		"poll_starts": trace_polls,
		"poll_window_start_us": trace_window_us,
		"last_poll_start_us": trace_previous_poll_us,
		"max_poll_gap_us": trace_max_gap_us,
	}
	print("FORTRESS_SPECTATOR_MEMBERSHIP " + JSON.stringify(observation))


func _fail(reason: String) -> void:
	print("FORTRESS_SPECTATOR_FAILURE ", JSON.stringify({"reason": reason, "errors": errors}))
	_trace_membership("failed", reason)
	_emit({"passed": false, "reason": reason, "errors": errors})


func _emit(result: Dictionary) -> void:
	if completed:
		return
	completed = true
	JavaScriptBridge.eval("window.fortressSeatedResult=" + JSON.stringify(result))
	relay.detach()
	adapter.detach()
	if client != null:
		client.close()
		client.free()
		client = null
