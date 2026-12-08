extends RefCounted

# gdlint: disable=max-returns
const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
const S = preload("res://addons/fortress_rollback/core/session_types.gd")
const Relay = preload("res://addons/fortress_rollback/transport/signalfish_relay.gd")
const Peer = preload("res://addons/fortress_rollback/core/peer_session.gd")
const BASE: int = 8
const LIMIT: int = 13
const SENDER_QUEUE_PACKETS: int = 2
const SENDER_FRAMES: int = SENDER_QUEUE_PACKETS + 1

var enabled: bool = false
var relay_only: bool = false
var active: bool = false
var period: String = "downstream"
var phase: String = ""
var cursor: int = 0
var first: Dictionary = { }
var held: Dictionary = { }
var recovered: Dictionary = { }
var sender_after: Dictionary = { }
var observed: Array[Dictionary] = []
var poll_ordinal: int = 0
var caller_before: Array[int] = []
var offered_size: Array[int] = []
var inbox_before: Array[int] = []
var sender_offer: Array[String] = []
var sender_pending_before: int = 0


class ObservedRelay extends Relay:
	var poll_code: int = Relay.Code.OK
	var poll_received: int = 0
	var receive_blocked: bool = false
	var send_capacity_blocked: bool = false
	var send_blocked_at: int = 0
	var head: String = ""
	var send_size: int = 0


	func poll(now_us: int, next_token_factory: Callable = Callable()) -> Relay.Result:
		var result: Relay.Result = super.poll(now_us, next_token_factory)
		poll_code = result.code
		poll_received = result.received
		receive_blocked = result.receive_blocked
		send_capacity_blocked = result.send_capacity_blocked
		send_blocked_at = result.send_blocked_at
		# The capacity check leaves this exact head in place when the poll returns.
		var envelope: PackedByteArray = PackedByteArray() if _pending.is_empty() else _pending[0].envelope
		head = envelope.hex_encode()
		send_size = 0 if envelope.is_empty() else envelope.size() + _wire_overhead
		return result


func close_pair(host: Node) -> bool:
	if relay_only or host.local_index != 0:
		return true
	var remote: String = JavaScriptBridge.eval("window.fortressPhysicalRemote || ''")
	var id: int = host.memberships[0].uuid_to_peer_id(remote)
	var mesh: Object = host.meshes[0].get_multiplayer_peer()
	if not mesh.has_peer(id):
		host.errors.append("physical_route_pair_missing")
		return false
	mesh.get_peer(id).channels[2].close()
	return true


func _received(peer: Peer, frame: int) -> bool:
	for remote: Dictionary in peer.network_status().peers.values():
		if remote.last_received_frame < frame:
			return false
	return true


func run(host: Node) -> bool:
	phase = "await_downstream_prefix"
	var peer: Peer = host.peers[0]
	if not await host._wait(
		func() -> bool:
			return _received(peer, BASE - 1),
		true,
	):
		return false
	phase = "recover_downstream_prefix"
	var before: Driver.StepResult = peer.recover(host.transport_us)
	if before.code != S.Code.OK or not _canonical(host, BASE):
		host.errors.append("physical_original_prefix_before")
		return false
	first = _snapshot(host, peer.status().confirmed_frame + 1)
	active = true
	JavaScriptBridge.eval("document.body.dataset.fortressPhysicalIdentity = " + JSON.stringify(JSON.stringify(first.identity)))
	_mark("Ready")
	var predicts: bool = host.local_index == 0
	if predicts:
		phase = "await_prediction"
		if not await host._wait_passive(
			func() -> bool:
				return _command("Predict"),
			3000000,
		):
			host.errors.append("physical_predict_timeout")
			return false
		phase = "predict"
		if not host._step_frame(BASE) or host.games[0].bytes() == host._expected(BASE + 1, host.player_count):
			host.errors.append("physical_prediction_missing")
			return false
		_mark("Predicted")
	phase = "await_downstream_start"
	if not await host._wait_passive(
		func() -> bool:
			return _command("Go"),
		3000000,
	):
		host.errors.append("physical_downstream_start_timeout")
		return false
	phase = "start_downstream"
	if not predicts and not host._step_frame(BASE):
		return false
	phase = "await_downstream_live"
	if not await host._wait(
		func() -> bool:
			return _command("Live"),
		true,
	):
		return false
	phase = "hold_downstream"
	for frame: int in range(BASE + 1, LIMIT):
		if not host._step_frame(frame) or not host._service_batch():
			return false
		await host._wait_turn()
	var during: Driver.StepResult = peer.recover(host.transport_us)
	if during.code != S.Code.OK or during.frame_before != LIMIT or during.frame_after != LIMIT:
		host.errors.append("physical_hold_recovery")
		return false
	held = _snapshot(host, peer.status().confirmed_frame + 1)
	_mark("Held")
	phase = "await_downstream_release"
	if not await host._wait(
		func() -> bool:
			return _command("Release"),
		true,
	):
		return false
	phase = "recover_downstream"
	if not await host._wait(
		func() -> bool:
			return _received(peer, LIMIT - 1) and (not predicts or peer.status().confirmed_frame >= BASE),
		true,
	):
		return false
	var correction: Driver.StepResult = peer.recover(host.transport_us)
	if correction.code != S.Code.OK or correction.frame_before != LIMIT or correction.frame_after != LIMIT or not _canonical(host, LIMIT):
		host.errors.append("physical_original_prefix_after")
		return false
	recovered = _snapshot(host, peer.status().confirmed_frame + 1)
	if first.identity != held.identity or first.identity != recovered.identity:
		host.errors.append("physical_frozen_identity_changed")
		return false
	cursor = LIMIT
	if _command("SenderCase") and not await _sender_case(host):
		return false
	active = false
	phase = ""
	_mark("Done")
	return true


func _sender_case(host: Node) -> bool:
	var peer: Peer = host.peers[0]
	period = "sender"
	phase = "await_sender_start"
	_mark("SenderReady")
	if not await host._wait_passive(
		func() -> bool:
			return _command("SenderGo"),
		3000000,
	):
		host.errors.append("physical_sender_start_timeout")
		return false
	phase = "start_sender"
	for frame: int in range(LIMIT, LIMIT + SENDER_FRAMES):
		if not host._step_frame(frame) or not host._service_batch():
			return false
	phase = "await_sender_release"
	if not await host._wait(
		func() -> bool:
			return _command("SenderRelease"),
		true,
	):
		return false
	phase = "recover_sender"
	if not await host._wait(
		func() -> bool:
			return (peer.status().confirmed_frame >= LIMIT + SENDER_FRAMES - 1 and host.mixed.relay.status().pending_packets == 0 and not host.mixed.has_pending()),
		true,
	):
		return false
	var correction: Driver.StepResult = peer.recover(host.transport_us)
	if correction.code != S.Code.OK or not _canonical(host, LIMIT + SENDER_FRAMES):
		host.errors.append("physical_sender_original_prefix")
		return false
	sender_after = _snapshot(host, LIMIT + SENDER_FRAMES)
	cursor = LIMIT + SENDER_FRAMES
	return true


func before_enqueue(workload: Object, offered: Array[Peer.Packet], local_index: int) -> void:
	caller_before = _caller_queue(workload.pending)
	offered_size = _caller_queue(offered)
	var queue: Dictionary = workload.relay.status()
	inbox_before = [queue.received_packets, queue.received_bytes]
	if period == "sender" and local_index == 1:
		sender_pending_before = queue.pending_packets
		sender_offer = []
		for packet: Peer.Packet in workload.pending:
			sender_offer.append(packet.bytes.hex_encode())


func poll_observed(host: Node, result: Relay.Result, enqueue_code: int) -> void:
	var relay: ObservedRelay = host.mixed.relay
	var fallback: Dictionary = { } if relay_only else host.mixed.fallback.status()
	var queue: Dictionary = relay.status()
	var sample: Dictionary = {
		"period": period,
		"released": _command("SenderRelease" if period == "sender" else "Release"),
		"caller_before": caller_before,
		"inbox_before": inbox_before,
		"caller": _caller_queue(host.mixed.pending),
		"relay_out": [queue.pending_packets, queue.pending_bytes],
		"offered": offered_size,
		"relay_in": [queue.received_packets, queue.received_bytes],
		"coordinator": [fallback.get("pending_packets", 0), fallback.get("pending_bytes", 0)],
		"routes": fallback.get("relay_peers", []),
		"buffered": host.clients[0].transport.get_buffered_amount(),
		"code": result.code,
		"enqueue_code": enqueue_code,
		"relay_code": relay.poll_code,
		"relay_sent": relay._sent,
		"relay_received": relay.poll_received,
		"head": relay.head,
		"send_size": relay.send_size,
		"receive_blocked": relay.receive_blocked,
		"send_blocked_at": relay.send_blocked_at if relay.send_capacity_blocked else null,
		"wire_overhead": relay._wire_overhead,
		"socket_budget": relay._web_socket_budget,
	}
	if period == "sender" and host.local_index == 1:
		sample["sender_offer"] = sender_offer
		sample["sender_pending_before"] = sender_pending_before
		if enqueue_code == Relay.Code.BACKPRESSURE and relay.send_capacity_blocked and relay.send_blocked_at >= 0:
			_mark("SenderRefused")
	poll_ordinal += 1
	if relay._sent == 0 and not observed.is_empty() and sample == observed[-1].sample:
		observed[-1].last = poll_ordinal
	elif observed.size() < 512:
		observed.append({ "first": poll_ordinal, "last": poll_ordinal, "sample": sample })
	else:
		host.errors.append("physical_ownership_capture_overflow")


func _caller_queue(pending: Array[Peer.Packet]) -> Array[int]:
	var bytes: int = 0
	for packet: Peer.Packet in pending:
		bytes += packet.bytes.size()
	return [pending.size(), bytes]


func report(host: Node) -> Dictionary:
	return {
		"first": first,
		"held": held,
		"recovered": recovered,
		"end_identity": host.mixed._room_identity(host),
		"sender_after": sender_after,
		"observed": observed,
		"polls": poll_ordinal,
		"history": _history(host, host.frame_count - 2),
		"callbacks": host.games[0].callbacks,
	}


func _canonical(host: Node, limit: int) -> bool:
	for boundary: int in range(1, limit + 1):
		if host.games[0].history.get(boundary) != host._expected(boundary, host.player_count):
			return false
	return true


func _snapshot(host: Node, limit: int) -> Dictionary:
	var status: S.Status = host.peers[0].status()
	return {
		"current": status.current_frame,
		"confirmed": status.confirmed_frame,
		"loads": host.games[0].loads,
		"state": host.games[0].bytes().hex_encode(),
		"prefix": _history(host, limit),
		"identity": host.mixed._room_identity(host),
		"slot": host.memberships[0].slot(host.local_uuid),
	}


func _history(host: Node, limit: int) -> Array[String]:
	var prefix: Array[String] = []
	for boundary: int in range(1, limit + 1):
		var value: PackedByteArray = host.games[0].history[boundary]
		prefix.append(value.hex_encode())
	return prefix


func _mark(key: String) -> void:
	JavaScriptBridge.eval("document.body.dataset.fortressPhysical%s = 'true'" % key)


func _command(key: String) -> bool:
	return JavaScriptBridge.eval("window.fortressPhysical%s === true" % key)
