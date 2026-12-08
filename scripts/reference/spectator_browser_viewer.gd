extends Node

const SDK = preload("res://addons/signal_fish/signal_fish_client.gd")
const SDKConfig = preload("res://addons/signal_fish/signal_fish_config.gd")
const Config = preload("res://addons/fortress_rollback/core/config.gd")
const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
const S = preload("res://addons/fortress_rollback/core/session_types.gd")
const T = preload("res://addons/fortress_rollback/transport/signalfish_relay_types.gd")
const Stream = preload("res://addons/fortress_rollback/core/spectator_stream.gd")
const Relay = preload("res://addons/fortress_rollback/transport/signalfish_spectator_relay.gd")
const Drop = preload("res://spectator_drop_witness.gd")
const Game = preload("res://spectator_live_game.gd")
var player_count: int = 2
var departing_slot: int = -1
var verified_wire_rows: Dictionary = { }
var changed_status_rows: Dictionary = { }
var first_status_mismatch: int = -1
var first_state_mismatch: int = -1
var status_control: bool = false

const HOST_TIMEOUT_US: int = 10000000
const OFFER_RETRY_US: int = 1000000
const GAP_FRAME: int = 44
const GAP_PLAYBACK_FRAME: int = 42
const KEEPALIVE_BURST: int = 4
const KEEPALIVE_FENCE: String = "spectator keepalive batch end %d"
const BROWSER_WATCHDOG_US: int = 55000000
var client: SDK
var config: SDKConfig
var protocol: RefCounted
var stream: Stream
var relay: Relay
var driver: Driver
var game: Game
var runtime: Dictionary
var admission: Dictionary
var errors: Array[String] = []
var viewer_uuid: String = ""
var started: int = 0
var completed: bool = false
var receives: int = 0
var compared: int = 0
var accept_pending: bool = false
var accept_delivered: bool = false
var catchup: int = 0
var paused_turns: int = 0
var paused_frame: int = -1
var paused_rows: int = 0
var departure_started: bool = false
var socket_departed: bool = false
var selected_host_departed: bool = false
var retained_rows: Dictionary = { }
var replay_row: PackedByteArray
var lifecycle_foreign: Dictionary
var lifecycle_late: Dictionary
var lifecycle_stale: Dictionary
var stale_liveness_before: int = -1
var expected_keepalive_fence: PackedByteArray
var keepalive_carriers: Array[String] = []
var keepalive_probes: Array[Dictionary] = []
var keepalive_fence: Dictionary
var startup_offers: Array[String] = []
var startup_probe: Dictionary


func _ready() -> void:
	print("FORTRESS_SPECTATOR_STAGE loaded")
	started = Time.get_ticks_usec()
	JavaScriptBridge.eval("window.fortressSpectatorFrame=0;window.fortressSpectatorAcceptAcknowledged=false")
	runtime = JSON.parse_string(JavaScriptBridge.eval("JSON.stringify(window.fortressSpectatorRuntime)"))
	_run()


func _process(_delta: float) -> void:
	if client != null:
		client.poll()
	if not completed and _now() >= BROWSER_WATCHDOG_US:
		_fail("browser absolute watchdog")


func _run() -> void:
	client = SDK.new()
	config = SDKConfig.new()
	config.app_id = "fortress-live-relay"
	config.protocol_version = 3
	config.game_data_format = "message_pack"
	config.decode_msgpack_payloads = false
	config.auto_poll = false
	client.protocol_info.connect(
		func(info: RefCounted) -> void:
			protocol = info,
	)
	client.spectator_joined.connect(
		func(info: RefCounted) -> void:
			viewer_uuid = info.spectator_id,
	)
	client.player_left.connect(
		func(id: String) -> void:
			if departure_started and id == admission.host:
				selected_host_departed = true,
	)
	client.disconnected.connect(
		func(_code: int, _reason: String) -> void:
			socket_departed = true,
	)
	client.game_data_binary_received.connect(_observe_binary)
	for name: String in [
		"protocol_error",
		"server_error",
		"authentication_error",
		"connection_failed",
		"disconnected",
		"spectator_join_failed",
		"spectator_left",
		"going_away",
		"reconnection_failed",
		"reconnected",
		"room_left",
		"room_join_failed",
	]:
		client.connect(
			name,
			func(_a: Variant = null, _b: Variant = null, _c: Variant = null, _d: Variant = null) -> void:
				_error(name),
		)
	if client.configure(config) != OK or client.connect_to_server(runtime.endpoint) != OK:
		_fail("browser SDK configuration")
		return
	if not await _wait(
		func() -> bool:
			return protocol != null and client.is_authenticated(),
	):
		return
	print("FORTRESS_SPECTATOR_STAGE authenticated")
	if runtime.get("wait_for_room_start", false):
		JavaScriptBridge.eval("window.fortressStartupAuthenticated=true")
		if not await _wait(
			func() -> bool:
				return JavaScriptBridge.eval("window.fortressRoomStart === true"),
			BROWSER_WATCHDOG_US - _now(),
			"browser room startup handoff",
		):
			return
	var response: Dictionary = await _until("/room")
	if response.status != 200:
		return
	print("FORTRESS_SPECTATOR_STAGE room_offered")
	client.join_as_spectator(response.body.game, response.body.code, "exported-viewer")
	if not await _wait(
		func() -> bool:
			return not viewer_uuid.is_empty(),
	):
		return
	print("FORTRESS_SPECTATOR_STAGE joined")
	response = await _http("/viewer", { "viewer": viewer_uuid })
	if response.status != 200:
		_fail("browser viewer registration")
		return
	print("FORTRESS_SPECTATOR_STAGE registered")
	response = await _until("/admission")
	if response.status != 200:
		return
	admission = response.body
	var playback: Config = Config.new()
	player_count = Drop.PLAYERS if Drop.active(str(runtime.browser_fault)) else 2
	status_control = runtime.browser_fault == "coordinated-drop-status-control"
	playback.player_count = player_count
	playback.spectator = true
	playback.sync_test = false
	playback.input_delay = 0
	playback.local_players = PackedInt32Array()
	playback.max_prediction_frames = 0
	playback.check_distance = 0
	playback.queue_capacity = 64
	playback.history_slots = 1
	playback.max_snapshot_bytes = 8 * (player_count + 1)
	playback.storage_budget_bytes = playback.required_storage_bytes()
	var initial_state: String = _expected(0).hex_encode()
	var digest: PackedByteArray = Stream.configuration_digest_with_state(playback, "1701", "live-spectator-v1", _expected(0))
	var matching_state: bool = admission.initial_state == initial_state
	var matching_room: bool = admission.room == client.get_room_id()
	var other_players: PackedStringArray = PackedStringArray()
	var departing_uuid: String = ""
	for player: RefCounted in client.get_players():
		other_players.append(player.id)
		if player.name == "departing":
			departing_uuid = player.id
	other_players.sort()
	departing_slot = other_players.find(departing_uuid)
	if (
		admission.viewer != viewer_uuid or admission.digest != digest.hex_encode() or admission.players != player_count or admission.width != 1 or admission.neutral != "00"
		or admission.seed != "1701" or admission.rules != "live-spectator-v1" or client.get_player_id() != "" or other_players.size() != player_count
		or (player_count == Drop.PLAYERS and departing_slot < 0) or not other_players.has(admission.host) or (not matching_room and not matching_state)
	):
		_fail("browser admission metadata binding")
		return
	if not matching_room:
		_fail("browser room identity binding")
		return
	if not matching_state:
		_fail("browser initial-state binding")
		return
	stream = Stream.new()
	if stream.configure(playback, String(admission.identity).hex_decode(), String(admission.key).hex_decode(), digest, _now(), HOST_TIMEOUT_US, 1024) != S.Code.OK:
		_fail("browser stream configuration")
		return
	stream.playback_session().set_playback(2, 3, 4)
	game = Game.new(player_count)
	driver = Driver.new(stream.playback_session(), game)
	relay = Relay.new()
	var options: Relay.Options = Relay.Options.new()
	options.max_packet_bytes = 1024
	if relay.configure(client, config, protocol, stream, admission.host, options) != T.Code.OK:
		_fail("browser relay configuration")
		return
	var lifecycle: bool = runtime.get("browser_fault") == "lifecycle"
	var stale_row: String = runtime.get("stale_row", "")
	if player_count == Drop.PLAYERS:
		client.game_data_binary_received.connect(_observe_drop_row)
	if lifecycle or not stale_row.is_empty():
		client.game_data_binary_received.connect(_observe_lifecycle_row)
	if lifecycle:
		client.game_data_binary_received.connect(_observe_keepalive_carrier)
	if (lifecycle or not stale_row.is_empty()) and not await _verify_startup_offers(4 if lifecycle else 1):
		return
	while not stream.playback_session().is_complete() and errors.is_empty():
		var polled: RefCounted = relay.poll(_now(), _accept)
		if polled.code not in [T.Code.OK, T.Code.BACKPRESSURE]:
			_fail(
				"browser relay poll",
				{
					"relay_code": polled.code,
					"peer_code": polled.peer_code,
					"host_frontier": stream.playback_session().host_frontier(),
					"host_status": stream.host_status(),
					"last_receive_code": relay.status().last_receive_code,
				},
			)
			return
		if not accept_delivered:
			await get_tree().process_frame
			continue
		if lifecycle and keepalive_probes.is_empty() and not await _verify_keepalives():
			return
		if runtime.get("browser_fault") in ["viewer-departure", "host-departure"] and game.frame >= 8:
			paused_rows = stream.playback_session().host_frontier() - game.frame + 1
			if paused_rows >= 2:
				await _depart_buffered_viewer()
				return
			await get_tree().process_frame
			continue
		if lifecycle and game.frame == GAP_PLAYBACK_FRAME and stream.host_status().end_frame == 48:
			await _verify_lost_tail()
			return
		# Hold a real buffered tail, then resume through bounded catch-up.
		if game.frame >= 8 and paused_turns < 12:
			if paused_frame < 0:
				paused_frame = game.frame
			if paused_frame != game.frame:
				_fail("browser paused history advanced")
				return
			paused_rows = maxi(paused_rows, stream.playback_session().host_frontier() - game.frame + 1)
			paused_turns += 1
		else:
			var steps: int = stream.playback_session().recommended_steps()
			catchup = maxi(catchup, steps)
			for _step: int in steps:
				var empty: Array[Driver.LocalInput] = []
				var result: RefCounted = driver.step(_now(), empty)
				JavaScriptBridge.eval("window.fortressSpectatorFrame=" + str(game.frame))
				if result.code not in [S.Code.OK, S.Code.TERMINATED]:
					_fail("browser playback step")
					return
				if result.code == S.Code.OK:
					compared += 1
					var actual: PackedByteArray = game.canonical_bytes()
					if not startup_probe.is_empty() and game.frame == 1:
						startup_probe["playback"] = _confirmed_playback(actual)
						if startup_probe.playback.is_empty():
							_fail("browser startup probe missing first confirmed inputs")
							return
					if lifecycle and game.frame <= keepalive_probes.size() and not _record_keepalive_playback(actual):
						return
					var original: PackedByteArray = _expected(game.frame)
					if actual != original and first_state_mismatch < 0:
						first_state_mismatch = game.frame
					var expected: PackedByteArray = Drop.expected(game.frame, player_count, departing_slot, false) if status_control else original
					if actual != expected:
						_fail("browser status control canonical history" if status_control else "browser original canonical history")
						return
		await get_tree().process_frame
	if status_control:
		var receipt: Dictionary = _history_receipt()
		if (
			stream.playback_session().is_complete() and errors.is_empty() and compared == 48 and verified_wire_rows.size() == Drop.OPENING_ROWS
			and changed_status_rows.size() == 48 - Drop.OPENING_ROWS and first_status_mismatch == Drop.OPENING_ROWS and first_state_mismatch == Drop.OPENING_ROWS + 1
		):
			_fail("coordinated drop status mismatch", receipt)
		else:
			_fail("invalid coordinated drop status control", receipt)
		return
	var late_signal: String = runtime.get("late_signal", "")
	var host_drain_rejected: bool = false
	if not late_signal.is_empty():
		if (
			not stream.playback_session().is_complete() or not _final_history_verified() or not errors.is_empty()
			or relay.status().code != T.Code.OK or client.get_connection_state() != Relay.CONNECTED
		):
			_fail("browser late SDK precondition")
			return
		match late_signal:
			"spectator_join_failed":
				client.spectator_join_failed.emit("injected", 1)
			"spectator_left":
				client.spectator_left.emit(client.get_room_id(), client.get_room_code(), 0, [])
			"spectator_disconnected":
				JavaScriptBridge.eval("window.fortressSpectatorDrainReady=true")
				if not await _wait(
					func() -> bool:
						return JavaScriptBridge.eval("window.fortressHostDrainRejected===true"),
				):
					return
				host_drain_rejected = true
	for _drain: int in 3:
		await get_tree().process_frame
	var canonical_final: bool = _final_history_verified()
	var relay_code: int = relay.status().code
	if not errors.is_empty() or relay_code != T.Code.OK or host_drain_rejected or not canonical_final:
		var receipt: Dictionary = _history_receipt()
		receipt["canonical_final"] = canonical_final
		receipt["relay_code"] = relay_code
		var socket_live: bool = bool(JavaScriptBridge.eval("window.fortressSpectatorSockets.length===1 && window.fortressSpectatorSockets[0].readyState===WebSocket.OPEN"))
		receipt["socket_live_at_rejection"] = socket_live
		receipt["selected_host"] = admission.host
		receipt["selected_viewer"] = viewer_uuid
		_fail("browser final audit", receipt)
		return
	response = await _http("/done", { "complete": true })
	if response.status != 200 or not errors.is_empty() or relay.status().code != T.Code.OK:
		_fail("browser completion acknowledgment")
		return
	completed = true
	var receipt: Dictionary = _history_receipt()
	receipt["passed"] = true
	if not stale_row.is_empty():
		receipt["stale_wire"] = lifecycle_stale
		receipt["startup_probe"] = startup_probe
		receipt["state"] = game.canonical_bytes().hex_encode()
		receipt["room"] = admission.room
		receipt["viewer"] = viewer_uuid
	JavaScriptBridge.eval("window.fortressSpectatorResult=" + JSON.stringify(receipt))
	_cleanup()


func _final_history_verified() -> bool:
	return (
		(player_count != Drop.PLAYERS or verified_wire_rows.size() == 48) and compared == 48 and game.frame == 48 and receives >= 1
		and catchup >= 2 and paused_turns == 12 and paused_rows >= 2 and game.canonical_bytes() == _expected(48)
	)


func _history_receipt() -> Dictionary:
	return {
		"frames": game.frame,
		"compared": compared,
		"viewer_binary_receives": receives,
		"catchup_steps": catchup,
		"paused_turns": paused_turns,
		"paused_rows": paused_rows,
		"viewer_seated": client.get_player_id() != "",
		"departing_slot": departing_slot,
		"coordinated_drop_wire_rows": verified_wire_rows.size(),
		"wire_status_mismatches": changed_status_rows.size(),
		"first_status_mismatch": first_status_mismatch,
		"first_state_mismatch": first_state_mismatch,
		"canonical": game.canonical_bytes().hex_encode(),
	}


func _observe_binary(sender: String, encoding: int, bytes: PackedByteArray) -> void:
	receives += 1
	var stale_row: String = runtime.get("stale_row", "")
	if not stale_row.is_empty() and sender == admission.get("host", "") and bytes.hex_encode() == stale_row:
		stale_liveness_before = stream.host_status().liveness_time_us
	if not runtime.has("replacement") or encoding != 1 or bytes.size() != Stream.HEADER_BYTES + 4 or bytes.slice(0, 4) != "FRGS".to_ascii_buffer() or bytes[5] != Stream.ROW:
		return
	if departure_started:
		if sender != admission.host and bytes == replay_row:
			JavaScriptBridge.eval("window.fortressReplacementSender=" + JSON.stringify(sender))
	elif sender == admission.get("host", ""):
		var frame: int = bytes.decode_u32(60)
		if frame < 48:
			retained_rows[frame] = bytes.duplicate()


func _observe_drop_row(sender: String, encoding: int, bytes: PackedByteArray) -> void:
	if sender != admission.host or encoding != 1 or bytes.size() != Stream.HEADER_BYTES + 2 * player_count or bytes[5] != Stream.ROW:
		return
	var identity: PackedByteArray = String(admission.identity).hex_decode()
	var digest: PackedByteArray = String(admission.digest).hex_decode()
	if (
		not Stream.header_matches(bytes, Stream.ROW, identity, digest, player_count, 1)
		or bytes[4] != stream.agreement_version() or not Stream.tag_matches(bytes, String(admission.key).hex_decode())
	):
		return
	var frame: int = bytes.decode_u32(60)
	if frame >= 48:
		_error("unexpected coordinated drop row frame")
		return
	for player: int in player_count:
		var expected: PackedByteArray = Drop.row(frame, player, departing_slot)
		if bytes[Stream.HEADER_BYTES + player] != expected[0]:
			_error("incorrect carried coordinated drop input %d slot %d" % [frame, player])
			return
		var status: int = bytes[Stream.HEADER_BYTES + player_count + player]
		var expected_status: int = Drop.status_at(frame, player, departing_slot)
		if status != expected_status:
			if status_control and expected_status == Drop.Queue.Status.DISCONNECTED and status == Drop.Queue.Status.CONFIRMED:
				if first_status_mismatch < 0:
					first_status_mismatch = frame
				changed_status_rows[frame] = true
			else:
				_error("incorrect carried coordinated drop status %d slot %d" % [frame, player])
				return
	if not changed_status_rows.has(frame):
		verified_wire_rows[frame] = true


func _observe_lifecycle_row(sender: String, encoding: int, bytes: PackedByteArray) -> void:
	if encoding != 1 or bytes.size() != Stream.HEADER_BYTES + 4 or bytes[5] != Stream.ROW:
		return
	var packet: String = bytes.hex_encode()
	var status: Dictionary = relay.status()
	var stale_row: String = runtime.get("stale_row", "")
	if not stale_row.is_empty():
		if packet == stale_row and sender == admission.host:
			lifecycle_stale = _wire_receipt(sender, bytes, status)
			lifecycle_stale["frame"] = game.frame
			lifecycle_stale["state"] = game.canonical_bytes().hex_encode()
			lifecycle_stale["liveness_before_us"] = stale_liveness_before
			lifecycle_stale["before_playback"] = game.frame == 0 and stream.agreement_version() > 0
			if (
				status.last_receive_code == T.Code.INVALID_ENVELOPE and status.received_packets == 0
				and lifecycle_stale.before_playback and stale_liveness_before == status.host.liveness_time_us
			):
				JavaScriptBridge.eval("window.fortressStaleRowRejected=true")
		return
	var scheduled: Variant = JSON.parse_string(JavaScriptBridge.eval("JSON.stringify(window.fortressGapWire || null)"))
	if not scheduled is Dictionary or packet != scheduled.row:
		return
	if sender == scheduled.remoteId:
		lifecycle_foreign = _wire_receipt(sender, bytes, status)
	elif sender == admission.host:
		lifecycle_late = _wire_receipt(sender, bytes, status)


func _wire_receipt(sender: String, packet: PackedByteArray, status: Dictionary) -> Dictionary:
	return {
		"sender": sender,
		"sha256": Game.sha256(packet).hex_encode(),
		"receive_code": status.last_receive_code,
		"queued": status.received_packets,
		"liveness_us": status.host.liveness_time_us,
	}


func _verify_startup_offers(count: int) -> bool:
	var baseline: Dictionary = relay.status()
	client.game_data_binary_received.connect(_observe_startup_offer)
	JavaScriptBridge.eval("window.fortressOfferHold=%d" % count)
	if not await _wait(
		func() -> bool:
			return startup_offers.size() == count,
		6000000,
		"browser startup offer hold",
	):
		return false
	var held: Dictionary = _queue_receipt()
	held["carriers"] = startup_offers.duplicate()
	var accepts: Array[String] = []
	var release: Callable = func(packet: PackedByteArray) -> Error:
		accepts.append(packet.hex_encode())
		return OK if count > 1 and accepts.size() == 1 else _accept(packet)
	var now: int = _now()
	var result: RefCounted = relay.poll(now, release)
	startup_probe = {
		"held": held,
		"baseline_liveness_us": baseline.host.liveness_time_us,
		"release_us": now,
		"release": _offer_release(result),
		"after": _queue_receipt(),
		"accepts": accepts,
	}
	if held.queued != 1 or held.queued_bytes != Stream.NEGOTIATION_BYTES or result.received != 1 or accepts.size() != 1:
		_fail("browser startup offer retained FIFO", startup_probe)
		return false
	if count > 1:
		var idle_polls: int = 0
		while not completed and errors.is_empty():
			var idle_now: int = _now()
			var idle: RefCounted = relay.poll(idle_now, release)
			startup_probe["idle"] = _offer_release(idle)
			idle_polls += 1
			if idle.code != T.Code.OK or idle.received != 0 or accepts.size() != 1 or accept_pending or accept_delivered or startup_offers.size() != count:
				_fail("browser startup sent another ACCEPT without a new OFFER", startup_probe)
				return false
			if idle_now >= now + OFFER_RETRY_US:
				startup_probe["idle_until_us"] = idle_now
				break
			await get_tree().process_frame
		startup_probe["idle_polls"] = idle_polls
		if not startup_probe.has("idle_until_us"):
			_fail("browser startup hold ended before the offer retry interval", startup_probe)
			return false
		JavaScriptBridge.eval("window.fortressFirstAcceptDropped=true")
		if not await _wait(
			func() -> bool:
				return startup_offers.size() == count + 1,
			6000000,
			"browser startup retry after lost ACCEPT",
		):
			return false
		startup_probe["retry_held"] = _queue_receipt()
		startup_probe["retry_carrier"] = startup_offers[count]
		var retry_now: int = _now()
		startup_probe["retry_release_us"] = retry_now
		startup_probe["retry_release"] = _offer_release(relay.poll(retry_now, release))
		startup_probe["retry_after"] = _queue_receipt()
	client.game_data_binary_received.disconnect(_observe_startup_offer)
	return true


func _observe_startup_offer(sender: String, encoding: int, bytes: PackedByteArray) -> void:
	if sender != admission.host or encoding != 1 or bytes.size() != Stream.NEGOTIATION_BYTES or bytes[5] != Stream.OFFER:
		return
	if startup_offers.size() >= 5:
		_error("unexpected extra startup offer")
		return
	startup_offers.append(bytes.hex_encode())


func _offer_release(result: RefCounted) -> Dictionary:
	return { "code": result.code, "peer_code": result.peer_code, "received": result.received, "pending": relay.status().accept_pending }


func _observe_keepalive_carrier(sender: String, encoding: int, bytes: PackedByteArray) -> void:
	if expected_keepalive_fence.is_empty() or sender != admission.host or encoding != 1:
		return
	if bytes == expected_keepalive_fence:
		if not keepalive_fence.is_empty():
			_error("duplicate keepalive probe fence")
			return
		keepalive_fence = { "sender": sender, "wire": bytes.hex_encode(), "receive_code": relay.status().last_receive_code, "carriers_before_fence": keepalive_carriers.size() }
	elif bytes.size() >= Stream.HEADER_BYTES and bytes.slice(0, 4) == "FRGS".to_ascii_buffer() and bytes[5] in [Stream.ROW, Stream.KEEPALIVE, Stream.OFFER]:
		if not keepalive_fence.is_empty() or keepalive_carriers.size() >= KEEPALIVE_BURST + 2:
			_error("unexpected extra keepalive probe carrier")
			return
		keepalive_carriers.append(bytes.hex_encode())


func _begin_keepalive_hold(frame: int) -> void:
	expected_keepalive_fence = (KEEPALIVE_FENCE % frame).to_ascii_buffer()
	keepalive_carriers.clear()
	keepalive_fence.clear()


func _keepalive_queue_receipt() -> Dictionary:
	var receipt: Dictionary = _queue_receipt()
	receipt["carriers"] = keepalive_carriers.duplicate()
	receipt["fence"] = keepalive_fence.duplicate()
	return receipt


func _queue_receipt() -> Dictionary:
	var status: Dictionary = relay.status()
	var retained: Array[String] = []
	for packet: PackedByteArray in relay._received:
		retained.append(packet.hex_encode())
	return {
		"sender": admission.host,
		"retained": retained,
		"queued": status.received_packets,
		"queued_bytes": status.received_bytes,
		"liveness_us": status.host.liveness_time_us,
		"frontier": stream.playback_session().host_frontier(),
		"frame": game.frame,
		"state": game.canonical_bytes().hex_encode(),
	}


func _verify_keepalives() -> bool:
	for frame: int in 2:
		var baseline: Dictionary = relay.status()
		if baseline.code != T.Code.OK or baseline.received_packets != 0:
			_fail("browser keepalive probe started with pending ingress")
			return false
		_begin_keepalive_hold(frame)
		JavaScriptBridge.eval("window.fortressHoldKeepaliveFrame=%d" % frame)
		if not await _wait(
			func() -> bool:
				return not keepalive_fence.is_empty(),
			6000000,
			"browser keepalive probe ingress fence",
		):
			return false
		expected_keepalive_fence.clear()
		var held: Dictionary = _keepalive_queue_receipt()
		var now: int = _now()
		var released: RefCounted = relay.poll(now, _accept)
		(
			held.merge(
				{
					"liveness_before_us": baseline.host.liveness_time_us,
					"release_us": now,
					"release_code": released.code,
					"release_peer_code": released.peer_code,
					"released": released.received,
					"after": _keepalive_queue_receipt(),
				}
			)
		)
		keepalive_probes.append(held)
		if released.code != T.Code.OK:
			_fail("browser keepalive probe release", held)
			return false
	JavaScriptBridge.eval("window.fortressHoldKeepaliveFrame=2")
	return true


func _record_keepalive_playback(state: PackedByteArray) -> bool:
	var receipt: Dictionary = _confirmed_playback(state)
	if receipt.is_empty():
		_fail("browser keepalive probe missing confirmed row")
		return false
	keepalive_probes[game.frame - 1]["playback"] = receipt
	return true


func _confirmed_playback(state: PackedByteArray) -> Dictionary:
	var row: S.FrameInputs = stream.playback_session().confirmed_inputs(game.frame - 1)
	if row == null:
		return { }
	var samples: Array[Dictionary] = []
	for player: int in player_count:
		var sample: S.InputResult = row.read(player)
		samples.append({ "code": sample.code, "bytes": sample.bytes.hex_encode(), "status": sample.status })
	return { "samples": samples, "frame": game.frame, "state": state.hex_encode() }


func _verify_lost_tail() -> void:
	var gap: Dictionary = stream.host_status()
	var playback: Dictionary = stream.playback_session().playback_status()
	var frame: int = game.frame
	var simulations: int = game.simulation_calls
	var before: PackedByteArray = game.canonical_bytes()
	var empty: Array[Driver.LocalInput] = []
	var stalled: RefCounted = driver.step(_now(), empty)
	if (
		gap.missing_frame != GAP_FRAME or gap.input_closed or playback.pending_frames != 5 or stalled.code != S.Code.PREDICTION_STALL or game.frame != frame
		or game.canonical_bytes() != before or before != _expected(frame) or compared != frame or game.simulation_calls != simulations
	):
		_fail("browser lost tail crossed its canonical gap")
		return
	JavaScriptBridge.eval("window.fortressGapWaiting=true")
	if not await _wait(
		func() -> bool:
			return not lifecycle_foreign.is_empty(),
	):
		return
	var deadline: int = gap.liveness_time_us + HOST_TIMEOUT_US
	var before_expiry: RefCounted = relay.poll(deadline - 1)
	var at_boundary: Dictionary = stream.host_status()
	if (
		lifecycle_foreign.receive_code != T.Code.WRONG_SOURCE or lifecycle_foreign.queued != 0 or lifecycle_foreign.liveness_us != gap.liveness_time_us
		or at_boundary.liveness_time_us != gap.liveness_time_us or before_expiry.code != T.Code.OK or before_expiry.received != 0 or at_boundary.timeout_remaining_us != 1
	):
		_fail("browser foreign tail refreshed host liveness")
		return
	_begin_keepalive_hold(GAP_FRAME)
	JavaScriptBridge.eval("window.fortressForeignRejected=true")
	if not await _wait(
		func() -> bool:
			return not keepalive_fence.is_empty(),
	):
		return
	expected_keepalive_fence.clear()
	var expiry_queue: Dictionary = _keepalive_queue_receipt()
	var expiry_accepts: Array[String] = []
	var expired: RefCounted = relay.poll(
		deadline,
		func(packet: PackedByteArray) -> Error:
			expiry_accepts.append(packet.hex_encode())
			return OK,
	)
	var queued_after_expiry: int = relay._received.size()
	var bytes_after_expiry: int = relay._received_bytes
	var stopped: RefCounted = driver.step(deadline, empty)
	if (
		lifecycle_late.receive_code != T.Code.OK or lifecycle_late.queued != 1 or lifecycle_late.liveness_us != gap.liveness_time_us
		or expired.code != T.Code.PEER_FAILURE or expired.peer_code != S.Code.PROTOCOL_FAILED or expired.received != 0
		or not _playback_is_stopped(stopped, frame, before, simulations) or stream.playback_session().is_complete() or stream.host_status().missing_frame != GAP_FRAME
	):
		_fail("browser late row crossed host expiry")
		return
	var receipt: Dictionary = _history_receipt()
	receipt.merge(
		{
			"passed": true,
			"tail_gap": gap,
			"tail_pending": playback.pending_frames,
			"simulations": simulations,
			"stalled": stalled.code,
			"state": before.hex_encode(),
			"before_timeout_us": at_boundary.timeout_remaining_us,
			"deadline_us": deadline,
			"expiry_code": expired.code,
			"expiry_peer_code": expired.peer_code,
			"accepted_at_expiry": expired.received,
			"foreign": lifecycle_foreign,
			"late": lifecycle_late,
			"selected_host": admission.host,
			"keepalive_probes": keepalive_probes,
			"expiry_queue": expiry_queue,
			"startup_probe": startup_probe,
			"expiry_accepts": expiry_accepts,
			"queued_after_expiry": queued_after_expiry,
			"bytes_after_expiry": bytes_after_expiry,
			"room": admission.room,
			"viewer": viewer_uuid,
		}
	)
	completed = true
	JavaScriptBridge.eval("window.fortressSpectatorResult=" + JSON.stringify(receipt))
	_cleanup()


func _accept(packet: PackedByteArray) -> Error:
	if accept_delivered:
		return OK
	if not accept_pending:
		accept_pending = true
		_post_accept(packet)
	return ERR_BUSY


func _post_accept(packet: PackedByteArray) -> void:
	var response: Dictionary = await _http("/accept", { "viewer": viewer_uuid, "room": admission.room, "identity": admission.identity, "packet": packet.hex_encode() })
	accept_delivered = response.status == 200
	if accept_delivered:
		JavaScriptBridge.eval("window.fortressSpectatorAcceptAcknowledged=true")
	if not accept_delivered:
		errors.append("browser control ACCEPT failure")


func _until(path: String) -> Dictionary:
	var deadline: int = _now() + 15000000
	while _now() < deadline and errors.is_empty():
		var response: Dictionary = await _http(path)
		if response.status == 200:
			return response
		if response.status != 202:
			break
		await get_tree().create_timer(0.1).timeout
	_fail("browser provisioning deadline " + path)
	return { "status": 0 }


func _http(path: String, body: Dictionary = { }) -> Dictionary:
	var response: Array[Dictionary] = []
	var complete: JavaScriptObject = JavaScriptBridge.create_callback(
		func(arguments: Array) -> void:
			response.append(JSON.parse_string(arguments[0])),
	)
	var window: JavaScriptObject = JavaScriptBridge.get_interface("window")
	window.fortressSpectatorRequest(path, "" if body.is_empty() else JSON.stringify(body), complete)
	while response.is_empty():
		await get_tree().process_frame
	return response[0]


func _wait(condition: Callable, timeout_us: int = 15000000, reason: String = "browser SDK deadline") -> bool:
	var deadline: int = _now() + timeout_us
	while _now() < deadline and errors.is_empty() and not completed:
		if condition.call():
			return true
		await get_tree().process_frame
	_fail(reason)
	return false


func _expected(frame: int) -> PackedByteArray:
	return Drop.expected(frame, player_count, departing_slot)


func _now() -> int:
	return Time.get_ticks_usec() - started


func _fail(reason: String, receipt: Dictionary = { }) -> void:
	if completed:
		return
	completed = true
	print("FORTRESS_SPECTATOR_FAILURE ", JSON.stringify({ "reason": reason, "errors": errors }))
	var observed: Dictionary = {
		"compared": compared,
		"frame": 0 if game == null else game.frame,
		"simulations": 0 if game == null else game.simulation_calls,
		"accept_pending": accept_pending,
		"accept_delivered": accept_delivered,
	}
	JavaScriptBridge.eval("window.fortressSpectatorState=" + JSON.stringify(observed))
	var result: Dictionary = receipt.duplicate()
	result.merge({ "passed": false, "reason": reason, "errors": errors }, true)
	JavaScriptBridge.eval("window.fortressSpectatorResult=" + JSON.stringify(result))
	_cleanup()


func _cleanup() -> void:
	if relay != null:
		relay.detach()
	if client != null:
		client.close()
		client.free()
		client = null


func _error(reason: String) -> void:
	if departure_started and reason == "disconnected":
		return
	if not completed and errors.size() < 8:
		errors.append(reason)


# Physical socket loss starts only after the viewer proves a canonical buffered pause.
func _depart_buffered_viewer() -> void:
	departure_started = true
	var before: PackedByteArray = game.canonical_bytes()
	var frame: int = game.frame
	var simulations: int = game.simulation_calls
	if before != _expected(frame) or compared != frame:
		_fail("browser departure original prefix")
		return
	var lost_host: bool = runtime.get("browser_fault") == "host-departure"
	if lost_host:
		var paused: Dictionary = await _http("/paused", { "frame": frame, "buffered_rows": paused_rows })
		if paused.status != 200:
			_fail("browser host-departure pause acknowledgment")
			return
	else:
		JavaScriptBridge.eval("window.fortressSpectatorDepartureReady=true")
	if not await _wait(
		func() -> bool:
			return selected_host_departed if lost_host else socket_departed,
	):
		return
	var empty: Array[Driver.LocalInput] = []
	var stopped: RefCounted = driver.step(_now(), empty)
	JavaScriptBridge.eval("window.fortressSpectatorFrame=" + str(game.frame))
	if not _playback_is_stopped(stopped, frame, before, simulations) or (lost_host and (socket_departed or client.get_connection_state() != Relay.CONNECTED)):
		_fail("browser disconnect callback allowed buffered playback")
		return
	var polled: RefCounted = relay.poll(_now())
	for _drain: int in 3:
		await get_tree().process_frame
	if polled.code != T.Code.WRONG_STATE or not _playback_is_stopped(stopped, frame, before, simulations):
		_fail("browser socket departure allowed buffered playback")
		return
	var response: Dictionary = await _http("/done", { "complete": true })
	if response.status != 200 or not errors.is_empty():
		_fail("browser departure acknowledgment")
		return
	if runtime.has("replacement"):
		if not await _hold_for_replacement(frame):
			return
		stopped = driver.step(_now(), empty)
		if relay.poll(_now()).code != T.Code.WRONG_STATE or not _playback_is_stopped(stopped, frame, before, simulations):
			_fail("replacement changed the original terminal playback")
			return
		JavaScriptBridge.eval("window.fortressReplacementAudited=true")
		if not await _wait(
			func() -> bool:
				return JavaScriptBridge.eval("window.fortressReplacementComplete === true"),
		):
			return
	completed = true
	JavaScriptBridge.eval(
		"window.fortressSpectatorResult="
		+ JSON.stringify(
			{
				"passed": true,
				"departure": "host" if lost_host else "viewer",
				"socket_departed": socket_departed,
				"selected_host_departed": selected_host_departed,
				"viewer_binary_receives": receives,
				"frame": frame,
				"compared": compared,
				"buffered_rows": paused_rows,
				"simulations_before": simulations,
				"simulations_after": game.simulation_calls,
				"playback_stopped": stopped.code == S.Code.TERMINATED,
				"viewer_seated": false,
			}
		)
	)
	_cleanup()


func _playback_is_stopped(stopped: RefCounted, frame: int, canonical: PackedByteArray, simulations: int) -> bool:
	return (
		stopped.code == S.Code.TERMINATED and stream.playback_session().status().reason == S.Code.PROTOCOL_FAILED and game.frame == frame
		and game.canonical_bytes() == canonical and game.simulation_calls == simulations and relay.status().received_packets == 0 and errors.is_empty()
	)


func _hold_for_replacement(frame: int) -> bool:
	replay_row = retained_rows.get(frame, PackedByteArray())
	if replay_row.is_empty() or paused_rows < 2:
		_fail("replacement lacks observed buffered bytes")
		return false
	JavaScriptBridge.eval(
		"window.fortressReplacementState="
		+ JSON.stringify({ "room": admission.room, "host": admission.host, "viewer": viewer_uuid, "row": replay_row.hex_encode(), "frame": frame })
	)
	return await _wait(
		func() -> bool:
			return JavaScriptBridge.eval("typeof window.fortressReplacementAudit === 'string'"),
	)
