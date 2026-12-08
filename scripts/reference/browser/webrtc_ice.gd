extends RefCounted

# gdlint: disable=max-returns
const Direct = preload("res://addons/fortress_rollback/transport/signalfish_webrtc.gd")
const Peer = preload("res://addons/fortress_rollback/core/peer_session.gd")
const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
const S = preload("res://addons/fortress_rollback/core/session_types.gd")
const I = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")

const FRAME: int = 7
var mode: String = ""
var _held: Array[Peer.Packet] = []
var _held_bytes: int = 0
var _first_refusal: Dictionary = { }
var _pending_enqueue_refusal: Array[Dictionary] = []
var _enqueue_observations: int = 0
var _enqueue_observed_bytes: int = 0
var _peak_queue: Dictionary = { "pending_packets": 0, "pending_bytes": 0, "received_packets": 0, "received_bytes": 0 }


func predict(host: Node) -> bool:
	var peer: Peer = host.peers[0]
	if not await host._wait(
		func() -> bool:
			return peer.status().confirmed_frame == FRAME - 1,
		true,
	):
		return false
	var recovered: Driver.StepResult = peer.recover(host.transport_us)
	if recovered.code != S.Code.OK or host.games[0].bytes() != host._expected(FRAME, 2):
		host.errors.append("ice_prefix_before_prediction")
		return false
	if not host._step_frame(FRAME) or host.games[0].bytes() == host._expected(FRAME + 1, 2):
		host.errors.append("ice_prediction_missing")
		return false
	_publish("IcePredicted", _state(host))
	if not await host._wait_passive(
		func() -> bool:
			return JavaScriptBridge.eval("window.fortressIceDeliver === true"),
		1000000,
	):
		host.errors.append("ice_prediction_delivery_deadline")
		return false
	if not await host._wait(
		func() -> bool:
			return peer.status().pending_rollback_frame == FRAME,
		true,
	):
		return false
	_publish("IcePending", _state(host))
	if not await host._wait_passive(
		func() -> bool:
			return JavaScriptBridge.eval("window.fortressIceContinue === true"),
		1000000,
	):
		host.errors.append("ice_action_deadline")
		return false
	return true


func observe_outage(host: Node) -> bool:
	var peer: Peer = host.peers[0]
	var direct: Direct = host.transports[0]
	var options: Direct.Options = host._direct_options()
	var before: Array[String] = canonical_history(host, FRAME)
	var terminal: Dictionary = { }
	var started_us: int = host._ticks_usec()
	while host._ticks_usec() - started_us < 20000000:
		host.clients[0].poll()
		host.meshes[0].poll()
		var previous_poll_us: int = host.transport_us
		host._update_transport_clock()
		if not host.errors.is_empty() or not host.clients[0].is_connected_to_server() or not host.clients[0].is_authenticated():
			host.errors.append("ice_signaling_lifetime")
			return false
		var polled: int = peer.poll(host.transport_us, host._poll_tokens(peer))
		if peer.status().lifecycle == S.Lifecycle.TERMINATED:
			terminal = _snapshot(host, polled)
			terminal["previous_poll_us"] = previous_poll_us
			terminal["last_recv_us"] = peer.network_status().peers.values()[0].last_recv_us
			var events: Array[Dictionary] = peer.drain_events()
			for event: Dictionary in events:
				if event.kind == "disconnected" and event.reason == "timeout":
					terminal["cause"] = { "kind": event.kind, "reason": event.reason }
					break
			if not terminal.has("cause"):
				host.errors.append("ice_terminal_without_expiry")
				return false
			break
		if polled not in [I.Code.OK, I.Code.BACKPRESSURE] or not _service(host, direct, options):
			host.errors.append("ice_transport_service")
			return false
		await host._wait_turn()
	if terminal.is_empty():
		host.errors.append("ice_outage_gameplay_deadline")
		return false
	if canonical_history(host, FRAME) != before or peer.status().current_frame != FRAME + 1:
		host.errors.append("ice_confirmed_prefix")
		return false
	var retained: Array[Dictionary] = _packets(_held)
	if retained != _pending_enqueue_refusal:
		host.errors.append("ice_retained_batch_changed")
		return false
	host.records.append(
		{
			"before": before,
			"terminal": terminal,
			"first_refusal": _first_refusal,
			"retained": retained,
			"retained_bytes": _held_bytes,
			"queue_peaks": _peak_queue,
			"enqueue_observations": _enqueue_observations,
		}
	)
	_publish("IceTerminal", terminal)
	return true


func _service(host: Node, direct: Direct, options: Direct.Options) -> bool:
	var batch: Array[Peer.Packet] = host.peers[0].drain_outbox()
	for packet: Peer.Packet in batch:
		_held_bytes += packet.bytes.size()
		_held.append(packet)
	if _held.size() > options.max_pending_packets or _held_bytes > options.max_pending_bytes:
		return false
	if not _held.is_empty():
		var offered: Array[Dictionary] = []
		if not _pending_enqueue_refusal.is_empty():
			offered = _packets(_held)
			if offered.slice(0, _pending_enqueue_refusal.size()) != _pending_enqueue_refusal:
				return false
		var accepted: int = direct.enqueue_batch(_held)
		if accepted == Direct.Code.OK:
			if not _sample_queue(direct, options):
				return false
			if not _pending_enqueue_refusal.is_empty() and not _observe_enqueue(host, options, accepted, offered):
				return false
			_pending_enqueue_refusal = []
			_held.clear()
			_held_bytes = 0
		elif accepted not in [Direct.Code.WRONG_STATE, Direct.Code.BACKPRESSURE]:
			return false
		else:
			if offered.is_empty():
				offered = _packets(_held)
			if offered != _pending_enqueue_refusal and not _observe_enqueue(host, options, accepted, offered):
				return false
			_pending_enqueue_refusal = offered
			if _first_refusal.is_empty():
				_first_refusal = _snapshot(host, accepted)
				_first_refusal["operation"] = "enqueue"
				_publish("IceRefusal", _first_refusal)
	var result: Direct.Result = direct.poll(host.transport_us, host._next_token)
	if result.code not in [Direct.Code.OK, Direct.Code.WRONG_STATE, Direct.Code.BACKPRESSURE]:
		return false
	if result.code != Direct.Code.OK and _first_refusal.is_empty():
		_first_refusal = _snapshot(host, result.code)
		_first_refusal["operation"] = "poll"
		_publish("IceRefusal", _first_refusal)
	return _sample_queue(direct, options) and result.sent <= options.max_sends_per_poll and result.activity <= options.max_receives_per_poll


func _sample_queue(direct: Direct, options: Direct.Options) -> bool:
	var queue: Dictionary = direct.status()
	for key: String in _peak_queue:
		_peak_queue[key] = maxi(_peak_queue[key], queue[key])
	return (
		queue.pending_packets <= options.max_pending_packets and queue.pending_bytes <= options.max_pending_bytes \
				and queue.received_packets <= 1
		and queue.received_bytes <= options.max_packet_bytes
	)


func _observe_enqueue(host: Node, options: Direct.Options, code: int, packets: Array[Dictionary]) -> bool:
	if _enqueue_observations >= options.max_pending_packets or _enqueue_observed_bytes + _held_bytes > options.max_pending_bytes:
		return false
	_publish("IceEnqueue%d" % _enqueue_observations, { "code": code, "packets": packets, "transport_us": host.transport_us })
	_enqueue_observations += 1
	_enqueue_observed_bytes += _held_bytes
	return true


func _packets(batch: Array[Peer.Packet]) -> Array[Dictionary]:
	var packets: Array[Dictionary] = []
	for packet: Peer.Packet in batch:
		packets.append({ "to": packet.to.hex_encode(), "bytes": packet.bytes.hex_encode() })
	return packets


func canonical_history(host: Node, last_boundary: int) -> Array[String]:
	var prefix: Array[String] = []
	for boundary: int in range(1, last_boundary + 1):
		var actual: PackedByteArray = host.games[0].history[boundary]
		prefix.append(actual.hex_encode())
	return prefix


func _state(host: Node) -> Dictionary:
	var status: S.Status = host.peers[0].status()
	return {
		"uuid": host.local_uuid,
		"current": status.current_frame,
		"confirmed": status.confirmed_frame,
		"pending": status.pending_rollback_frame,
		"prefix": canonical_history(host, FRAME),
		"state": host.games[0].bytes().hex_encode(),
	}


func _snapshot(host: Node, code: int) -> Dictionary:
	var status: S.Status = host.peers[0].status()
	var result: Dictionary = _state(host)
	result.merge({ "code": code, "reason": status.reason, "transport_us": host.transport_us })
	return result


func _publish(key: String, row: Dictionary) -> void:
	JavaScriptBridge.eval("window.fortressIceRecord(" + JSON.stringify(key) + ", " + JSON.stringify(row) + ")")
