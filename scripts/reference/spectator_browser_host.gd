extends "res://spectator_browser_player.gd"

const Transport = preload("res://addons/fortress_rollback/transport/signalfish_relay_types.gd")
const Stream = preload("res://addons/fortress_rollback/core/spectator_stream.gd")
const Host = preload("res://addons/fortress_rollback/transport/signalfish_spectator_host.gd")
const Envelope = preload("res://addons/fortress_rollback/transport/signalfish_relay_envelope.gd")
const REMOTE_LAG: int = 3
const GAP_FRAME: int = 44
const KEEPALIVE_BURST: int = 4
const KEEPALIVE_FENCE: String = "spectator keepalive batch end %d"


# Refuse the first packet for each lane. Both retries use the real socket.
class RefusingHost:
	extends SDK
	var refused: Dictionary = { }
	var retried: Dictionary = { }
	var hold_tail: bool = false
	var status_control_key: PackedByteArray
	var held_tail: PackedByteArray
	# -2 restores normal publication. -1 holds every row while the viewer arms.
	var probe_frame: int = -2
	var probe_row: PackedByteArray
	var probe_offers: bool = false
	var offer_sends: Array[String] = []


	func send_game_data_binary(bytes: PackedByteArray) -> Error:
		if probe_offers and bytes.size() == Stream.NEGOTIATION_BYTES and bytes[5] == Stream.OFFER:
			var limit: int = int(JavaScriptBridge.eval("window.fortressOfferLimit || 0"))
			if offer_sends.size() >= limit:
				return ERR_BUSY
			var sent: Error = super.send_game_data_binary(bytes)
			if sent == OK:
				offer_sends.append(bytes.hex_encode())
			return sent
		var lane: String = ""
		if bytes.size() > Envelope.HEADER_BYTES and bytes.slice(0, 4) == PackedByteArray(Envelope.MAGIC):
			lane = "seated"
		elif bytes.size() >= Stream.HEADER_BYTES and bytes.slice(0, 4) == "FRGS".to_ascii_buffer() and bytes[5] == Stream.ROW:
			lane = "spectator"
			if probe_frame >= -1:
				if bytes.decode_u32(60) > probe_frame:
					return ERR_BUSY
				probe_row = bytes.duplicate()
			if hold_tail and bytes.decode_u32(60) == GAP_FRAME:
				held_tail = bytes.duplicate()
				_show_held_tail()
				return OK
		elif probe_frame >= -1 and bytes.size() == Stream.HEADER_BYTES and bytes[5] == Stream.KEEPALIVE:
			return ERR_BUSY
		if lane == "spectator" and not status_control_key.is_empty():
			var edited: PackedByteArray = bytes.slice(0, Stream.HEADER_BYTES - Stream.TAG_BYTES)
			var body: PackedByteArray = bytes.slice(Stream.HEADER_BYTES)
			for index: int in range(Drop.PLAYERS, body.size()):
				if body[index] == Session.Queue.Status.DISCONNECTED:
					body[index] = Session.Queue.Status.CONFIRMED
			edited.append_array(body)
			bytes = Stream.authenticate(edited, status_control_key)
		if lane.is_empty() or retried.has(lane):
			return super.send_game_data_binary(bytes)
		if not refused.has(lane):
			refused[lane] = bytes.duplicate()
			return ERR_BUSY
		if bytes != refused[lane]:
			return ERR_INVALID_DATA
		var code: Error = super.send_game_data_binary(bytes)
		if code == OK:
			retried[lane] = bytes.duplicate()
		return code


	func _show_held_tail() -> void:
		JavaScriptBridge.eval("window.fortressHeldTailRow=" + JSON.stringify(held_tail.hex_encode()))


	func send_witness_packet(packet: PackedByteArray) -> Error:
		return super.send_game_data_binary(packet)


	func verified_retries() -> bool:
		return refused.size() == 2 and refused == retried and refused.spectator.decode_u32(60) == 0


var host_client: RefusingHost = RefusingHost.new()
var publication: Host
var viewer_uuid: String = ""
var departure_started: bool = false
var viewer_left_frame: int = -1
var host_resumed_frame: int = -1
var late_viewer_disconnection: bool = false
var keepalive_sends: Array[Dictionary] = []
var witness_keepalive: PackedByteArray
var startup_accept: String
var offer_times: Array[int] = []


func _run() -> void:
	host_client.probe_offers = runtime.browser_fault == "lifecycle" or not String(runtime.get("stale_row", "")).is_empty()
	if not await _connect_seat(host_client):
		return
	if not await _wait(
		func() -> bool:
			return JavaScriptBridge.eval("window.fortressRoomStart === true"),
		"seated room startup",
		BROWSER_WATCHDOG_US - _now(),
	):
		return
	if not await _join():
		return
	client.spectator_disconnected.connect(_viewer_left)
	JavaScriptBridge.eval("window.fortressHostedRoom=" + JSON.stringify(client.get_room_code()))
	if not await _attach():
		return
	var response: Dictionary = await _http("/room", { "code": client.get_room_code(), "game": GAME_NAME })
	if response.status != 200:
		_fail("browser room provisioning")
		return
	print("FORTRESS_SPECTATOR_STAGE waiting_for_viewer")
	response = await _until("/viewer")
	if response.status != 200:
		return
	viewer_uuid = response.body.viewer
	print("FORTRESS_SPECTATOR_STAGE viewer_registered")
	if client.set_ready() != OK:
		_fail("browser host readiness")
		return
	if not await _wait(
		func() -> bool:
			return lobby_ready,
		"all seats ready",
	):
		return
	if client.start_game() != OK:
		_fail("browser start game")
		return
	if not await _begin() or not await _provision():
		return
	var stale_row: String = runtime.get("stale_row", "")
	if not stale_row.is_empty() and not await _reject_retired_row(stale_row.hex_decode()):
		return
	var lifecycle: bool = runtime.browser_fault == "lifecycle"
	host_client.hold_tail = lifecycle
	if lifecycle:
		host_client.probe_frame = -1
	var status_control: bool = runtime.browser_fault == "coordinated-drop-status-control"
	if status_control:
		host_client.status_control_key = String(runtime.key).hex_decode()
	var host_departure: bool = runtime.browser_fault == "host-departure"
	var viewer_departure: bool = runtime.browser_fault == "viewer-departure"
	var boundary: int = DEPARTURE_FRAME if host_departure else FRAMES
	for frame: int in boundary:
		if lifecycle and frame == REMOTE_LAG + 3 and not await _exercise_keepalives():
			return
		if player_count == Drop.PLAYERS and frame == Drop.OPENING_ROWS:
			_allow_remote(frame)
			if not await _opening_confirmed(_publish) or not await _wait_for_drop(_publish):
				return
		if viewer_departure and frame == DEPARTURE_FRAME:
			JavaScriptBridge.eval("window.fortressHostAwaitingViewerDeparture=true")
			if not await _wait(
				func() -> bool:
					return viewer_left_frame >= 0,
				"viewer socket departure",
			):
				return
			if publication.poll(_now()).code != Transport.Code.WRONG_STATE:
				_fail("departed viewer publication still active")
				return
			if runtime.get("replacement") == "viewer" and not await _hold_for_replacement():
				return
		if not await _wait(_advance_game, "host gameplay"):
			return
		_allow_remote(maxi(0, game.frame - REMOTE_LAG))
		await get_tree().process_frame
	_allow_remote(boundary)
	if not await _wait(
		func() -> bool:
			return _recover() and peer.status().confirmed_frame == boundary - 1,
		"host final confirmation",
	):
		return
	if (
		not _verify_history(boundary)
		or not await _wait(
			func() -> bool:
				return _service() and JavaScriptBridge.eval("window.fortressRemoteConfirmed === true"),
			"remote history confirmation",
		)
	):
		return
	var receipt: Dictionary = _receipt(boundary)
	receipt["host_rollbacks"] = peer.statistics().rollback_count
	if host_departure:
		if not await _depart(receipt):
			return
	elif viewer_departure:
		receipt["viewer_departure_observed"] = viewer_left_frame >= 0
		receipt["host_frame_at_departure"] = viewer_left_frame
		receipt["host_resumed_frame"] = host_resumed_frame
		receipt["publication_stopped"] = publication.status().code == Transport.Code.WRONG_STATE
	elif publication.finish_host().code != Transport.Code.OK:
		_fail("browser host finish")
		return
	var late_signal: String = runtime.get("late_signal", "")
	if lifecycle:
		if not await _exercise_tail(receipt):
			return
	elif status_control:
		var rejected: bool = await _wait(
			func() -> bool:
				return JavaScriptBridge.eval("window.fortressDropStatusRejected===true") or (viewer_left_frame < 0 and not _publish()),
			"viewer status control rejection",
		)
		if not rejected or not errors.is_empty():
			return
	elif late_signal.is_empty():
		response = await _until("/done", not host_departure and not viewer_departure)
		if response.status != 200:
			return
	elif not await _wait(_service_final_drain, "viewer final drain rejection"):
		return
	if not late_signal.is_empty():
		receipt["selected_host"] = client.get_player_id()
		receipt["selected_viewer"] = viewer_uuid
	if late_signal == "spectator_disconnected":
		receipt["late_viewer_disconnection"] = late_viewer_disconnection
		receipt["late_viewer_departure_frame"] = viewer_left_frame
	if (not host_departure
		and not await _wait(
			func() -> bool:
				return not client.get_spectators().any(
					func(info: RefCounted) -> bool:
						return info.id == viewer_uuid,
				),
			"viewer socket teardown",
		)):
		return
	if not errors.is_empty() or (not host_departure and client.get_players().size() != player_count) or not host_client.verified_retries():
		_fail("browser final host audit")
		return
	receipt["exact_first_row_retry"] = true
	receipt["exact_first_seated_retry"] = true
	if host_client.probe_offers:
		receipt["offer_sends"] = host_client.offer_sends
		receipt["offer_times"] = offer_times
		receipt["startup_accept"] = startup_accept
	_emit(receipt)


func _provision() -> bool:
	var playback: Config = config.owned_copy()
	playback.spectator = true
	playback.local_players = PackedInt32Array()
	playback.max_prediction_frames = 0
	playback.history_slots = 1
	playback.storage_budget_bytes = playback.required_storage_bytes()
	var initial: PackedByteArray = game.canonical_bytes()
	var digest: PackedByteArray = Stream.configuration_digest_with_state(playback, "1701", "live-spectator-v1", initial)
	var admission: Dictionary = {
		"viewer": viewer_uuid,
		"host": client.get_player_id(),
		"room": client.get_room_id(),
		"identity": runtime.identity,
		"key": runtime.key,
		"digest": digest.hex_encode(),
		"initial_state": initial.hex_encode(),
		"players": player_count,
		"width": 1,
		"neutral": "00",
		"seed": "1701",
		"rules": "live-spectator-v1",
	}
	match runtime.browser_fault:
		"initial-state":
			admission.initial_state = "ff".repeat(24)
		"room-identity":
			admission.room = "foreign-room"
	var response: Dictionary = await _http("/admit", admission)
	if response.status != 200:
		_fail("browser admission")
		return false
	publication = Host.new()
	var options: Host.Options = Host.Options.new()
	options.max_packet_bytes = 1024
	# Read the peer's actual confirmed history inside the harness.
	if (
		publication.configure(client, mode, protocol, peer._core, viewer_uuid, String(runtime.identity).hex_decode(), String(runtime.key).hex_decode(), digest, options)
		!= Transport.Code.OK
	):
		_fail("browser publication configuration")
		return false
	response = await _until("/take", true, "packet")
	if (response.status == 200 and response.body.has("packet") and (publication.receive_accept(response.body.viewer, String(response.body.packet).hex_decode()).code == Transport
			.Code
			.OK)):
		startup_accept = response.body.packet
		return true
	_fail("browser authenticated ACCEPT")
	return false


func _advance_game() -> bool:
	if not _service():
		return false
	var before: int = game.frame
	var code: int = _step()
	if code == S.Code.OK and viewer_left_frame >= 0 and host_resumed_frame < 0:
		host_resumed_frame = before
	if code not in [S.Code.OK, S.Code.PREDICTION_STALL, S.Code.NETWORK_BACKPRESSURE]:
		_error("host step %d on frame %d" % [code, game.frame])
	if viewer_left_frame < 0 and not _publish():
		return false
	return code == S.Code.OK


func _reject_retired_row(packet: PackedByteArray) -> bool:
	if host_client.send_witness_packet(packet) != OK:
		_fail("browser new host stale wire send")
		return false
	return await _wait(
		func() -> bool:
			return _service() and JavaScriptBridge.eval("window.fortressStaleRowRejected===true"),
		"new viewer stale wire rejection",
	)


func _exercise_tail(receipt: Dictionary) -> bool:
	var ready: Callable = func() -> bool:
		return _service() and _publish() and JavaScriptBridge.eval("window.fortressReleaseTailRow===true")
	if not await _wait(ready, "lost tail late-carrier release"):
		return false
	if host_client.held_tail.is_empty() or host_client.send_witness_packet(host_client.held_tail) != OK:
		_fail("browser host withheld row send")
		return false
	if not _send_keepalives(host_client.held_tail, KEEPALIVE_BURST):
		return false
	receipt["keepalive_sends"] = keepalive_sends
	receipt["tail_sha256"] = Game.sha256(host_client.held_tail).hex_encode()
	receipt["tail_frame"] = host_client.held_tail.decode_u32(60)
	return await _wait(
		func() -> bool:
			return _service() and JavaScriptBridge.eval("window.fortressGapViewerAudited===true"),
		"late carrier viewer audit",
	)


func _exercise_keepalives() -> bool:
	for frame: int in 2:
		if not await _wait(
			func() -> bool:
				return _recover() and peer.status().confirmed_frame >= frame and JavaScriptBridge.eval("window.fortressSendKeepaliveFrame") == frame,
			"viewer hold before confirmed row",
		):
			return false
		host_client.probe_frame = frame
		if not await _wait(
			func() -> bool:
				return _publish() and publication.status().next_frame == frame + 1,
			"keepalive probe row publication",
		):
			return false
		if not _send_keepalives(host_client.probe_row, 1 if frame == 0 else KEEPALIVE_BURST):
			return false
	if not await _wait(
		func() -> bool:
			return _service() and JavaScriptBridge.eval("window.fortressSendKeepaliveFrame") == 2,
		"viewer keepalive probe drained",
	):
		return false
	host_client.probe_frame = -2
	return true


func _send_keepalives(row: PackedByteArray, count: int) -> bool:
	if witness_keepalive.is_empty():
		witness_keepalive = publication._publisher.encode_keepalive()
	if row.size() != Stream.HEADER_BYTES + 4 or witness_keepalive.size() != Stream.HEADER_BYTES:
		_fail("browser keepalive probe wire preparation")
		return false
	var sends: Array[String] = [row.hex_encode()]
	for _repeat: int in count:
		if host_client.send_witness_packet(witness_keepalive) != OK:
			_fail("browser keepalive probe socket send")
			return false
		sends.append(witness_keepalive.hex_encode())
	if row.decode_u32(60) == GAP_FRAME:
		if host_client.offer_sends.is_empty():
			_fail("browser expiry offer missing startup carrier")
			return false
		var offer: String = host_client.offer_sends[0]
		if host_client.send_witness_packet(offer.hex_decode()) != OK:
			_fail("browser expiry offer socket send")
			return false
		sends.append(offer)
	var fence: PackedByteArray = (KEEPALIVE_FENCE % row.decode_u32(60)).to_ascii_buffer()
	if host_client.send_witness_packet(fence) != OK:
		_fail("browser keepalive probe fence send")
		return false
	keepalive_sends.append({ "confirmed_frame": peer.status().confirmed_frame, "carriers": sends, "fence": fence.hex_encode() })
	return true


func _service_final_drain() -> bool:
	if not late_viewer_disconnection and JavaScriptBridge.eval("window.fortressHostDrainInject===true"):
		if viewer_left_frame >= 0 or publication.status().code != Transport.Code.OK:
			_error("host late SDK precondition")
			return false
		client.spectator_disconnected.emit(viewer_uuid, 0, [])
		late_viewer_disconnection = viewer_left_frame == FRAMES and publication.status().code == Transport.Code.WRONG_STATE
		if not late_viewer_disconnection:
			_error("host late SDK signal did not reject publication")
			return false
		JavaScriptBridge.eval("window.fortressHostDrainRejected=true")
	if viewer_left_frame < 0 and not _publish():
		return false
	return JavaScriptBridge.eval("window.fortressViewerDrainRejected===true")


func _publish() -> bool:
	var now: int = _now()
	var result: Transport.Result = publication.poll(now)
	if offer_times.size() < host_client.offer_sends.size():
		offer_times.append(now)
	if result.code not in [Transport.Code.OK, Transport.Code.BACKPRESSURE]:
		_error("spectator publication %d" % result.code)
		return false
	return true


func _depart(receipt: Dictionary) -> bool:
	var paused: Dictionary = await _until("/paused", true)
	if paused.status != 200 or paused.body.frame < 8 or paused.body.buffered_rows < 2:
		_fail("host departure lacks exported buffered pause")
		return false
	departure_started = true
	client.close()
	var stopped: bool = publication.poll(_now()).code == Transport.Code.WRONG_STATE
	if not stopped:
		_fail("selected host publication stayed active")
		return false
	receipt["departure"] = "host"
	receipt["publication_stopped"] = stopped
	receipt["viewer_paused_frame"] = paused.body.frame
	return true


func _hold_for_replacement() -> bool:
	var confirmed: int = DEPARTURE_FRAME - REMOTE_LAG - 1
	if not await _wait(
		func() -> bool:
			return _recover() and peer.status().confirmed_frame == confirmed,
		"seated confirmation before replacement",
	):
		return false
	var canonical: PackedByteArray = game.canonical_bytes()
	JavaScriptBridge.eval("window.fortressHostReplacementReady=true")
	if not await _wait(
		func() -> bool:
			return _service() and JavaScriptBridge.eval("typeof window.fortressSendReplacementRow === 'string'"),
		"replacement viewer SDK join",
	):
		return false
	var bytes: PackedByteArray = String(JavaScriptBridge.eval("window.fortressSendReplacementRow")).hex_decode()
	if client.send_game_data_binary(bytes) != OK:
		_fail("original host SDK row send")
		return false
	if not await _wait(_live_replacement_viewer, "replacement viewer observed"):
		return false
	if peer.status().confirmed_frame != confirmed or game.canonical_bytes() != canonical or publication.status().code != Transport.Code.WRONG_STATE:
		_fail("replacement viewer changed the original seated history")
		return false
	JavaScriptBridge.eval("window.fortressSeatedReplacementConfirmed=%d;window.fortressReplacementAudited=true" % confirmed)
	return await _wait(
		func() -> bool:
			return _service() and JavaScriptBridge.eval("window.fortressReplacementComplete === true"),
		"replacement viewer completed",
	)


func _live_replacement_viewer() -> bool:
	if not _service():
		return false
	var replacement_uuid: String = String(JavaScriptBridge.eval("window.fortressReplacementAudit || ''"))
	if replacement_uuid.is_empty() or replacement_uuid == viewer_uuid:
		return false
	var active: bool = false
	for spectator: RefCounted in client.get_spectators():
		if spectator.id == viewer_uuid:
			return false
		active = active or spectator.id == replacement_uuid
	return active


func _viewer_left(uuid: String, _reason: int, _spectators: Array) -> void:
	if uuid == viewer_uuid and viewer_left_frame < 0:
		viewer_left_frame = game.frame


func _allow_remote(boundary: int) -> void:
	JavaScriptBridge.eval("window.fortressRemoteAllowance=" + str(boundary))


func _until(path: String, publish: bool = false, required_field: String = "") -> Dictionary:
	var deadline: int = _now() + 15000000
	var last_status: int = 0
	while _now() < deadline and errors.is_empty() and not completed:
		if publish and viewer_left_frame < 0 and not _publish():
			break
		var response: Dictionary = await _http(path)
		last_status = int(response.status)
		if response.status == 200 and (required_field.is_empty() or response.body.has(required_field)):
			return response
		if response.status != 200 and response.status != 202:
			break
		await get_tree().create_timer(0.04).timeout
	_fail("browser host provisioning %s (last status %d)" % [path, last_status])
	return { "status": 0 }


func _http(path: String, body: Dictionary = { }) -> Dictionary:
	var response: Array[Dictionary] = []
	var complete: JavaScriptObject = JavaScriptBridge.create_callback(
		func(arguments: Array) -> void:
			response.append(JSON.parse_string(arguments[0])),
	)
	var window: JavaScriptObject = JavaScriptBridge.get_interface("window")
	window.fortressSpectatorRequest(path, "" if body.is_empty() else JSON.stringify(body), complete)
	while response.is_empty() and not completed:
		await get_tree().process_frame
	return { "status": 0 } if completed else response[0]


func _error(reason: String) -> void:
	if not (departure_started and reason == "disconnected"):
		super._error(reason)


func _emit(result: Dictionary) -> void:
	if publication != null:
		publication.detach()
	super._emit(result)
