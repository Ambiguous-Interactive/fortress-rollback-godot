extends Node

# gdlint: disable=constant-name,max-returns

# Value: protects=real browser direct WebRTC gameplay; fails_when=server lifecycle or binary delivery diverges; why_new=injected witnesses omit sockets; seam=SDK public API

const SDK = preload("res://addons/signal_fish/signal_fish_client.gd")
const SDKMesh = preload("res://addons/signal_fish/webrtc/sf_webrtc_mesh.gd")
const Membership = preload("res://addons/fortress_rollback/transport/signalfish_membership.gd")
const Adapter = preload("res://addons/fortress_rollback/transport/signalfish_adapter.gd")
const Direct = preload("res://addons/fortress_rollback/transport/signalfish_webrtc.gd")
const Relay = preload("res://addons/fortress_rollback/transport/signalfish_relay.gd")
const Peer = preload("res://addons/fortress_rollback/core/peer_session.gd")
const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
const I = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")
const S = preload("res://addons/fortress_rollback/core/session_types.gd")
const Setup = preload("res://webrtc_setup.gd")
const Game = preload("res://webrtc_game.gd")
const TimedGame = preload("res://webrtc_performance.gd")
const Mixed = preload("res://webrtc_mixed.gd")
const DropWitness = preload("res://webrtc_drop.gd")
const Recording = preload("res://webrtc_recording.gd")
const Asymmetric = preload("res://webrtc_asymmetric.gd")
const Ice = preload("res://webrtc_ice.gd")
const Physical = preload("res://webrtc_physical.gd")
const Rendered = preload("res://webrtc_rendered.gd")
const Generation = preload("res://webrtc_generation.gd")
const FAILURE_SIGNALS: PackedStringArray = [
	"protocol_error",
	"server_error",
	"room_join_failed",
	"authentication_error",
	"connection_failed",
	"reconnection_failed",
	"disconnected",
	"going_away",
	"room_left",
	"reconnected",
]
const MEMBERSHIP_SIGNALS: PackedStringArray = ["room_joined", "player_joined", "player_left", "player_reconnected", "spectator_joined", "new_peer"]
## Bounded service rounds per rendered turn. The batch stops early once every route is idle.
const SERVICE_ROUNDS: int = 8
# The controller closes and releases within 3s, below the 5s peer timeout.
const PHYSICAL_DEPARTURE_WAIT_US: int = 4000000
var clients: Array[SDK] = []
var infos: Dictionary = { }
var lobby_ready: Dictionary = { }
var room_infos: Dictionary = { }
var adapters: Array[Adapter] = []
var meshes: Array[SDKMesh] = []
var memberships: Array[Membership] = []
var peers: Array[Peer] = []
var transports: Array[Direct] = []
var games: Array[Game] = []
var errors: Array[String] = []
var records: Array[Dictionary] = []
var peer_failures: Array[Dictionary] = []
var received_binary: int = 0
var sent_packets: int = 0
var received_packets: int = 0
var active_comparisons: int = 0
var stage: String = "initial"
var transport_us: int = 0
var transport_epoch_us: int = -1
var token_serial: int = 0
var next_progress_us: int = 0
var endpoint: String = ""
var player_count: int = 0
var local_index: int = 0
var membership_frozen: bool = false
var tearing_down: bool = false
var mixed_enabled: bool = false
var restore_pair: bool = false
var repeat_polls_enabled: bool = false
var generation: Generation = Generation.new()
var frame_count: int = 40
var recording_pressure: bool = false
var ice: Ice = Ice.new()
var asymmetric: Asymmetric = Asymmetric.new()
var pressure_service_turn: int = 0
var mixed: Mixed = Mixed.new()
var physical: Physical = mixed.physical
var drop_enabled: bool = false
var history_lost: bool = false
var history_donor_process: bool = false
var drop_overlap: bool = false
var room_departure: bool = false
var room_player_left: Array[String] = []
var room_left_seen: bool = false
var pending_seen: bool = false
var process_missing: bool = false
var hold_ms: int = -1
var local_uuid: String = ""
var second_departure: bool = false
var drop_witness: DropWitness = DropWitness.new()
# The last service round moved bytes, sent bytes or still holds queued work.
var _service_had_work: bool = false
var _rendered: Rendered
var _physical_snapshot_callback: JavaScriptObject
var _repeat_poll_evidence: Dictionary = { }
var _repeat_admitted: Array[Dictionary] = []
var _capture_repeat_input: bool = false
var _last_direct_poll_consumed: int = 0
var timed_game: TimedGame
var _performance_samples: Array[Dictionary] = []
var _performance_row: Dictionary = { }


func _ready() -> void:
	if JavaScriptBridge.eval("window.fortressDisableRenderLoop || false"):
		RenderingServer.render_loop_enabled = false
	if JavaScriptBridge.eval("window.fortressRendered || false"):
		_rendered = Rendered.new()
		_rendered.attach(self)
	recording_pressure = JavaScriptBridge.eval("window.fortressRecordingPressure || false")
	physical.enabled = bool(JavaScriptBridge.eval("window.fortressPhysicalRelay || false"))
	if physical.enabled:
		_physical_snapshot_callback = JavaScriptBridge.create_callback(_publish_physical_snapshot)
		JavaScriptBridge.get_interface("window").fortressCapturePhysical = _physical_snapshot_callback
	ice.mode = JavaScriptBridge.eval("window.fortressIceMode || ''")
	asymmetric.mode = JavaScriptBridge.eval("window.fortressRecordingAsymmetric || ''")
	frame_count = 257 if recording_pressure else 40
	if JavaScriptBridge.eval("window.fortressMeasurePerformance || false"):
		timed_game = TimedGame.new(int(JavaScriptBridge.eval("window.fortressPlayers")))
	drop_enabled = JavaScriptBridge.eval("window.fortressPeerDrop || false")
	drop_overlap = JavaScriptBridge.eval("window.fortressDropOverlap || false")
	history_lost = JavaScriptBridge.eval("window.fortressDropHistoryLost || false")
	history_donor_process = JavaScriptBridge.eval("window.fortressDropDonorProcess || false")
	room_departure = JavaScriptBridge.eval("window.fortressDropRoom || false")
	process_missing = JavaScriptBridge.eval("window.fortressDropProcessMissing || false")
	second_departure = JavaScriptBridge.eval("window.fortressDropSecond || false")
	mixed_enabled = JavaScriptBridge.eval("window.fortressMixed || false")
	restore_pair = JavaScriptBridge.eval("window.fortressRestorePair || false")
	repeat_polls_enabled = JavaScriptBridge.eval("window.fortressRepeatPolls || false")
	endpoint = JavaScriptBridge.eval("window.fortressEndpoint")
	player_count = int(JavaScriptBridge.eval("window.fortressPlayers"))
	local_index = int(JavaScriptBridge.eval("window.fortressLocal"))
	physical.relay_only = physical.enabled and JavaScriptBridge.eval("window.fortressPhysicalRelayOnly === true")
	_run.call_deferred()


func _publish(value: Dictionary, field: String = "fortressWebrtc") -> void:
	JavaScriptBridge.eval("document.body.dataset.%s = %s" % [field, JSON.stringify(JSON.stringify(value))])


func _publish_physical_snapshot(_arguments: Array) -> void:
	_publish(_physical_snapshot(), "fortressPhysicalSnapshot")


func _physical_snapshot() -> Dictionary:
	var outbound: Array[Dictionary] = []
	var inbound: Array[Dictionary] = []
	for packet: Relay.Outgoing in mixed.relay._pending:
		outbound.append({ "recipient": packet.recipient, "envelope": packet.envelope.hex_encode() })
	for packet: Relay.Incoming in mixed.relay._received:
		inbound.append({ "sender": packet.sender, "payload": packet.payload.hex_encode() })
	return {
		"phase": stage if physical.phase.is_empty() else physical.phase,
		"cause": null if errors.is_empty() else errors[0],
		"period": physical.period,
		"first": physical.first,
		"held": physical.held,
		"recovered": physical.recovered,
		"sender_after": physical.sender_after,
		"observed": physical.observed,
		"polls": physical.poll_ordinal,
		"caller": physical._caller_queue(mixed.pending),
		"relay": { "status": mixed.relay.status(), "outbound": outbound, "inbound": inbound, "wire_overhead": mixed.relay._wire_overhead },
	}


func _run() -> void:
	var ok: bool = await Setup.new().run(self, player_count)
	if not clients.is_empty():
		local_uuid = clients[0].get_player_id()
	if repeat_polls_enabled:
		_repeat_poll_evidence = { "uuid": local_uuid }
	if restore_pair or not asymmetric.mode.is_empty() or physical.enabled:
		JavaScriptBridge.eval("document.body.dataset.fortressUuid = " + JSON.stringify(local_uuid))
	if ok:
		ok = await _play(player_count)
	if ok and _rendered != null:
		var boundary: int = Asymmetric.FIRST_FRAME if asymmetric.mode == "withheld" else frame_count - 2
		_rendered.present(games[0].history[boundary])
	var terminal_ice: bool = ice.mode in ["channel", "cut"]
	if not (room_departure or history_lost or history_donor_process or drop_overlap or terminal_ice):
		ok = ok and _healthy(true)
	if ok and repeat_polls_enabled:
		ok = await generation.run(self, _repeat_poll_evidence)
	var control: bool = JavaScriptBridge.eval("window.fortressCorrupt || window.fortressDefaultFactory || window.fortressDropCorrupt || window.fortressDropRoomContinue || false")
	if room_departure or history_lost or history_donor_process or drop_overlap or terminal_ice:
		if ok or control:
			JavaScriptBridge.eval("document.body.dataset.fortressGameplayDone = 'true'")
			# The fence and the lost-history expiry are terminal states; the
			# generic lifetime checks would reject the deliberate termination.
			# Membership changes during the shared teardown are expected once
			# the terminal witness has already published its own rows.
			if history_lost or history_donor_process:
				tearing_down = true
			if ok and (not await _wait_room_teardown() or (drop_overlap and not _healthy())):
				ok = false
	elif ok or control:
		if physical.enabled:
			stage = "teardown"
		JavaScriptBridge.eval("document.body.dataset.fortressGameplayDone = 'true'")
		# The departing pages stop servicing their endpoint so the survivor's
		# disconnect timer sees the loss; they still wait for the shared teardown.
		var departing: bool = drop_enabled and (local_index == 2 or (second_departure and local_index == 1))
		if ok:
			ok = await _wait(
				func() -> bool:
					return JavaScriptBridge.eval("window.fortressTeardownArmed || false"),
				not departing and not generation.armed,
			)
			if not generation.armed:
				ok = ok and _healthy(true)
		elif not await _wait_cleanup("window.fortressTeardownArmed || false"):
			errors.append("teardown_barrier")
	tearing_down = true
	JavaScriptBridge.eval("document.body.dataset.fortressTeardownArmed = 'true'")
	if ok or control:
		if not await _wait_cleanup("window.fortressTeardownReady || false"):
			ok = false
			errors.append("teardown_barrier")
	if ok and restore_pair:
		ok = mixed.check_restoration_identity(self)
	if not records.is_empty() and not asymmetric.mode.is_empty():
		# The healthy endpoint may admit another relay input while waiting for teardown.
		records[0]["mixed"] = mixed.report()
	var terminal_physical: Dictionary = { }
	if physical.enabled:
		terminal_physical = _physical_snapshot()
		_publish(terminal_physical, "fortressPhysicalSnapshot")
		JavaScriptBridge.eval("window.fortressCapturePhysical = null")
	await _cleanup(ok and not _repeat_poll_evidence.is_empty())
	if not ok or not errors.is_empty():
		var failure: Dictionary = {
			"players": player_count,
			"stage": stage,
			"local_index": local_index,
			"hold_ms": hold_ms,
			"uuid": local_uuid,
			"errors": errors,
			"peer_failures": peer_failures,
			"records": records,
		}
		if not terminal_physical.is_empty():
			failure["physical"] = terminal_physical
		_publish({ "passed": false, "failure": failure })
		return
	_publish({ "passed": true, "records": records, "binary_receives": received_binary })


func _wait_cleanup(expression: String) -> bool:
	for attempt: int in 1000:
		if JavaScriptBridge.eval(expression):
			return true
		await get_tree().create_timer(0.002).timeout
	return false


func _wait_passive(condition: Callable, timeout_us: int) -> bool:
	var started_us: int = _ticks_usec()
	while _ticks_usec() - started_us < timeout_us:
		var ready: bool = condition.call()
		if _ticks_usec() - started_us >= timeout_us:
			return false
		if ready:
			return true
		await _wait_turn()
	return false


func _wait_turn() -> void:
	await get_tree().create_timer(0.002).timeout


func _play(count: int) -> bool:
	if drop_enabled:
		return await drop_witness.run(self, count)
	stage = "handshake"
	if not await _wait(
		func() -> bool:
			for peer: Peer in peers:
				if peer.network_status().state != "running":
					return false
			return true,
		true,
	):
		return false
	JavaScriptBridge.eval("document.body.dataset.fortressHandshakeReady = 'true'")
	if not await _wait(
		func() -> bool:
			return JavaScriptBridge.eval("window.fortressFirstStepReady || false"),
		true,
	):
		return false
	stage = "gameplay"
	games[0].capture_callbacks = physical.enabled or not asymmetric.mode.is_empty()
	JavaScriptBridge.eval("window.fortressFaultActive = true")
	for frame: int in frame_count:
		if frame < asymmetric.cursor or frame < physical.cursor:
			continue
		if physical.enabled and frame == 4:
			physical.phase = "close_direct_pair"
			if not physical.close_pair(self):
				return false
			physical.phase = ""
		if physical.enabled and frame == Physical.BASE:
			if not await physical.run(self):
				return false
			continue
		if restore_pair and frame == 16 and not await mixed.wait_for_restoration(self):
			return false
		if asymmetric.is_phase(frame):
			if not await asymmetric.run(self, frame):
				return false
			if asymmetric.mode == "withheld":
				records.append(
					{ "players": count, "frames_submitted": asymmetric.cursor, "asymmetric": asymmetric.phases, "rollback_loads": games[0].loads, "callbacks": games[0].callbacks }
				)
				return true
			continue
		if timed_game != null and frame >= TimedGame.WARMUP_FRAMES:
			if not timed_game.active:
				timed_game.active = true
				JavaScriptBridge.eval("window.fortressStartPerformance()")
			_performance_row = {
				"frame": frame,
				"transport_us": 0,
				"transport_polls": 0,
				"receipt_wait_turns": 0,
				"receipt_wait_us": 0,
				"step_us": 0,
				"client_us": 0,
				"callbacks": 0,
			}
		if not await _wait(
			func() -> bool:
				for peer: Peer in peers:
					for endpoint_status: Dictionary in peer.network_status().peers.values():
						if endpoint_status.last_received_frame < frame - 1:
							return false
				return true,
			true,
		):
			return false
		if recording_pressure and frame == frame_count - 1:
			JavaScriptBridge.eval("document.body.dataset.fortressRecordingTailReady = 'true'")
			if not await _wait(
				func() -> bool:
					return JavaScriptBridge.eval("window.fortressRecordingTailStep || false"),
				true,
			):
				return false
		if not ice.mode.is_empty() and frame == Ice.FRAME:
			if not await ice.predict(self):
				return false
			if ice.mode != "healthy":
				return await ice.observe_outage(self)
		elif not _step_frame(frame):
			return false
		if frame == 0 and not await _wait_cleanup("window.fortressFirstDeliveryReady || false"):
			errors.append("prediction_barrier")
			return false
		if frame >= 3:
			if games[0].history.get(frame - 2) != _expected(frame - 2, count):
				errors.append("canonical_prefix_frame_%d" % (frame - 2))
				return false
			active_comparisons += 1
		if recording_pressure and frame == frame_count - 1:
			if not await mixed.recording_tail_barrier(self):
				return false
			break
		if frame == 0 and repeat_polls_enabled and local_index == 1:
			if not await _repeat_live_polls():
				return false
		elif not _service_batch():
			return false
		if not _performance_row.is_empty():
			_performance_samples.append(_performance_row)
			_performance_row = { }
		if timed_game != null and frame == frame_count - 1:
			timed_game.active = false
			JavaScriptBridge.eval("window.fortressStopPerformance()")
		await get_tree().create_timer(0.002).timeout
	stage = "final_confirmation"
	if not await _wait(
		func() -> bool:
			for peer: Peer in peers:
				if peer.status().confirmed_frame < frame_count - 2:
					return false
			return true,
		true,
	):
		return false
	if not _healthy(true):
		return false
	stage = "canonical_state"
	var comparisons: int = 0
	var minimum_confirmed: int = 2147483647
	for index: int in clients.size():
		minimum_confirmed = mini(minimum_confirmed, peers[index].status().confirmed_frame)
		if peers[index].status().confirmed_frame < frame_count - 2:
			if physical.enabled:
				errors.append("physical_final_confirmation")
			return false
		for frame: int in range(1, frame_count - 1):
			var expected: PackedByteArray = _expected(frame, count)
			if games[index].history.get(frame) != expected:
				if physical.enabled:
					errors.append("physical_final_prefix_%d" % frame)
				return false
			comparisons += 1
	if not _healthy(true):
		return false
	var recording: Dictionary = { }
	if mixed_enabled and not physical.enabled:
		recording = await Recording.new().run(self, count)
		if recording.is_empty() or not _healthy(true):
			return false
	if restore_pair and not mixed.check_restoration_identity(self):
		return false
	var row: Dictionary = {
		"players": count,
		"frames_submitted": frame_count,
		"minimum_confirmed": minimum_confirmed,
		"canonical_comparisons": comparisons,
		"direct": _transport_totals(),
		"rollback_loads": games[0].loads,
		"active_comparisons": active_comparisons,
		"mixed": mixed.report(self) if mixed_enabled and asymmetric.mode.is_empty() else { },
	}
	if ice.mode == "healthy":
		row["ice_confirmed"] = ice.canonical_history(self, frame_count - 2)
	if not _repeat_poll_evidence.is_empty():
		row["repeat_polls"] = _repeat_poll_evidence
	if physical.enabled:
		row["physical"] = physical.report(self)
	elif mixed_enabled:
		row["recording"] = recording
	if not asymmetric.mode.is_empty():
		row["asymmetric"] = asymmetric.phases
		row["history"] = asymmetric.history(self)
		row["callbacks"] = games[0].callbacks
	if timed_game != null:
		row["performance_samples"] = _performance_samples
	if recording_pressure:
		row["recording_tail"] = mixed.recording_tail_result(self)
	records.append(row)
	return true


func _attempt_frame(frame: int) -> Driver.StepResult:
	_update_transport_clock()
	var slot: int = memberships[0].slot(clients[0].get_player_id())
	var samples: Array[Driver.LocalInput] = []
	if asymmetric.retained_sample != frame:
		samples.append(Driver.LocalInput.new(slot, frame, PackedByteArray([_sample(frame, slot)])))
	if _performance_row.is_empty():
		return peers[0].step(transport_us, samples)
	timed_game.callback_us = 0
	timed_game.callback_count = 0
	var started: int = _ticks_usec()
	var result: Driver.StepResult = peers[0].step(transport_us, samples)
	_performance_row.step_us = _ticks_usec() - started
	_performance_row.client_us = timed_game.callback_us
	_performance_row.callbacks = timed_game.callback_count
	return result


func _step_frame(frame: int) -> bool:
	var stepped: Driver.StepResult = _attempt_frame(frame)
	if stepped.code != S.Code.OK:
		errors.append("step_%d_at_%d" % [stepped.code, frame])
		return false
	JavaScriptBridge.eval("document.body.dataset.fortressFrame = '%d'" % frame)
	return true


func _expected(frame: int, count: int) -> PackedByteArray:
	var expected: PackedByteArray = PackedByteArray()
	expected.resize(4 + 4 * count)
	expected.encode_u32(0, frame)
	for slot: int in count:
		var value: int = 0
		for previous: int in frame:
			value = (value * 33 + _sample(previous, slot)) & 0xffffffff
		expected.encode_u32(4 + 4 * slot, value)
	return expected


func _transport_totals() -> Dictionary:
	return { "sent": sent_packets, "received": received_packets }


func _direct_options() -> Direct.Options:
	var options: Direct.Options = Direct.Options.new()
	options.max_packet_bytes = 1024
	if not JavaScriptBridge.eval("window.fortressMixedDefault || false"):
		options.max_sends_per_poll = 32
		options.max_receives_per_poll = 32
	return options


func _wait(condition: Callable, use_transport: bool = false) -> bool:
	print("WEBRTC_STAGE ", stage)
	var diagnostics: Dictionary = _new_wait_diagnostics()
	var measured: bool = not _performance_row.is_empty()
	var transport_before_wait: int = _performance_row.transport_us if measured else 0
	var started: int = _ticks_usec() if measured else 0
	for attempt: int in 3000:
		for client: SDK in clients:
			client.poll()
		for mesh: SDKMesh in meshes:
			mesh.poll()
		if use_transport:
			if not _service_batch():
				return false
		if not errors.is_empty():
			return false
		if condition.call():
			if measured:
				_performance_row.receipt_wait_turns = attempt
				if attempt > 0:
					var polled_us: int = _performance_row.transport_us - transport_before_wait
					_performance_row.receipt_wait_us = _ticks_usec() - started - polled_us
			return true
		_service_wait_diagnostics(attempt, diagnostics)
		await _wait_turn()
	for peer: Peer in peers:
		print("TIMEOUT_STATUS ", peer.status().current_frame, " ", peer.status().confirmed_frame, " ", peer.status().pending_rollback_frame)
	errors.append("wait_timeout_" + stage)
	return false


func _new_wait_diagnostics() -> Dictionary:
	return { "count": 0, "next_us": _ticks_usec() + (5000000 if stage == "gameplay" else 0) }


func _service_wait_diagnostics(attempt: int, diagnostics: Dictionary) -> void:
	var now_us: int = _ticks_usec()
	if stage in ["gameplay", "final_confirmation"] and diagnostics.count < 6 and now_us >= diagnostics.next_us:
		_wait_diagnostic(attempt)
		diagnostics.count += 1
		diagnostics.next_us = now_us + 5000000


func _wait_diagnostic(attempt: int) -> void:
	var label: String = "FINAL_CONFIRMATION_STATUS " if stage == "final_confirmation" else "GAMEPLAY_WAIT_STATUS "
	for peer: Peer in peers:
		print(label, JSON.stringify(_wait_snapshot(peer, attempt)))


func _wait_snapshot(peer: Peer, attempt: int) -> Dictionary:
	var core: S.Status = peer.status()
	var endpoints: Dictionary = { }
	var network: Dictionary = peer.network_status()
	for key: String in network.peers:
		var endpoint_status: Dictionary = network.peers[key]
		var selected: Dictionary = { }
		for field: String in [
			"last_submitted_frame",
			"last_sent_frame",
			"last_received_frame",
			"last_acked_frame",
			"pending_frames",
			"last_input_progress_us",
			"peer_statuses",
			"connect_statuses",
		]:
			selected[field] = endpoint_status[field]
		selected["pending_frame_ids"] = endpoint_status.pending.keys()
		endpoints[key] = selected
	return {
		"attempt": attempt,
		"stage": stage,
		"local_index": local_index,
		"players": player_count,
		"current_frame": core.current_frame,
		"confirmed_frame": core.confirmed_frame,
		"pending_rollback_frame": core.pending_rollback_frame,
		"transport_us": 0 if transport_epoch_us == -1 else _ticks_usec() - transport_epoch_us,
		"endpoints": endpoints,
	}


func _ticks_usec() -> int:
	return Time.get_ticks_usec()


func _reset_transport_clock() -> void:
	transport_epoch_us = _ticks_usec()
	transport_us = 0


func _update_transport_clock() -> void:
	if transport_epoch_us == -1:
		_reset_transport_clock()
	transport_us = _ticks_usec() - transport_epoch_us


func _next_token(_remote_uuid: String = "") -> PackedByteArray:
	token_serial += 1
	var token: PackedByteArray = PackedByteArray()
	token.resize(16)
	token.encode_u64(0, local_index + 1)
	token.encode_u64(8, token_serial)
	return token


func _poll_tokens(peer: Peer) -> Array[PackedByteArray]:
	var tokens: Array[PackedByteArray] = []
	for remote: PackedByteArray in peer.peer_ids():
		tokens.append(_next_token())
	return tokens


## Bounded service rounds. A round that neither moved bytes nor holds queued work ends the batch,
## so an idle page does not spend its whole frame budget on repeated polls.
func _service_batch() -> bool:
	for _turn: int in SERVICE_ROUNDS:
		if not _service():
			return false
		if not _service_had_work:
			break
	return true


func _service() -> bool:
	if recording_pressure:
		pressure_service_turn += 1
		JavaScriptBridge.eval(
			"window.fortressRelayRefused = %s; window.fortressRecordingTurn = %d" % ["false" if pressure_service_turn % (5 + local_index) == 0 else "true", pressure_service_turn]
		)
	_service_had_work = false
	_update_transport_clock()
	if not _healthy():
		return false
	for index: int in clients.size():
		clients[index].poll()
		meshes[index].poll()
		if not errors.is_empty():
			return false
		for _attempt: int in 2:
			var polled: int = peers[index].poll(transport_us, _poll_tokens(peers[index]))
			if polled not in [I.Code.OK, I.Code.BACKPRESSURE] or peers[index].status().lifecycle == S.Lifecycle.TERMINATED:
				_capture_peer_failure(peers[index], index, polled)
				errors.append("peer_poll_%d" % polled)
				return false
			for event: Dictionary in peers[index].drain_events():
				if drop_enabled:
					drop_witness.observed(event)
				_service_had_work = true
				if event.kind == "sync_timeout":
					errors.append("peer_sync_timeout")
					return false
			if not peers[index].drain_transitions().is_empty():
				_service_had_work = true
			if polled == I.Code.OK:
				break
		if mixed_enabled and stage in ["recording_confirmation", "recording_capture"]:
			var recovery: Driver.StepResult = peers[index].recover(transport_us)
			if recovery.code != S.Code.OK or recovery.frame_before != recovery.frame_after:
				_capture_peer_failure(peers[index], index, recovery.code)
				errors.append("recording_service_recovery_%d" % recovery.code)
				return false
		if mixed_enabled:
			var routes: Array = mixed.routes()
			var traffic: int = sent_packets + received_packets
			if not mixed.service(self):
				return false
			# A refused packet is still traffic, so a busy route keeps the whole bounded batch.
			_service_had_work = _service_had_work or not mixed.idle() or mixed.routes() != routes \
					or sent_packets + received_packets > traffic
		else:
			var measured: bool = not _performance_row.is_empty()
			var started: int = _ticks_usec() if measured else 0
			var packets: Array[Peer.Packet] = peers[index].drain_outbox()
			if not packets.is_empty():
				_service_had_work = true
				var accepted: int = transports[index].enqueue_batch(packets)
				if accepted != 0:
					errors.append("direct_enqueue_%d" % accepted)
					return false
			var result: Direct.Result = transports[index].poll(transport_us, _next_token)
			if measured:
				_performance_row.transport_us += _ticks_usec() - started
				_performance_row.transport_polls += 1
			if result.code != 0:
				errors.append("direct_poll_%d_peer_%d" % [result.code, result.peer_code])
				return false
			sent_packets += result.sent
			received_packets += result.received
			_last_direct_poll_consumed = result.activity
			if not transports[index].idle():
				_service_had_work = true
		for event: Dictionary in peers[index].drain_events():
			_service_had_work = true
			if drop_enabled:
				drop_witness.observed(event)
		if not peers[index].drain_transitions().is_empty():
			_service_had_work = true
	if transport_us >= next_progress_us:
		Setup.publish_progress(self)
		next_progress_us = transport_us + 500000
	return _healthy()


func _observe_client(client: SDK) -> void:
	# Variant defaults match the optional payloads of the pinned SDK's different public signals.
	for signal_name: String in FAILURE_SIGNALS:
		client.connect(
			signal_name,
			func(_first: Variant = null, _second: Variant = null) -> void:
				if room_departure and signal_name == "room_left" and local_index == 2:
					room_left_seen = true
					return
				if room_departure and signal_name == "disconnected" and local_index == 2:
					return
				print("SDK_FAILURE ", signal_name, " ", _first, " ", _second)
				_record_failure(signal_name),
		)
	for signal_name: String in MEMBERSHIP_SIGNALS:
		client.connect(
			signal_name,
			func(_first: Variant = null, _second: Variant = null) -> void:
				if membership_frozen:
					if generation.armed and signal_name == "player_joined":
						return
					if history_donor_process and signal_name == "player_left" and _first is String:
						room_player_left.append(_first)
						return
					if room_departure and signal_name == "player_left" and _first is String:
						if local_index != 2:
							room_player_left.append(_first)
							return
						if process_missing:
							return
					_record_failure(signal_name),
		)


## Room departure removes the player from the room but leaves the SDK socket
## open. Poll only the signaling client: the adapter has already detached the
## mesh, so no transport or generic lifetime check may run after the fence.
func _wait_room_teardown() -> bool:
	for attempt: int in 3000:
		for client: SDK in clients:
			client.poll()
		if JavaScriptBridge.eval("window.fortressTeardownArmed || false"):
			return true
		await _wait_turn()
	errors.append("teardown_wait_timeout")
	return false


func _record_failure(signal_name: String) -> void:
	if not tearing_down:
		errors.append(signal_name)


func _healthy(final: bool = false) -> bool:
	if not errors.is_empty():
		return false
	for index: int in clients.size():
		if not clients[index].is_connected_to_server() or not clients[index].is_authenticated():
			errors.append("sdk_connection_lifetime")
			return false
		if clients[index].get_player_id() != memberships[index].local_uuid() or clients[index].get_room_id() != room_infos[index].room_id:
			errors.append("sdk_identity_lifetime")
			return false
		if physical.relay_only:
			if adapters[index].status().route != "relay" or mixed.relay.status().code != 0:
				errors.append("relay_status")
				return false
		elif adapters[index].status().route != "mesh" or transports[index].status().code != 0:
			errors.append("direct_status_%s_%d" % [adapters[index].status().route, transports[index].status().code])
			return false
		if final and peers[index].network_status().state != "running":
			errors.append("protocol_not_running")
			return false
	return true


func _capture_peer_failure(peer: Peer, index: int, polled: int) -> void:
	if peer_failures.size() >= 8:
		return
	var status: S.Status = peer.status()
	var events: Array[Dictionary] = []
	var drained: Array[Dictionary] = peer.drain_events()
	for event: Dictionary in drained.slice(maxi(0, drained.size() - 16)):
		var selected: Dictionary = { }
		for field: String in ["kind", "reason", "frame"]:
			if event.has(field) and typeof(event[field]) in [TYPE_INT, TYPE_BOOL, TYPE_STRING]:
				selected[field] = String(event[field]).left(128) if typeof(event[field]) == TYPE_STRING else event[field]
		events.append(selected)
	var barriers: Array[Dictionary] = []
	for remote: PackedByteArray in peer.peer_ids():
		var barrier: RefCounted = peer._drops.barrier(remote.hex_encode())
		if barrier == null:
			continue
		var answers: Array[Dictionary] = []
		for answer: Dictionary in barrier.answers.values():
			var selected: Dictionary = { }
			for field: String in ["cut", "bound", "available_through"]:
				if answer.has(field):
					selected[field] = int(answer[field])
			answers.append(selected)
		barriers.append(
			{
				"cut": barrier.cut,
				"lower": barrier.lower,
				"upper": barrier.upper,
				"available_through": barrier.available_through,
				"state": barrier.state,
				"role": barrier.role,
				"certified": barrier.certified,
				"answers": answers,
				"certificates": barrier.certificates.size(),
			}
		)
	peer_failures.append(
		{
			"index": index,
			"stage": stage,
			"poll_code": polled,
			"reason": status.reason,
			"current_frame": status.current_frame,
			"confirmed_frame": status.confirmed_frame,
			"pending_rollback_frame": status.pending_rollback_frame,
			"events": events,
			"barriers": barriers,
		}
	)


func _sample(frame: int, slot: int) -> int:
	return 0 if asymmetric.mode == "neutral" else (frame * 17 + slot * 31 + 1) & 255


## Observe the production adapter's receive boundary, including duplicate calls.
func observe_repeat_input(attributed_peer_id: int, packet: PackedByteArray, code: int) -> void:
	if _capture_repeat_input and _repeat_admitted.size() < 2:
		_repeat_admitted.append({ "sender": memberships[0].uuid_for_peer_id(attributed_peer_id), "payload": packet.hex_encode(), "code": code })


## The sender cannot step frame one until this peer has sent its own first input.
func _repeat_live_polls() -> bool:
	if not await _wait_passive(
		func() -> bool:
			return JavaScriptBridge.eval("typeof window.fortressReleaseLiveInput === 'function'"),
		3000000,
	):
		errors.append("repeated_poll_live_input_missing")
		return false
	if not JavaScriptBridge.eval("window.fortressReleaseLiveInput()"):
		errors.append("repeated_poll_live_input_release")
		return false
	var game_state: PackedByteArray = games[0].bytes()
	var loads: int = games[0].loads
	var frame: int = peers[0].status().current_frame
	var sent: Array[int] = []
	var received: Array[int] = []
	var consumed: Array[int] = []
	var controls: Direct.Options = _direct_options()
	_capture_repeat_input = true
	for _turn: int in 3:
		var previous_sent: int = sent_packets
		var previous_received: int = received_packets
		if not _service():
			_capture_repeat_input = false
			return false
		sent.append(sent_packets - previous_sent)
		received.append(received_packets - previous_received)
		consumed.append(_last_direct_poll_consumed)
		var queue: Dictionary = transports[0].status()
		if (
			(
				sent.back() > controls.max_sends_per_poll or consumed.back() > controls.max_receives_per_poll \
						or queue.pending_packets > controls.max_pending_packets
				or queue.pending_bytes > controls.max_pending_bytes
			) \
					or queue.received_packets > 1
			or queue.received_bytes > controls.max_packet_bytes
		):
			_capture_repeat_input = false
			errors.append("repeated_live_poll_budget")
			return false
	_capture_repeat_input = false
	if game_state != games[0].bytes() or frame != peers[0].status().current_frame or loads != games[0].loads:
		errors.append("repeated_live_poll_gameplay")
		return false
	_repeat_poll_evidence.merge({ "frame": frame, "sent": sent, "received": received, "consumed": consumed, "admitted": _repeat_admitted })
	return true


func _repeat_closed_polls() -> void:
	if not await _wait_passive(
		func() -> bool:
			return JavaScriptBridge.eval("window.fortressPollTeardownClosed()"),
		3000000,
	):
		errors.append("repeated_poll_physical_teardown")
		return
	var peer: Peer = peers[0]
	var before: S.Status = peer.status()
	var network: Dictionary = peer.network_status()
	var game_state: PackedByteArray = games[0].bytes()
	var history: Dictionary = games[0].history.duplicate(true)
	var loads: int = games[0].loads
	var rejected: int = transports[0].status().rejected
	if not JavaScriptBridge.eval("window.fortressReplayClosedInput?.() || false"):
		errors.append("repeated_poll_late_input")
		return
	var codes: Array[int] = []
	for turn: int in 3:
		clients[0].poll()
		meshes[0].poll()
		_update_transport_clock()
		var result: Direct.Result = transports[0].poll(transport_us, _next_token)
		var queue: Dictionary = transports[0].status()
		codes.append(result.code)
		if (
			(
				result.code != Direct.Code.WRONG_STATE or result.sent != 0 or result.received != 0 or result.activity != 0 \
						or queue.pending_packets != 0
				or queue.pending_bytes != 0 or queue.received_packets != 0 or queue.received_bytes != 0
			) \
					or queue.rejected != rejected
			or meshes[0].get_multiplayer_peer() != null or adapters[0].status().route != "unconfigured"
		) \
				or clients[0].is_connected_to_server():
			errors.append("repeated_poll_closed_turn_%d_code_%d" % [turn, result.code])
			return
	var after: S.Status = peer.status()
	if (
		(
			before.current_frame != after.current_frame or before.confirmed_frame != after.confirmed_frame \
					or before.pending_rollback_frame != after.pending_rollback_frame
			or before.lifecycle != after.lifecycle
		) \
				or network != peer.network_status()
		or game_state != games[0].bytes() or history != games[0].history or loads != games[0].loads
	):
		errors.append("repeated_poll_closed_gameplay")
		return
	_repeat_poll_evidence["closed_codes"] = codes


func _cleanup(check_closed_polls: bool) -> void:
	tearing_down = true
	mixed.detach()
	for direct: Direct in transports:
		direct.detach()
	for adapter: Adapter in adapters:
		adapter.detach()
	for client: SDK in clients:
		client.close()
	generation.close()
	# Keep the detached objects alive until the closed-channel control has polled them.
	if check_closed_polls:
		await _repeat_closed_polls()
	for mesh: SDKMesh in meshes:
		mesh.free()
	for client: SDK in clients:
		client.free()
	clients.clear()
	infos.clear()
	lobby_ready.clear()
	room_infos.clear()
	adapters.clear()
	meshes.clear()
	memberships.clear()
	peers.clear()
	transports.clear()
	games.clear()
