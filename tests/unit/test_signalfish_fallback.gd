extends RefCounted

# Value: protects=owned per-peer fallback and lifetime fences; fails_when=refused direct work is lost, reordered or sent after teardown; seam=production adapters
const F = preload("res://addons/fortress_rollback/transport/signalfish_fallback.gd")
const D = preload("res://tests/unit/test_signalfish_webrtc.gd")
const R = preload("res://tests/unit/test_signalfish_relay.gd")
const M = preload("res://tests/unit/test_signalfish_membership.gd")
const A = preload("res://addons/fortress_rollback/transport/signalfish_adapter.gd")
const Direct = preload("res://addons/fortress_rollback/transport/signalfish_webrtc.gd")
const Relay = preload("res://addons/fortress_rollback/transport/signalfish_relay.gd")
const P = preload("res://addons/fortress_rollback/core/peer_session.gd")
const E = preload("res://addons/fortress_rollback/transport/signalfish_relay_envelope.gd")


func cases() -> PackedStringArray:
	return PackedStringArray(
		[
			"overlap",
			"unready",
			"busy",
			"atomic",
			"clock",
			"relay_plan",
			"plan_fence",
			"room_fence",
			"reentry",
			"fatal_relay",
			"fairness",
			"restore",
			"readiness_gap",
			"restoration_headroom",
			"transport_replacement",
			"timer_recovery",
			"routing_lifetime",
			"untried_tail",
			"restore_with_other_relay_backlog",
			"replacement_grace",
			"mixed_fifo",
			"replan_capacity",
		]
	)


func run_case(name: String, context: RefCounted) -> void:
	if name in ["routing_lifetime", "untried_tail"]:
		if name == "routing_lifetime":
			_routing_lifetime(context)
		else:
			_untried_tail(context)
		context.finish()
		return
	var fixture: Dictionary = build(
		context,
		name in ["fairness", "restore_with_other_relay_backlog"],
		0 if name == "mixed_fifo" else 10,
		2 if name == "restore_with_other_relay_backlog" else -1,
		10 if name == "replacement_grace" else 0,
	)
	match name:
		"overlap":
			context.equal(fixture.relay.poll(0).code, F.Code.OK, "relay serviceable during mesh plan")
		"unready", "busy", "clock":
			_pressure(context, fixture, name)
		"fairness":
			fixture.mesh.transport.connected = false
			var queued: Array[P.Packet] = [packet(fixture, 7), P.Packet.new(fixture.membership.identity(M.W), PackedByteArray([8]))]
			context.equal((fixture.fallback as F).enqueue_batch(queued), F.Code.OK, "own mixed peers at minimum budget")
			for now: int in 3:
				fixture.fallback.poll(now)
			context.equal(fixture.mesh.transport.sent, [PackedByteArray([8])], "blocked head cannot starve healthy peer")
			context.equal(fixture.fallback.status().pending_packets, 1, "blocked peer remains retained")
		"restore":
			_restore(context, fixture)
		"readiness_gap":
			_readiness_gap(context, fixture)
		"restoration_headroom":
			_restoration_headroom(context, fixture)
		"restore_with_other_relay_backlog":
			_restore_with_other_relay_backlog(context, fixture)
		"replacement_grace":
			_replacement_grace(context, fixture)
		"mixed_fifo":
			_mixed_fifo(context, fixture)
		"replan_capacity":
			_replan_capacity(context, fixture)
		"transport_replacement":
			(fixture.fallback as F).enqueue_batch([packet(fixture, 9)])
			fixture.mesh.transport = SelectiveTransport.new()
			context.equal(fixture.fallback.poll(0).code, F.Code.WRONG_STATE, "replacement transport fails coordinator lifetime")
			context.equal(fixture.fallback.poll(10).code, F.Code.WRONG_STATE, "transport failure cannot become relay fallback")
			context.equal(fixture.client.sent.size(), 0, "lifetime failure never publishes relay output")
			context.equal(fixture.fallback.status().pending_packets, 1, "fenced caller output retained")
		"timer_recovery":
			_timer_recovery(context, fixture)
		"atomic":
			_atomic(context, fixture)
		"relay_plan", "plan_fence", "room_fence":
			_fences(context, fixture, name)
		"reentry":
			fixture.mesh.transport.on_poll = fixture.fallback.detach
			(fixture.fallback as F).enqueue_batch([packet(fixture, 9)])
			context.equal(fixture.fallback.poll(0).code, F.Code.WRONG_STATE, "callback detach latched")
			context.equal(fixture.mesh.transport.sent.size() + fixture.client.sent.size(), 0, "callback detach sends nothing")
			context.equal(fixture.fallback.status().pending_packets, 0, "callback detach releases coordinator output")
			context.equal(fixture.direct.status().pending_packets, 0, "callback detach releases direct output")
			context.equal(fixture.client.get_signal_connection_list("game_data_binary_received").size(), 0, "callback detach releases relay observer")
		"fatal_relay":
			var envelope: PackedByteArray = E.encode(fixture.membership.handshake_message().session_id, M.V, M.U, PackedByteArray([1]))
			for _index: int in 3:
				fixture.client.game_data_binary_received.emit(M.V, 1, envelope)
			context.equal((fixture.fallback as F).enqueue_batch([packet(fixture, 9)]), F.Code.RECEIVE_OVERFLOW, "relay failure fences direct output")
			context.equal(fixture.fallback.poll(0).code, F.Code.RECEIVE_OVERFLOW, "relay overflow terminal")
	destroy(fixture)
	context.finish()


func build(context: RefCounted, three_peers: bool = false, grace: int = 10, route_budget: int = -1, silence_us: int = 0) -> Dictionary:
	var helper: RefCounted = M.new()
	var roster: PackedStringArray = PackedStringArray([M.U, M.V, M.W]) if three_peers else PackedStringArray([M.U, M.V])
	var membership: RefCounted = helper._membership(context, M.U, roster)
	var peer: P = helper._peer(context, membership)
	var client: R.Client = R.Client.new()
	var mesh: D.FakeMesh = D.FakeMesh.new()
	mesh.transport = SelectiveTransport.new()
	var adapter: A = A.new()
	context.equal(adapter.attach(client, mesh, membership), OK, "attach mesh plan")
	var plan: M.Plan = M.Plan.new()
	if three_peers:
		plan.data.peers.append({ "player_id": M.W, "initiate": false })
	client.session_plan.emit(plan)
	var config: R.SDKConfig = R.SDKConfig.new()
	var info: R.Info = R.Info.new()
	var relay_options: Relay.Options = Relay.Options.new()
	relay_options.max_packet_bytes = 512
	relay_options.max_pending_packets = 2
	relay_options.max_received_packets = 2
	relay_options.max_sends_per_poll = 1
	relay_options.max_receives_per_poll = 1
	var relay: Relay = Relay.new()
	context.equal(relay.configure(client, config, info, membership, adapter, peer, relay_options), F.Code.OK, "standby binary relay")
	var direct_options: Direct.Options = Direct.Options.new()
	direct_options.max_packet_bytes = 512
	direct_options.max_pending_packets = 2
	direct_options.max_sends_per_poll = 1
	var direct: Direct = Direct.new()
	context.equal(direct.configure(mesh, membership, adapter, peer, direct_options), F.Code.OK, "direct configured")
	var options: F.Options = F.Options.new()
	options.fallback_after_us = grace
	options.max_pending_packets = 2
	options.max_pending_bytes = 512
	options.max_routes_per_poll = route_budget if route_budget > 0 else (1 if three_peers else 2)
	options.restore_after_us = 5
	options.direct_silence_us = silence_us
	var fallback: F = F.new()
	context.equal(fallback.configure(direct, relay, membership, adapter, peer, options), F.Code.OK, "coordinator configured")
	return {
		"fallback": fallback,
		"direct": direct,
		"relay": relay,
		"membership": membership,
		"peer": peer,
		"client": client,
		"mesh": mesh,
		"adapter": adapter,
		"config": config,
		"info": info,
	}


func destroy(fixture: Dictionary) -> void:
	fixture.fallback.detach()
	fixture.direct.detach()
	fixture.relay.detach()
	fixture.adapter.detach()
	fixture.client.free()
	fixture.mesh.free()


func packet(fixture: Dictionary, value: int) -> P.Packet:
	return P.Packet.new(fixture.membership.identity(M.V), PackedByteArray([value]))


func _pressure(context: RefCounted, fixture: Dictionary, name: String) -> void:
	fixture.mesh.transport.connected = name != "unready" and name != "clock"
	fixture.mesh.transport.busy = name == "busy"
	var packets: Array[P.Packet] = [packet(fixture, 11), packet(fixture, 22)]
	context.equal((fixture.fallback as F).enqueue_batch(packets), F.Code.OK, "own batch")
	packets[0].bytes[0] = 99
	packets[1].to[0] ^= 1
	var start: int = 9223372036854775797 if name == "clock" else 0
	context.equal(fixture.fallback.poll(start).code, F.Code.BACKPRESSURE, "direct refusal retains work")
	context.equal(fixture.fallback.status().pending_packets, 2, "both packets remain coordinator owned")
	context.equal(fixture.direct.status().pending_packets, 0, "direct retry ownership reclaimed")
	context.equal(fixture.fallback.poll(start + 9).sent, 0, "no early relay")
	fixture.client.busy = true
	context.equal(fixture.fallback.poll(start + 10).code, F.Code.BACKPRESSURE, "relay busy retains work after exact deadline")
	context.equal(fixture.fallback.status().relay_peers, [M.V], "fallback selects frozen peer")
	context.equal(fixture.relay.status().pending_packets, 2, "relay owns original FIFO")
	fixture.client.busy = false
	fixture.mesh.transport.connected = true
	fixture.mesh.transport.busy = false
	context.equal(fixture.fallback.poll(start + 10).sent, 1, "retained head sends")
	context.equal(fixture.fallback.poll(start + 10).sent, 1, "retained tail sends")
	context.equal(fixture.mesh.transport.sent.size(), 0, "relay selection remains stable after direct recovers")
	context.equal(E.decode(fixture.client.sent[0], 512).payload, PackedByteArray([11]), "original first bytes")
	context.equal(E.decode(fixture.client.sent[1], 512).payload, PackedByteArray([22]), "original FIFO tail")
	context.equal(fixture.fallback.poll(start + 9).code, F.Code.INVALID_ARGUMENT, "backward clock refused")


func _atomic(context: RefCounted, fixture: Dictionary) -> void:
	var packets: Array[P.Packet] = [packet(fixture, 1), P.Packet.new(PackedByteArray([1]), PackedByteArray([2]))]
	context.equal((fixture.fallback as F).enqueue_batch(packets), F.Code.WRONG_SOURCE, "invalid member refuses entire batch")
	context.equal(fixture.fallback.status().pending_packets, 0, "no partial ownership")
	var oversized: Array[P.Packet] = [packet(fixture, 1), packet(fixture, 2), packet(fixture, 3)]
	context.equal((fixture.fallback as F).enqueue_batch(oversized), F.Code.TOO_LARGE, "even an empty coordinator cannot own three packets")
	context.equal(fixture.fallback.status().pending_packets, 0, "oversized batch leaves the queue empty")
	var full_bytes: P.Packet = packet(fixture, 1)
	full_bytes.bytes.resize(512)
	context.equal((fixture.fallback as F).enqueue_batch([full_bytes, packet(fixture, 2)]), F.Code.TOO_LARGE, "combined payload exceeds empty coordinator byte capacity")
	context.equal(fixture.fallback.status().pending_bytes, 0, "oversized coordinator batch leaves no owned bytes")
	var retry: Array[P.Packet] = [packet(fixture, 2)]
	context.equal((fixture.fallback as F).enqueue_batch([full_bytes]), F.Code.OK, "one packet fits at byte capacity")
	context.equal((fixture.fallback as F).enqueue_batch(retry), F.Code.BACKPRESSURE, "byte pressure clears when owned bytes drain")
	context.equal(fixture.fallback.poll(0).sent, 1, "owned packet drains")
	context.equal((fixture.fallback as F).enqueue_batch(retry), F.Code.OK, "the caller can retry the unchanged smaller batch")
	context.equal(fixture.fallback.poll(0).sent, 1, "retry drains")
	context.equal((fixture.fallback as F).enqueue_batch([packet(fixture, 1), packet(fixture, 2)]), F.Code.OK, "fill bounded queue")
	context.equal((fixture.fallback as F).enqueue_batch([packet(fixture, 3)]), F.Code.BACKPRESSURE, "capacity enforced")
	context.equal(fixture.fallback.status().pending_bytes, 2, "exact accounting")
	context.equal(fixture.fallback.poll(0).sent, 1, "direct adapter send work retained")
	context.equal(fixture.fallback.poll(1).sent, 1, "reclaimed unsent tail retried")
	context.equal(fixture.fallback.status().pending_bytes, 0, "all ownership released")


func _replacement_grace(context: RefCounted, fixture: Dictionary) -> void:
	var fallback: F = fixture.fallback
	var transport: D.Transport = fixture.mesh.transport
	fallback.enqueue_batch([packet(fixture, 1)])
	context.equal(fallback.poll(0).sent, 1, "original channel sends")
	transport.channel = D.Channel.new()
	fallback.enqueue_batch([packet(fixture, 2)])
	context.equal(fallback.poll(5).sent, 1, "replacement sends once")
	fallback.poll(14)
	context.equal(fallback.status().relay_peers, [], "replacement gets its own silence window")
	fallback.poll(15)
	context.equal(fallback.status().relay_peers, [M.V], "single accepted replacement send starts its own watch")
	transport.channel = D.Channel.new()
	fallback.poll(16)
	transport.channel = D.Channel.new()
	fallback.poll(21)
	context.equal(fallback.status().relay_peers, [M.V], "second candidate cannot inherit first candidate readiness")
	fallback.poll(26)
	context.equal(fallback.status().relay_peers, [], "one stable replacement completes the grace")
	transport.connected = false
	fallback.enqueue_batch([packet(fixture, 3)])
	fallback.poll(27)
	fallback.poll(37)
	context.equal(fallback.status().relay_peers, [M.V], "unready link also uses relay")
	transport.connected = true
	fallback.poll(38)
	transport.channel = D.Channel.new()
	fallback.poll(43)
	context.equal(fallback.status().relay_peers, [M.V], "unready recovery also binds grace to the replacement")
	fallback.poll(48)
	context.equal(fallback.status().relay_peers, [], "unready recovery completes after stable readiness")


func _mixed_fifo(context: RefCounted, fixture: Dictionary) -> void:
	var fallback: F = fixture.fallback
	var transport: D.Transport = fixture.mesh.transport
	var tail: P.Packet = packet(fixture, 2)
	tail.bytes.resize(40)
	transport.channel.buffered = 262128
	transport.busy = true
	context.equal(fallback.enqueue_batch([packet(fixture, 1), tail]), F.Code.OK, "own head and tail")
	context.equal(fallback.poll(0).sent, 0, "refused direct head keeps same-peer relay tail waiting")
	context.equal(fallback.status().pending_packets, 2, "coordinator retains both original packets")
	fallback.poll(1)
	fallback.poll(2)
	context.equal(fixture.client.sent.size(), 2, "both packets reach relay")
	if fixture.client.sent.size() == 2:
		context.equal(E.decode(fixture.client.sent[0], 512).payload, PackedByteArray([1]), "earlier refused bytes go first")
		context.equal(E.decode(fixture.client.sent[1], 512).payload, tail.bytes, "later bytes stay second")


func _replan_capacity(context: RefCounted, fixture: Dictionary) -> void:
	var fallback: F = F.new()
	var options: F.Options = F.Options.new()
	var direct_options: Direct.Options = Direct.Options.new()
	var direct: Direct = Direct.new()
	direct_options.max_packet_bytes = 512
	for size: int in [0, 511, 512]:
		options.max_pending_bytes = size
		var code: int = fallback.configure_replanning_with_options(direct, fixture.relay, fixture.membership, fixture.adapter, fixture.peer, fixture.mesh, direct_options, options)
		context.equal(code, F.Code.OK if size == 512 else F.Code.INVALID_ARGUMENT, "capacity must fit the effective replan packet limit")
		fallback.detach()


func _fences(context: RefCounted, fixture: Dictionary, name: String) -> void:
	(fixture.fallback as F).enqueue_batch([packet(fixture, 9)])
	var plan: M.Plan = M.Plan.new()
	if name == "relay_plan":
		plan.data.topology = "relay"
		plan.data.transport = "relay"
		plan.data.peers.clear()
		fixture.client.session_plan.emit(plan)
	elif name == "plan_fence":
		plan.data.generation = M.V
		fixture.client.session_plan.emit(plan)
	else:
		fixture.client.room_left.emit()
	context.equal(fixture.fallback.poll(0).code, F.Code.OK if name == "relay_plan" else F.Code.WRONG_STATE, "accepted relay or terminal fence")
	context.equal(fixture.client.sent.size(), 1 if name == "relay_plan" else 0, "only accepted relay plan publishes")
	context.equal(fixture.mesh.transport.sent.size(), 0, "fenced direct sends nothing")


func _restore(context: RefCounted, fixture: Dictionary) -> void:
	fixture.mesh.transport.connected = false
	(fixture.fallback as F).enqueue_batch([packet(fixture, 1)])
	fixture.fallback.poll(0)
	fixture.fallback.poll(10)
	context.equal(fixture.fallback.status().relay_peers, [M.V], "link switched to relay")
	fixture.mesh.transport.connected = true
	fixture.client.busy = true
	(fixture.fallback as F).enqueue_batch([packet(fixture, 2)])
	fixture.fallback.poll(11)
	(fixture.fallback as F).enqueue_batch([packet(fixture, 3)])
	fixture.fallback.poll(16)
	context.equal(fixture.mesh.transport.sent.size(), 0, "restoration waits for accepted relay FIFO")
	fixture.client.busy = false
	fixture.fallback.poll(17)
	fixture.fallback.poll(18)
	(fixture.fallback as F).enqueue_batch([packet(fixture, 4)])
	fixture.fallback.poll(19)
	context.equal(fixture.mesh.transport.sent, [PackedByteArray([4])], "ready direct resumes only after older relay sends")
	context.equal(fixture.fallback.status().relay_peers.is_empty(), true, "direct route restored")


# Value: protects=per-destination restoration and FIFO; fails_when=unrelated relay output blocks a ready link; why_new=existing restore has one remote; seam=SDK refusal
func _restore_with_other_relay_backlog(context: RefCounted, fixture: Dictionary) -> void:
	var fallback: F = fixture.fallback
	var transport: SelectiveTransport = fixture.mesh.transport
	var other: P.Packet = P.Packet.new(fixture.membership.identity(M.W), PackedByteArray([2, 3]))
	transport.connected = false
	fallback.enqueue_batch([packet(fixture, 1)])
	fallback.poll(0)
	transport.busy_target = M.M.uuid_to_peer_id(M.W)
	fallback.enqueue_batch([other])
	fallback.poll(1)
	fixture.client.busy = true
	fallback.poll(10)
	context.equal(fallback.status().relay_peers, [M.V], "first destination owns one relay packet")
	transport.connected = true
	fixture.client.busy = false
	context.equal(fallback.poll(11).sent, 1, "relay publishes the older packet for the recovering destination")
	context.equal(fixture.relay.status().pending_packets, 1, "relay still owns the other destination's packet")
	fixture.client.busy = true
	fallback.poll(15)
	context.equal(fallback.status().relay_peers, [M.V, M.W], "restoration still requires the full grace")
	fallback.enqueue_batch([packet(fixture, 4)])
	fallback.poll(16)
	context.equal(transport.sent, [PackedByteArray([4])], "direct publication resumes at exact grace despite unrelated relay refusal")
	context.equal(fallback.status().relay_peers, [M.W], "only the destination with older relay output stays on relay")
	context.equal(fixture.relay.status().pending_packets, 1, "restoration preserves unrelated relay ownership")
	fixture.client.busy = false
	fallback.poll(17)
	var session_id: PackedByteArray = fixture.membership.handshake_message().session_id
	context.equal(
		fixture.client.sent,
		[E.encode(session_id, M.U, M.V, PackedByteArray([1])), E.encode(session_id, M.U, M.W, other.bytes)],
		"relay publishes both original envelopes in FIFO order",
	)


class SelectiveTransport:
	extends D.Transport
	var busy_target: int = 0


	func put_packet(bytes: PackedByteArray) -> Error:
		return ERR_BUSY if target == busy_target else super.put_packet(bytes)


	func get_peer(id: int) -> Dictionary:
		return { "connected": connected or id != M.M.uuid_to_peer_id(M.V), "channels": [channel, channel, channel] }


func _readiness_gap(context: RefCounted, fixture: Dictionary) -> void:
	fixture.mesh.transport.connected = false
	(fixture.fallback as F).enqueue_batch([packet(fixture, 1)])
	fixture.fallback.poll(0)
	fixture.fallback.poll(10)
	fixture.mesh.transport.connected = true
	fixture.fallback.poll(11)
	fixture.mesh.transport.connected = false
	fixture.fallback.poll(12)
	fixture.mesh.transport.connected = true
	fixture.fallback.poll(16)
	context.equal(fixture.fallback.status().relay_peers, [M.V], "idle unavailable poll resets readiness grace")
	fixture.fallback.poll(20)
	context.equal(fixture.fallback.status().relay_peers, [M.V], "restoration refuses one tick early")
	fixture.fallback.poll(21)
	context.equal(fixture.fallback.status().relay_peers.is_empty(), true, "idle healthy polls restore at exact grace deadline")


# Value: protects=continued relay traffic under residual direct pressure; fails_when=one free byte starts restoration; why_new=readiness gap closes the channel; seam=buffered bytes
func _restoration_headroom(context: RefCounted, fixture: Dictionary) -> void:
	var fallback: F = fixture.fallback
	var transport: SelectiveTransport = fixture.mesh.transport
	transport.connected = false
	fallback.enqueue_batch([packet(fixture, 1)])
	fallback.poll(0)
	fallback.poll(10)
	context.equal(fallback.status().relay_peers, [M.V], "outage selects relay")

	transport.connected = true
	transport.channel.buffered = Direct.Options.new().max_socket_buffered_bytes - 1
	fallback.poll(11)
	var input: P.Packet = P.Packet.new(fixture.membership.identity(M.V), PackedByteArray([2, 3]))
	fallback.enqueue_batch([input])
	context.equal(fallback.poll(16).sent, 1, "partially pressured direct keeps sending on relay")
	context.equal(fallback.status().relay_peers, [M.V], "one free byte cannot qualify restoration")
	var sent: Array = fixture.client.sent
	if sent.size() == 2:
		context.bytes_equal(E.decode(sent[1], 512).payload, input.bytes, 0, "relay publishes original bytes")
	context.equal(sent.size(), 2, "relay publishes both packets")

	transport.channel.buffered = Direct.Options.new().max_socket_buffered_bytes - 511
	fallback.poll(17)
	fallback.poll(22)
	context.equal(fallback.status().relay_peers, [M.V], "one byte short of the packet limit cannot qualify restoration")
	transport.channel.buffered -= 1
	fallback.poll(23)
	fallback.poll(27)
	context.equal(fallback.status().relay_peers, [M.V], "full headroom must last the entire grace")
	input.bytes.resize(512)
	fallback.enqueue_batch([input])
	context.equal(fallback.poll(28).sent, 1, "exact headroom and grace boundaries permit a maximum-size direct send")
	context.equal(transport.sent, [input.bytes], "restoration sends original bytes through direct")


func _timer_recovery(context: RefCounted, fixture: Dictionary) -> void:
	(fixture.fallback as F).enqueue_batch([packet(fixture, 1), packet(fixture, 2)])
	fixture.mesh.transport.connected = false
	fixture.fallback.poll(0)
	fixture.mesh.transport.connected = true
	context.equal(fixture.fallback.poll(1).sent, 1, "direct recovery demonstrates successful publication")
	context.equal(fixture.fallback.status().pending_packets, 1, "send work limit retains healthy tail")
	context.equal(fixture.fallback.poll(10).sent, 1, "healthy retained tail publishes at former grace deadline")
	context.equal(fixture.client.sent.size(), 0, "old failure timer cannot relay a recovered channel")
	context.equal(fixture.mesh.transport.sent, [PackedByteArray([1]), PackedByteArray([2])], "both packets remain direct in original order")


func _routing_lifetime(context: RefCounted) -> void:
	for grace: int in [0, 10]:
		var fixture: Dictionary = build(context, false, grace)
		(fixture.fallback as F).enqueue_batch([packet(fixture, 9)])
		if grace > 0:
			fixture.mesh.transport.connected = false
			fixture.fallback.poll(0)
		fixture.mesh.transport = SelectiveTransport.new()
		context.equal(fixture.fallback.poll(grace).code, F.Code.WRONG_STATE, "routing lifetime fails before fallback grace=" + str(grace))
		context.equal(fixture.fallback.status().pending_packets, 1, "lifetime keeps original coordinator owner grace=" + str(grace))
		context.equal(fixture.relay.status().pending_packets, 0, "lifetime never transfers bytes into relay grace=" + str(grace))
		context.equal(fixture.client.sent.size(), 0, "lifetime never publishes relay grace=" + str(grace))
		destroy(fixture)


func _untried_tail(context: RefCounted) -> void:
	for grace: int in [0, 10]:
		var fixture: Dictionary = build(context, true, grace, 2)
		fixture.mesh.transport.busy_target = M.M.uuid_to_peer_id(M.V)
		var packets: Array[P.Packet] = [packet(fixture, 1), P.Packet.new(fixture.membership.identity(M.W), PackedByteArray([2]))]
		(fixture.fallback as F).enqueue_batch(packets)
		fixture.fallback.poll(0)
		fixture.fallback.poll(grace)
		context.equal(fixture.mesh.transport.sent, [PackedByteArray([2])], "another peer send refusal cannot relay untried tail grace=" + str(grace))
		for bytes: PackedByteArray in fixture.client.sent:
			context.equal(E.decode(bytes, 512).recipient, M.V, "only actual refused peer uses relay")
		destroy(fixture)
