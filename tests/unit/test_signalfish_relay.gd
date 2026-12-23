extends RefCounted

# Value: protects=owned bounded binary relay delivery; fails_when=refused sends drop or broadcast misattributes; why_new=first relay queue; seam=SDK public API
const Relay = preload("res://addons/fortress_rollback/transport/signalfish_relay.gd")
const Envelope = preload("res://addons/fortress_rollback/transport/signalfish_relay_envelope.gd")
const Fixtures = preload("res://tests/unit/test_signalfish_membership.gd")
const Membership = preload("res://addons/fortress_rollback/transport/signalfish_membership.gd")
const Adapter = preload("res://addons/fortress_rollback/transport/signalfish_adapter.gd")
const Fallback = preload("res://addons/fortress_rollback/transport/signalfish_fallback.gd")
const Direct = preload("res://addons/fortress_rollback/transport/signalfish_webrtc.gd")
const Peer = preload("res://addons/fortress_rollback/core/peer_session.gd")
const I = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")
const T = preload("res://addons/fortress_rollback/protocol/protocol_types.gd")
const U: String = Fixtures.U
const V: String = Fixtures.V
const W: String = Fixtures.W


func cases() -> PackedStringArray:
	return PackedStringArray(
		[
			"golden",
			"negotiation",
			"pressure",
			"atomic",
			"ingress",
			"receive_budget",
			"fences",
			"overflow",
			"traffic",
			"sdk_socket_budget",
			"web_socket_budget",
			"poll_pressure_causes",
			"addressed_plan",
			"addressed_gdscript",
			"addressed_wire_caps",
			"addressed_fences",
			"addressed_reentry",
			"addressed_replans",
			"setup_ownership",
			"buffer_limits",
		]
	)


func run_case(name: String, context: RefCounted) -> void:
	match name:
		"golden":
			_golden(context)
		"negotiation":
			_negotiation(context)
		"pressure":
			_pressure(context)
		"sdk_socket_budget":
			_sdk_socket_budget(context)
		"web_socket_budget":
			_web_socket_budget(context)
		"poll_pressure_causes":
			_poll_pressure_causes(context)
		"atomic":
			_atomic(context)
		"ingress":
			_ingress(context)
		"receive_budget":
			_receive_budget(context)
		"fences":
			_fences(context)
		"overflow":
			_overflow(context)
		"traffic":
			_traffic(context)
		"addressed_plan":
			_addressed_plan(context)
		"addressed_gdscript":
			_addressed_gdscript(context)
		"addressed_wire_caps":
			_addressed_wire_caps(context)
		"addressed_fences":
			_addressed_fences(context)
		"addressed_reentry":
			_addressed_reentry(context)
		"addressed_replans":
			_addressed_replans(context)
		"setup_ownership":
			_setup_ownership(context)
		"buffer_limits":
			_buffer_limits(context)
	context.finish()


func _build(context: RefCounted, max_received_bytes: int = 1048576, socket_budget: int = 1024, member_adapter: Adapter = null) -> Dictionary:
	var fixture: RefCounted = Fixtures.new()
	var membership: Membership = fixture._membership(context, U, PackedStringArray([U, V]))
	var peer: Peer = fixture._peer(context, membership)
	var client: Client = Client.new()
	var mesh: Fixtures.FakeMesh = Fixtures.FakeMesh.new()
	var adapter: Adapter = member_adapter if member_adapter != null else Adapter.new()
	context.equal(adapter.attach(client, mesh, membership), OK, "relay plan attachment")
	var plan: Fixtures.Plan = Fixtures.Plan.new()
	plan.data.topology = "relay"
	plan.data.transport = "relay"
	plan.data.peers.clear()
	client.session_plan.emit(plan)
	var config: SDKConfig = SDKConfig.new()
	var info: Info = Info.new()
	var options: Relay.Options = Relay.Options.new()
	options.max_packet_bytes = 512
	options.max_pending_packets = 2
	options.max_received_packets = 2
	options.max_received_bytes = max_received_bytes
	options.max_sends_per_poll = 1
	options.max_receives_per_poll = 1
	options.max_socket_buffered_bytes = socket_budget
	var relay: Relay = Relay.new()
	context.equal(relay.configure(client, config, info, membership, adapter, peer, options), Relay.Code.OK, "binary relay configured")
	return { "relay": relay, "client": client, "mesh": mesh, "adapter": adapter, "membership": membership, "peer": peer, "config": config, "info": info }


func _destroy(fixture: Dictionary) -> void:
	fixture.relay.detach()
	fixture.adapter.detach()
	fixture.client.free()
	fixture.mesh.free()


func _packet(fixture: Dictionary, value: int) -> Peer.Packet:
	return Peer.Packet.new(fixture.membership.identity(V), PackedByteArray([value]))


# Value: protects=non-zero bounded relay/direct buffer options; fails_when=zero or undersized caps are admitted; why_new=buffer.rs audit; seam=public options
func _buffer_limits(context: RefCounted) -> void:
	var relay_options: Relay.Options = Relay.Options.new()
	relay_options.max_packet_bytes = 44
	relay_options.max_pending_packets = 1
	relay_options.max_received_packets = 1
	relay_options.max_pending_bytes = 101
	relay_options.max_received_bytes = 101
	relay_options.max_sends_per_poll = 1
	relay_options.max_receives_per_poll = 1
	relay_options.max_socket_buffered_bytes = 101
	context.equal(Relay.Types.valid_options(relay_options), true, "minimal relay buffer geometry")
	for row: Array in [
		["max_packet_bytes", 43],
		["max_pending_packets", 0],
		["max_received_packets", 0],
		["max_pending_bytes", 100],
		["max_received_bytes", 100],
		["max_sends_per_poll", 0],
		["max_receives_per_poll", 0],
		["max_socket_buffered_bytes", 100],
	]:
		var invalid: Relay.Options = Relay.Types.copy_options(relay_options)
		invalid.set(row[0], row[1])
		context.equal(Relay.Types.valid_options(invalid), false, "relay rejects %s=%d" % [row[0], row[1]])
	var relay_ceiling: Relay.Options = Relay.Types.copy_options(relay_options)
	relay_ceiling.max_packet_bytes = 65479
	relay_ceiling.max_pending_bytes = 65537
	relay_ceiling.max_received_bytes = 65537
	relay_ceiling.max_socket_buffered_bytes = 65537
	context.equal(Relay.Types.valid_options(relay_ceiling), true, "relay accepts the maximum packet size")
	relay_ceiling.max_packet_bytes = 65480
	context.equal(Relay.Types.valid_options(relay_ceiling), false, "relay rejects a packet size above the ceiling")
	var direct_options: Direct.Options = Direct.Options.new()
	direct_options.max_packet_bytes = 44
	direct_options.max_pending_packets = 1
	direct_options.max_pending_bytes = 44
	direct_options.max_sends_per_poll = 1
	direct_options.max_receives_per_poll = 1
	direct_options.max_socket_buffered_bytes = 44
	context.equal(Direct.Types.valid_options(direct_options), true, "minimal direct buffer geometry")
	for row: Array in [
		["max_packet_bytes", 43],
		["max_pending_packets", 0],
		["max_pending_bytes", 43],
		["max_sends_per_poll", 0],
		["max_receives_per_poll", 0],
		["max_socket_buffered_bytes", 43],
	]:
		var invalid_direct: Direct.Options = Direct.Types.copy_options(direct_options)
		invalid_direct.set(row[0], row[1])
		context.equal(Direct.Types.valid_options(invalid_direct), false, "direct rejects %s=%d" % [row[0], row[1]])
	var direct_ceiling: Direct.Options = Direct.Types.copy_options(direct_options)
	direct_ceiling.max_packet_bytes = 1200
	direct_ceiling.max_pending_bytes = 1200
	direct_ceiling.max_socket_buffered_bytes = 1200
	context.equal(Direct.Types.valid_options(direct_ceiling), true, "direct accepts the maximum packet size")
	direct_ceiling.max_packet_bytes = 1201
	direct_ceiling.max_pending_bytes = 1201
	direct_ceiling.max_socket_buffered_bytes = 1201
	context.equal(Direct.Types.valid_options(direct_ceiling), false, "direct rejects a packet size above the ceiling")
	var fixture: Dictionary = _build(context)
	fixture.relay.detach()
	var zero: Relay.Options = Relay.Options.new()
	zero.max_packet_bytes = 512
	zero.max_receives_per_poll = 0
	context.equal(
		fixture.relay.configure(fixture.client, fixture.config, fixture.info, fixture.membership, fixture.adapter, fixture.peer, zero),
		Relay.Code.INVALID_ARGUMENT,
		"zero receive budget refuses configuration",
	)
	context.equal(fixture.client.get_signal_connection_list("game_data_binary_received").size(), 0, "refused zero budget installs no ingress observer")
	_destroy(fixture)


func _golden(context: RefCounted) -> void:
	var session: PackedByteArray = PackedByteArray([7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
	var expected: PackedByteArray = ("4653523101070000000000000000000000000000000000000000000000000000000000000200000000000000000000000000000001030000000001ff").hex_decode()
	var encoded: PackedByteArray = Envelope.encode(session, V, U, PackedByteArray([0, 1, 255]))
	context.bytes_equal(encoded, expected, 0, "independent fixed-width envelope")
	var decoded: Envelope.Decoded = Envelope.decode(encoded, 512)
	context.equal(decoded.code, Relay.Code.OK, "decode envelope")
	context.equal(decoded.sender, V, "full sender UUID")
	context.equal(decoded.recipient, U, "full recipient UUID")
	context.equal(decoded.payload, PackedByteArray([0, 1, 255]), "opaque payload")


func _negotiation(context: RefCounted) -> void:
	var fixture: Dictionary = _build(context)
	fixture.relay.detach()
	var options: Relay.Options = Relay.Options.new()
	options.max_packet_bytes = 512
	for field: String in ["game_data_format", "decode_msgpack_payloads", "formats", "version", "server_cap"]:
		fixture.config.game_data_format = "json" if field == "game_data_format" else "message_pack"
		fixture.config.decode_msgpack_payloads = field == "decode_msgpack_payloads"
		fixture.info.protocol_version = 2 if field == "version" else 3
		fixture.info.max_outbound_message_size = 512 if field == "server_cap" else 4096
		fixture.info.formats.clear()
		fixture.info.formats.append("json" if field == "formats" else "message_pack")
		var result: int = fixture.relay.configure(fixture.client, fixture.config, fixture.info, fixture.membership, fixture.adapter, fixture.peer, options)
		context.equal(result, Relay.Code.TOO_LARGE if field == "server_cap" else Relay.Code.INCOMPATIBLE_MODE, "unsupported negotiation refused")
	_destroy(fixture)


func _pressure(context: RefCounted) -> void:
	var fixture: Dictionary = _build(context)
	var packets: Array[Peer.Packet] = [_packet(fixture, 11), _packet(fixture, 22)]
	context.equal(fixture.relay.enqueue_batch(packets), Relay.Code.OK, "own whole batch")
	packets[0].bytes[0] = 99
	packets[1].to[0] ^= 1
	fixture.client.busy = true
	context.equal(fixture.relay.poll(0).code, Relay.Code.BACKPRESSURE, "SDK pressure surfaced")
	context.equal(fixture.relay.status().pending_packets, 2, "refused head retained")
	fixture.client.busy = false
	fixture.client.transport.buffered = 1024
	context.equal(fixture.relay.poll(1).code, Relay.Code.BACKPRESSURE, "bounded socket backlog")
	fixture.client.transport.buffered = 0
	context.equal(fixture.relay.poll(2).sent, 1, "send work bounded")
	context.equal(fixture.relay.status().pending_packets, 1, "tail remains owned")
	context.equal(Envelope.decode(fixture.client.sent[0], 512).payload, PackedByteArray([11]), "accepted bytes cannot alias caller")
	context.equal(fixture.relay.poll(3).sent, 1, "retained FIFO tail sent")
	context.equal(fixture.client.sent.size(), 2, "every accepted packet eventually sent")
	if fixture.client.sent.size() == 2:
		context.equal(Envelope.decode(fixture.client.sent[1], 512).payload, PackedByteArray([22]), "FIFO order")
	context.equal(fixture.relay.status().pending_bytes, 0, "queue fully accounted")
	context.equal((fixture.relay as Relay).enqueue_batch([_packet(fixture, 33)]), Relay.Code.OK, "queue output before buffered callback")
	fixture.client.transport.on_buffered = fixture.relay.detach
	context.equal(fixture.relay.poll(4).code, Relay.Code.WRONG_STATE, "buffer query teardown fails closed")
	context.equal(fixture.client.sent.size(), 2, "buffer query teardown cannot send queued output")
	context.equal(fixture.relay.status().pending_bytes, 0, "buffer query teardown releases output")
	context.equal(fixture.client.get_signal_connection_list("game_data_binary_received").size(), 0, "buffer query teardown releases observer")
	fixture.client.transport.on_buffered = Callable()
	var options: Relay.Options = Relay.Options.new()
	options.max_packet_bytes = 512
	context.equal(
		fixture.relay.configure(fixture.client, fixture.config, fixture.info, fixture.membership, fixture.adapter, fixture.peer, options),
		Relay.Code.OK,
		"reconfigure after deferred relay detach",
	)

	_destroy(fixture)


# Value: protects=relay send budget respects the SDK cap; fails_when=looser relay option bypasses it; why_new=existing pressure case uses equal caps; seam=SDK socket backlog
func _sdk_socket_budget(context: RefCounted) -> void:
	var fixture: Dictionary = _build(context, 1048576, 2048)
	var relay: Relay = fixture.relay
	var client: Client = fixture.client
	var packet: Peer.Packet = _packet(fixture, 17)
	var available: int = fixture.config.max_buffered_bytes - Envelope.HEADER_BYTES - packet.bytes.size()
	context.equal(relay.enqueue_batch([packet]), Relay.Code.OK, "own original relay input")
	client.transport.buffered = available + 1
	context.equal(relay.poll(0).code, Relay.Code.BACKPRESSURE, "stricter SDK cap retains the head")
	context.equal(client.sent.size(), 0, "SDK send stays below the physical budget")
	context.equal(relay.status().pending_packets, 1, "pressured input remains owned")
	client.transport.buffered = available
	context.equal(relay.poll(1).sent, 1, "exact remaining space allows the retry")
	context.equal(client.sent.size(), 1, "original input sent exactly once")
	if client.sent.size() == 1:
		context.bytes_equal(Envelope.decode(client.sent[0], 512).payload, packet.bytes, 0, "retry preserves the input")
	context.equal(relay.enqueue_batch([_packet(fixture, 18)]), Relay.Code.OK, "own the next input")
	fixture.config.max_buffered_bytes -= 1
	context.equal(relay.poll(2).code, Relay.Code.BACKPRESSURE, "live SDK cap applies to the next send")
	client.transport.buffered -= 1
	context.equal(relay.poll(3).sent, 1, "the newly available space allows the exact retry")
	_destroy(fixture)


# Value: protects=Godot WebSocket strict send boundary; fails_when=engine capacity is treated as SDK capacity; why_new=SDK cap is higher; seam=stock web socket
func _web_socket_budget(context: RefCounted) -> void:
	var fixture: Dictionary = _build(context, 1048576, 262144)
	var relay: Relay = fixture.relay
	var client: Client = fixture.client
	fixture.config.max_buffered_bytes = 262144
	var capacity: int = int(ClassDB.class_get_property_default_value("WebSocketPeer", "outbound_buffer_size"))
	relay.set("_web_socket_budget", capacity - 1)
	var packet: Peer.Packet = _packet(fixture, 17)
	var width: int = Envelope.HEADER_BYTES + packet.bytes.size()
	context.equal(relay.enqueue_batch([packet]), Relay.Code.OK, "own bytes before checking the live socket")
	client.transport.buffered = capacity - width
	context.equal(relay.poll(0).code, Relay.Code.BACKPRESSURE, "Godot web rejects equality before send")
	context.equal(relay.status().pending_bytes, width, "refusal retains the exact envelope")
	context.equal(client.sent.size(), 0, "no send at the strict engine limit")
	client.transport.buffered -= 1
	context.equal(relay.poll(1).sent, 1, "one free byte allows the retained envelope to send")
	if client.sent.size() == 1:
		context.bytes_equal(Envelope.decode(client.sent[0], 512).payload, packet.bytes, 0, "retry sends the original payload")
	relay.set("_web_socket_budget", width - 1)
	context.equal(relay.packet_limit(), 0, "the coordinator also sees the effective web packet limit")
	context.equal(relay.enqueue_batch([packet]), Relay.Code.TOO_LARGE, "an impossible web frame stays with the caller")
	context.equal(relay.status().pending_bytes, 0, "refused admission owns no bytes")
	_destroy(fixture)


# Value: protects=pressure attribution during partial sends; fails_when=receive pressure or a full second head erases successful sends; seam=SDK poll
func _poll_pressure_causes(context: RefCounted) -> void:
	var complete: Array = [{ "player_id": V, "epoch": 2 }, { "player_id": W, "epoch": 3 }]
	for socket_pressure: bool in [false, true]:
		var client: AddressedClient = AddressedClient.new()
		var controls: Relay.Options = _addressed_controls()
		var fixture: Dictionary = _addressed_fixture(context, client, complete, controls)
		var relay: Relay = fixture.relay
		var socket_limit: int = fixture.config.max_buffered_bytes
		if socket_pressure:
			client.on_send = func() -> void:
				client.transport.buffered = socket_limit
		else:
			relay.detach()
			var receive: Callable = func(_sender: String, _bytes: PackedByteArray) -> int:
				return I.Code.BACKPRESSURE
			context.equal(
				relay.configure_packet_receiver(client, fixture.config, fixture.info, fixture.membership, fixture.adapter, receive, controls),
				Relay.Code.OK,
				"configure a receiver that retains its input",
			)
			var session: PackedByteArray = fixture.membership.handshake_message().session_id
			client.game_data_binary_received.emit(V, 1, Envelope.encode(session, V, U, PackedByteArray([7])))
		context.equal(relay.enqueue_batch([_packet(fixture, 9), _packet(fixture, 10)]), Relay.Code.OK, "own two sends")
		var result: Relay.Result = relay.poll(0)
		context.equal(result.code, Relay.Code.BACKPRESSURE, "both causes produce backpressure")
		context.equal(result.sent, 1 if socket_pressure else 2, "accepted sends count even under pressure")
		context.equal(result.receive_blocked, not socket_pressure, "receive pressure leaves its FIFO head")
		context.equal(result.send_capacity_blocked, socket_pressure, "only the capacity guard records an outgoing refusal")
		context.equal(result.send_blocked_at, socket_limit if socket_pressure else 0, "the observed buffer explains the outgoing refusal")
		context.equal(relay.status().pending_packets, int(socket_pressure), "the refusal leaves only the second send")
		context.equal(relay.status().received_packets, int(not socket_pressure), "the blocked receive remains owned")
		if socket_pressure:
			client.transport.buffered = -47
			var invalid_read: Relay.Result = relay.poll(1)
			context.equal(invalid_read.send_capacity_blocked, true, "invalid negative buffer reading is an observed refusal")
			context.equal(invalid_read.send_blocked_at, -47, "the refusal preserves the invalid reading")
			context.equal(relay.status().pending_packets, 1, "invalid headroom retains the same FIFO head")
		_destroy(fixture)


func _atomic(context: RefCounted) -> void:
	var fixture: Dictionary = _build(context)
	var invalid: Peer.Packet = Peer.Packet.new(PackedByteArray([1]), PackedByteArray([9]))
	var packets: Array[Peer.Packet] = [_packet(fixture, 1), invalid]
	context.equal(fixture.relay.enqueue_batch(packets), Relay.Code.WRONG_SOURCE, "batch refuses invalid destination")
	context.equal(fixture.relay.status().pending_packets, 0, "validation never partially consumes")
	packets = [_packet(fixture, 1), _packet(fixture, 2), _packet(fixture, 3)]
	context.equal(fixture.relay.enqueue_batch(packets), Relay.Code.TOO_LARGE, "even an empty relay queue cannot own three packets")
	context.equal(fixture.relay.status().pending_packets, 0, "oversized batch leaves the queue empty")
	packets = [_packet(fixture, 1), _packet(fixture, 2)]
	context.equal(fixture.relay.enqueue_batch(packets), Relay.Code.OK, "fill pending capacity")
	var retry: Array[Peer.Packet] = [_packet(fixture, 3)]
	context.equal(fixture.relay.enqueue_batch(retry), Relay.Code.BACKPRESSURE, "caller retains refused batch")
	context.equal(retry[0].bytes, PackedByteArray([3]), "retry ownership preserved")
	_destroy(fixture)


func _ingress(context: RefCounted) -> void:
	var fixture: Dictionary = _build(context)
	var session: PackedByteArray = fixture.membership.handshake_message().session_id
	var good: PackedByteArray = Envelope.encode(session, V, U, PackedByteArray([1]))
	var stale: PackedByteArray = session.duplicate()
	stale[0] ^= 1
	var bad_version: PackedByteArray = good.duplicate()
	bad_version[4] = 2
	var bad_size: PackedByteArray = good.duplicate()
	bad_size.encode_u32(53, 2)
	var oversized: PackedByteArray = good.duplicate()
	oversized.resize(570)
	var rows: Array[Dictionary] = [
		{ "sender": W, "encoding": 1, "bytes": good, "code": Relay.Code.WRONG_SOURCE },
		{ "sender": U, "encoding": 1, "bytes": good, "code": Relay.Code.WRONG_SOURCE },
		{ "sender": V.left(35) + "A", "encoding": 1, "bytes": good, "code": Relay.Code.WRONG_SOURCE },
		{ "sender": V, "encoding": 0, "bytes": good, "code": Relay.Code.INCOMPATIBLE_MODE },
		{ "sender": V, "encoding": 1, "bytes": Envelope.encode(session, U, U, PackedByteArray([1])), "code": Relay.Code.WRONG_SOURCE },
		{ "sender": V, "encoding": 1, "bytes": Envelope.encode(stale, U, W, PackedByteArray([1])), "code": Relay.Code.WRONG_SOURCE },
		{ "sender": V, "encoding": 1, "bytes": Envelope.encode(stale, V, U, PackedByteArray([1])), "code": Relay.Code.WRONG_SESSION },
		{ "sender": V, "encoding": 1, "bytes": Envelope.encode(stale, V, W, PackedByteArray([1])), "code": Relay.Code.WRONG_SESSION },
		{ "sender": V, "encoding": 1, "bytes": bad_version, "code": Relay.Code.INVALID_ENVELOPE },
		{ "sender": V, "encoding": 1, "bytes": bad_size, "code": Relay.Code.INVALID_ENVELOPE },
		{ "sender": V, "encoding": 1, "bytes": oversized, "code": Relay.Code.TOO_LARGE },
		{ "sender": V, "encoding": 1, "bytes": Envelope.encode(session, V, W, PackedByteArray([1])), "code": Relay.Code.NOT_RECIPIENT },
	]
	for row: Dictionary in rows:
		fixture.client.game_data_binary_received.emit(row.sender, row.encoding, row.bytes)
		context.equal(fixture.relay.status().last_receive_code, row.code, "specific receive refusal")
		context.equal(fixture.relay.status().received_packets, 0, "refused or unrelated broadcast never queued")
	context.equal(fixture.relay.status().ignored, 1, "only a valid unrelated broadcast is counted as ignored")
	_destroy(fixture)


func _receive_budget(context: RefCounted) -> void:
	var fixture: Dictionary = _build(context)
	var helpers: RefCounted = Fixtures.new()
	var remote_membership: Membership = helpers._membership(context, V, PackedStringArray([U, V]))
	var remote: Peer = helpers._peer(context, remote_membership)
	var packet: PackedByteArray = remote.drain_outbox()[0].bytes
	var envelope: PackedByteArray = Envelope.encode(remote_membership.handshake_message().session_id, V, U, packet)
	fixture.client.game_data_binary_received.emit(V, 1, envelope)
	fixture.client.game_data_binary_received.emit(V, 1, envelope)
	envelope[57] ^= 1
	context.equal(fixture.relay.poll(0).received, 1, "receive service work bounded")
	context.equal(fixture.relay.status().received_packets, 1, "remaining input retained")
	context.equal(fixture.relay.poll(1).received, 1, "received bytes owned against later mutation")
	_destroy(fixture)


func _fences(context: RefCounted) -> void:
	var fixture: Dictionary = _build(context)
	var packets: Array[Peer.Packet] = [_packet(fixture, 1)]
	fixture.relay.enqueue_batch(packets)
	fixture.client.room_left.emit()
	context.equal(fixture.relay.poll(0).code, Relay.Code.WRONG_STATE, "old session cannot send")
	context.equal(fixture.relay.status().pending_packets, 1, "restart refusal retains accepted output")
	context.equal(fixture.client.sent.size(), 0, "no SDK send after lifecycle fence")
	_destroy(fixture)
	_reattachment_fences(context)
	_custom_adapter(context)


func _reattachment_fences(context: RefCounted) -> void:
	var complete: Array = [{ "player_id": V, "epoch": 2 }, { "player_id": W, "epoch": 3 }]
	for follow_replans: bool in [false, true]:
		for replace_attachment: bool in [false, true]:
			var client: AddressedClient = AddressedClient.new()
			var controls: Relay.Options = _addressed_controls()
			var fixture: Dictionary = _addressed_fixture(context, client, complete if follow_replans else null, controls, follow_replans)
			var relay: Relay = fixture.relay
			var adapter: Adapter = fixture.adapter
			var session: PackedByteArray = fixture.membership.handshake_message().session_id
			var incoming: PackedByteArray = Envelope.encode(session, V, U, PackedByteArray([9]))
			var packets: Array[Peer.Packet] = [_packet(fixture, 7)]
			var outgoing: PackedByteArray = Envelope.encode(session, U, V, packets[0].bytes)
			context.equal(relay.enqueue_batch(packets), Relay.Code.OK, "the relay owns an outgoing packet")
			client.game_data_binary_received.emit(V, 1, incoming)
			context.equal(relay.status().received_packets, 1, "the relay owns an incoming packet")
			if replace_attachment:
				adapter.detach()
				context.equal(adapter.attach(client, fixture.mesh, fixture.membership, follow_replans), OK, "reattach the same client and membership")
			client.session_plan.emit(fixture.plan)
			context.equal(adapter.status().route, "relay", "the plan is valid on the current attachment")
			if replace_attachment:
				client.game_data_binary_received.emit(V, 1, incoming)
				context.equal(relay.status().received_packets, 1, "replacement cannot add input to the old relay")
			var result: Relay.Result = relay.poll(0)
			if replace_attachment:
				context.equal(result.code, Relay.Code.WRONG_STATE, "the old relay rejects the replacement attachment")
				context.equal(result.received, 0, "replacement cannot consume prior input")
				context.equal(result.sent, 0, "replacement cannot send prior output")
				context.equal(relay.status().received_packets, 1, "queued input remains owned until detach")
				context.equal(relay.status().pending_packets, 1, "unsent output remains owned until detach")
				context.equal(client.attempts.size() + client.sent.size(), 0, "the SDK sees no stale send")
				relay.detach()
				context.equal(
					relay.configure_packet_receiver(client, fixture.config, fixture.info, fixture.membership, adapter, _receive_native, controls),
					Relay.Code.OK,
					"the caller can configure a fresh relay on the current attachment",
				)
				context.equal(relay.poll(1).sent, 0, "the fresh relay starts without retired output")
			else:
				context.equal(result.code, Relay.Code.OK, "the same attachment keeps serving the validated plan")
				context.equal(result.received, 1, "the original attachment delivers input")
				context.equal(result.sent, 1, "the original attachment sends output")
				if follow_replans:
					context.equal(client.attempts, [{ "recipient": V, "bytes": outgoing }], "private send preserves exact bytes")
				else:
					context.equal(client.sent, [outgoing], "broadcast preserves exact bytes")
			var unbound_client: AddressedClient = AddressedClient.new()
			var unbound_relay: Relay = Relay.new()
			context.equal(
				unbound_relay.configure_packet_receiver(unbound_client, fixture.config, fixture.info, fixture.membership, adapter, _receive_native, controls),
				Relay.Code.WRONG_STATE,
				"a matching player UUID cannot bind another SDK client",
			)
			context.equal(unbound_client.get_signal_connection_list("game_data_binary_received").size(), 0, "a mismatched binding installs no listener")
			unbound_relay.detach()
			unbound_client.free()
			_destroy(fixture)


func _custom_adapter(context: RefCounted) -> void:
	var adapter: ReceivingAdapter = ReceivingAdapter.new()
	var fixture: Dictionary = _build(context, 1048576, 1024, adapter)
	var payload: PackedByteArray = PackedByteArray([21])
	var bytes: PackedByteArray = Envelope.encode(fixture.membership.handshake_message().session_id, V, U, payload)
	fixture.client.game_data_binary_received.emit(V, 1, bytes)
	var result: Relay.Result = fixture.relay.poll(0)
	context.equal(result.code, Relay.Code.OK, "legacy adapter status can serve the relay")
	context.equal(result.received, 1, "the derived adapter accepts the packet")
	context.equal(adapter.observed_payload, payload, "the relay calls the derived receiver")
	context.equal(adapter.status_observed, true, "relay status still invokes the public status override")
	_destroy(fixture)

	adapter = ReceivingAdapter.new()
	adapter.allow_addressed = false
	var client: AddressedClient = AddressedClient.new()
	var addressed: Array = [{ "player_id": V, "epoch": 2 }, { "player_id": W, "epoch": 3 }]
	fixture = _addressed_fixture(context, client, addressed, _addressed_controls(), true, adapter)
	var packets: Array[Peer.Packet] = [_packet(fixture, 22)]
	context.equal(fixture.relay.enqueue_batch(packets), Relay.Code.OK, "own a frame with custom broadcast authority")
	context.equal(fixture.relay.poll(1).sent, 1, "the observed authority permits delivery")
	context.equal(client.sent.size(), 1, "the relay preserves the custom broadcast route")
	context.equal(client.attempts.size(), 0, "the recorded binding cannot select private delivery")
	context.equal(fixture.relay.enqueue_batch(packets), Relay.Code.OK, "own a new frame before an in-place replan")
	fixture.config.on_buffered_limit = func() -> void:
		fixture.plan.data.generation = "10000000-0000-0000-0000-000000000075"
		adapter.allow_addressed = true
		client.session_plan.emit(fixture.plan)
	var replanned: Relay.Result = fixture.relay.poll(2)
	context.equal(replanned.code, Relay.Code.BACKPRESSURE, "observe the new plan before publishing with its authority")
	context.equal(replanned.sent, 0, "the queued frame waits through the plan callback")
	context.equal(fixture.relay.poll(3).sent, 1, "the next poll observes and uses the new private route")
	context.equal(client.attempts.size(), 1, "the newly authorized private send happens once")
	_destroy(fixture)


class ReceivingAdapter:
	extends Adapter
	var status_observed: bool = false
	var observed_payload: PackedByteArray
	var allow_addressed: bool = true


	func status() -> Dictionary:
		status_observed = true
		return super.status()


	func relay_status(client: Object, membership: Membership) -> Dictionary:
		var data: Dictionary = super.relay_status(client, membership)
		data.erase("attachment_revision")
		data.addressed = data.addressed and allow_addressed
		return data


	func receive_relay(_peer: Peer, packet: PackedByteArray, _from: String, _now_us: int, _next_token: Variant = null) -> int:
		observed_payload = packet.duplicate()
		return I.Code.OK


func _overflow(context: RefCounted) -> void:
	var fixture: Dictionary = _build(context)
	var session: PackedByteArray = fixture.membership.handshake_message().session_id
	var envelope: PackedByteArray = Envelope.encode(session, V, U, PackedByteArray([1]))
	for _index: int in 3:
		fixture.client.game_data_binary_received.emit(V, 1, envelope)
	context.equal(fixture.relay.status().code, Relay.Code.RECEIVE_OVERFLOW, "receive overflow fails closed")
	context.equal(fixture.relay.status().received_packets, 2, "bounded receive occupancy")
	context.equal(
		fixture.relay.status().get("receive_overflow"),
		{ "packets": 2, "bytes": envelope.size() * 2, "packet_limit": 2, "byte_limit": 1048576, "refused_bytes": envelope.size() },
		"the first refusal identifies the exact packet and byte pressure",
	)
	context.equal(fixture.relay.poll(0).code, Relay.Code.RECEIVE_OVERFLOW, "cannot silently repair overflow")
	context.equal(fixture.client.sent.size(), 0, "overflow cannot publish new sends")
	fixture.relay.detach()
	context.equal(fixture.relay.status().get("receive_overflow"), { }, "detach releases the old receipt")
	_destroy(fixture)

	fixture = _build(context, 569)
	session = fixture.membership.handshake_message().session_id
	var payload: PackedByteArray = PackedByteArray()
	payload.resize(512)
	envelope = Envelope.encode(session, V, U, payload)
	context.equal(fixture.relay.can_receive_packet(), true, "one maximum-sized frame fits the byte budget")
	fixture.client.game_data_binary_received.emit(V, 1, envelope)
	context.equal(fixture.relay.can_receive_packet(), false, "the full byte budget admits no more SDK frames")
	fixture.client.game_data_binary_received.emit(V, 1, envelope)
	var receipt: Dictionary = fixture.relay.status().receive_overflow
	context.equal(receipt, { "packets": 1, "bytes": 569, "packet_limit": 2, "byte_limit": 569, "refused_bytes": 569 }, "byte pressure is distinguishable")
	receipt.clear()
	context.equal(fixture.relay.status().receive_overflow.packets, 1, "status owns the returned overflow receipt")
	_destroy(fixture)
	_overflow_during_detach(context)
	_receive_then_detach(context)


func _overflow_during_detach(context: RefCounted) -> void:
	var client: AddressedClient = AddressedClient.new()
	var controls: Relay.Options = _addressed_controls()
	controls.max_received_packets = 1
	controls.max_receives_per_poll = 1
	var fixture: Dictionary = _addressed_fixture(context, client, null, controls)
	var envelope: PackedByteArray = Envelope.encode(fixture.membership.handshake_message().session_id, V, U, PackedByteArray([1]))
	client.on_identity = func() -> void:
		client.game_data_binary_received.emit(V, 1, envelope)
		client.game_data_binary_received.emit(V, 1, envelope)
		fixture.adapter.detach()
	var result: Relay.Result = fixture.relay.poll(0)
	context.equal(result.code, Relay.Code.RECEIVE_OVERFLOW, "attachment cleanup preserves the first failure")
	context.equal(result.received, 0, "a detached attachment cannot consume queued input")
	context.equal(fixture.relay.status().received_packets, 1, "the packet remains owned until relay detach")
	_destroy(fixture)


func _receive_then_detach(context: RefCounted) -> void:
	for accepted: bool in [false, true]:
		var client: AddressedClient = AddressedClient.new()
		var controls: Relay.Options = _addressed_controls()
		controls.max_received_packets = 1
		controls.max_receives_per_poll = 1
		var fixture: Dictionary = _addressed_fixture(context, client, null, controls)
		var relay: Relay = fixture.relay
		var peer: ReceivingPeer = ReceivingPeer.new()
		relay.detach()
		context.equal(relay.configure(client, fixture.config, fixture.info, fixture.membership, fixture.adapter, peer, controls), Relay.Code.OK, "configure a peer receiver")
		var envelope: PackedByteArray = Envelope.encode(fixture.membership.handshake_message().session_id, V, U, PackedByteArray([1]))
		client.game_data_binary_received.emit(V, 1, envelope)
		peer.on_receive = func() -> void:
			client.game_data_binary_received.emit(V, 1, envelope)
			fixture.adapter.detach()
		peer.result_code = I.Code.OK if accepted else I.Code.INVALID_ARGUMENT
		var result: Relay.Result = relay.poll(0)
		context.equal(result.code, Relay.Code.RECEIVE_OVERFLOW, "peer delivery preserves the first failure")
		context.equal(result.received, int(accepted), "account for actual peer acceptance before stopping")
		context.equal(relay.status().received_packets, int(not accepted), "retain only unaccepted input for diagnostics")
		_destroy(fixture)


class ReceivingPeer:
	extends Peer
	var on_receive: Callable
	var result_code: int


	func receive(_packet: Variant, _attributed_sender: Variant, _now_us: Variant, _next_token: Variant = null) -> int:
		on_receive.call()
		return result_code


# Value: protects=idle relay service batches; fails_when=refused frames look like an empty wire; why_new=the SDK hands frames over between polls; seam=SDK public signal
func _traffic(context: RefCounted) -> void:
	var fixture: Dictionary = _build(context)
	context.equal(fixture.relay.idle(), true, "a fresh relay transport is idle")
	context.equal(fixture.relay.poll(0).activity, 0, "an empty wire moves no traffic")
	context.equal(fixture.relay.idle(), true, "an empty wire keeps the transport idle")
	var helpers: RefCounted = Fixtures.new()
	var remote_membership: Membership = helpers._membership(context, V, PackedStringArray([U, V]))
	var remote: Peer = helpers._peer(context, remote_membership)
	var packet: PackedByteArray = remote.drain_outbox()[0].bytes
	var session: PackedByteArray = fixture.membership.handshake_message().session_id
	var envelope: PackedByteArray = Envelope.encode(session, V, U, packet)
	fixture.client.game_data_binary_received.emit(V, 1, envelope)
	context.equal(fixture.relay.status().received_packets, 1, "a delivered frame waits for the next poll")
	context.equal(fixture.relay.idle(), false, "a queued frame keeps the transport busy")
	var delivered: Relay.Result = fixture.relay.poll(1)
	context.equal(delivered.activity, 1, "a delivered frame is traffic")
	context.equal(delivered.received, 1, "a delivered frame reaches the peer")
	context.equal(fixture.relay.poll(2).activity, 0, "a drained wire moves no traffic")
	context.equal(fixture.relay.idle(), true, "a drained wire is idle again")
	fixture.client.game_data_binary_received.emit(W, 1, envelope)
	var refused: Relay.Result = fixture.relay.poll(3)
	context.equal(refused.activity, 1, "a refused frame is still traffic")
	context.equal(refused.received, 0, "a refused frame delivers no input")
	context.equal(fixture.relay.idle(), false, "refused traffic keeps a service batch alive")
	context.equal(fixture.relay.poll(4).activity, 0, "refused traffic is reported once")
	context.equal(fixture.relay.idle(), true, "a refused wire is idle again")
	_destroy(fixture)


class ReplanMesh:
	extends Fixtures.FakeMesh

	func get_multiplayer_peer() -> Object:
		return null


func _addressed_fixture(
	context: RefCounted,
	client: Client,
	entries: Variant,
	controls: Relay.Options,
	follow_replans: bool = false,
	selected_adapter: Adapter = null,
) -> Dictionary:
	var fixture: RefCounted = Fixtures.new()
	var membership: Membership = fixture._membership(context, U, PackedStringArray([U, V, W]))
	var mesh: ReplanMesh = ReplanMesh.new()
	var adapter: Adapter = Adapter.new() if selected_adapter == null else selected_adapter
	context.equal(adapter.attach(client, mesh, membership, follow_replans), OK, "three frozen relay seats")
	var plan: Fixtures.Plan = Fixtures.Plan.new()
	plan.data.topology = "relay"
	plan.data.transport = "relay"
	plan.data.peers.clear()
	if entries != null:
		plan.data.addressed_binary_peers = entries
	client.session_plan.emit(plan)
	var config: SDKConfig = SDKConfig.new()
	var info: Info = Info.new()
	var relay: Relay = Relay.new()
	context.equal(relay.configure_packet_receiver(client, config, info, membership, adapter, _receive_native, controls), Relay.Code.OK, "native relay setup")
	return { "relay": relay, "client": client, "mesh": mesh, "adapter": adapter, "membership": membership, "config": config, "info": info, "plan": plan }


func _receive_native(_player: String, _bytes: PackedByteArray) -> int:
	return 0


func _addressed_controls() -> Relay.Options:
	var controls: Relay.Options = Relay.Options.new()
	controls.max_packet_bytes = 44
	return controls


func _addressed_plan(context: RefCounted) -> void:
	var complete: Array = [{ "player_id": W, "epoch": 4294967295 }, { "player_id": V, "epoch": 1.0 }]
	var alternatives: Array = [
		null,
		{ },
		[],
		[complete[0]],
		[complete[0], complete[0]],
		[complete[0], { "player_id": U, "epoch": 1 }],
		[complete[0], { "player_id": "bad", "epoch": 1 }],
		[complete[0], { "player_id": V }],
		[complete[0], { "player_id": V, "epoch": true }],
		[complete[0], { "player_id": V, "epoch": 0 }],
		[complete[0], { "player_id": V, "epoch": 1.25 }],
		[complete[0], { "player_id": V, "epoch": 4294967296 }],
		[complete[0], { "player_id": V, "epoch": NAN }],
		[complete[0], { "player_id": V, "epoch": "1" }],
		[complete[0], false],
		complete,
	]
	for index: int in alternatives.size():
		var client: AddressedClient = AddressedClient.new()
		var fixture: Dictionary = _addressed_fixture(context, client, alternatives[index], _addressed_controls())
		var packets: Array[Peer.Packet] = [_packet(fixture, 7)]
		context.equal(fixture.relay.enqueue_batch(packets), Relay.Code.OK, "accepted native input")
		context.equal(fixture.relay.poll(0).sent, 1, "one addressed envelope sent")
		var is_private: bool = index == alternatives.size() - 1
		context.equal(client.attempts.size(), int(is_private), "private API requires the complete exact frozen roster")
		context.equal(client.sent.size(), int(not is_private), "malformed and mixed rosters use ordinary relay")
		_destroy(fixture)
	for negotiated: bool in [false, true]:
		var client: AddressedClient = AddressedClient.new()
		client.negotiated = negotiated
		var fixture: Dictionary = _addressed_fixture(context, client, [complete[0]] if negotiated else complete, _addressed_controls())
		var packets: Array[Peer.Packet] = [_packet(fixture, 7)]
		context.equal(fixture.relay.enqueue_batch(packets), Relay.Code.OK, "ordinary lane owns bytes before plan or SDK changes")
		fixture.plan.data.addressed_binary_peers = complete
		client.session_plan.emit(fixture.plan)
		context.equal(fixture.relay.poll(0).sent, 1, "ordinary lane completes after an optional plan refresh")
		context.equal(client.sent.size(), 1, "unnegotiated or originally mixed room stays ordinary")
		context.equal(client.attempts.size(), 0, "server metadata does not upgrade an owned broadcast")
		_destroy(fixture)


func _addressed_gdscript(context: RefCounted) -> void:
	var complete: Array = [{ "player_id": V, "epoch": 2 }, { "player_id": W, "epoch": 3 }]
	for private_route: bool in [false, true]:
		var client: AddressedClient = AddressedClient.new()
		var controls: Relay.Options = _addressed_controls()
		var fixture: Dictionary = _addressed_fixture(context, client, complete if private_route else [complete[0]], controls)
		var relay: Relay = fixture.relay
		relay.detach()
		var peer: Peer = Peer.new()
		context.equal(
			relay.configure(client, fixture.config, fixture.info, fixture.membership, fixture.adapter, peer, controls),
			Relay.Code.OK,
			"configure the GDScript peer route",
		)
		var fallback: Fallback = Fallback.new()
		var configured: int = fallback.configure_replanning(Direct.new(), relay, fixture.membership, fixture.adapter, peer, fixture.mesh, Direct.Options.new())
		context.equal(configured, Relay.Code.WRONG_STATE if private_route else Relay.Code.OK, "only plan-independent relay may rebind direct")
		fallback.detach()
		var packets: Array[Peer.Packet] = [_packet(fixture, 7)]
		context.equal(relay.enqueue_batch(packets), Relay.Code.OK, "queue input for a frozen recipient")
		context.equal(relay.poll(0).sent, 1, "one original envelope is sent")
		var envelope: PackedByteArray = Envelope.encode(fixture.membership.handshake_message().session_id, U, V, PackedByteArray([7]))
		context.equal(client.attempts, [{ "recipient": V, "bytes": envelope }] if private_route else [], "use a private send only for a complete relay plan")
		context.equal(client.sent, [] if private_route else [envelope], "retain ordinary delivery when the plan is incomplete")
		_destroy(fixture)


func _addressed_wire_caps(context: RefCounted) -> void:
	var complete: Array = [{ "player_id": V, "epoch": 2 }, { "player_id": W, "epoch": 3 }]
	for overhead: int in [0, 1, 17]:
		var client: Client = Client.new()
		if overhead != 0:
			client.free()
			client = NegotiatedOnlyClient.new() if overhead == 1 else AddressedClient.new()
		var controls: Relay.Options = _addressed_controls()
		var frame: int = controls.max_packet_bytes + Envelope.HEADER_BYTES + overhead
		controls.max_pending_bytes = frame
		controls.max_socket_buffered_bytes = frame
		var fixture: Dictionary = _addressed_fixture(context, client, complete, controls)
		fixture.relay.detach()
		fixture.config.max_outbound_frame_bytes = frame - 1
		context.equal(
			fixture.relay.configure_packet_receiver(client, fixture.config, fixture.info, fixture.membership, fixture.adapter, _receive_native, controls),
			Relay.Code.TOO_LARGE,
			"SDK outbound cap includes lane overhead",
		)
		fixture.config.max_outbound_frame_bytes = frame
		fixture.config.max_buffered_bytes = frame - 1
		context.equal(
			fixture.relay.configure_packet_receiver(client, fixture.config, fixture.info, fixture.membership, fixture.adapter, _receive_native, controls),
			Relay.Code.TOO_LARGE,
			"SDK socket cap includes lane overhead",
		)
		fixture.config.max_buffered_bytes = frame
		if overhead > 0:
			controls.max_pending_bytes = frame - 1
			context.equal(
				fixture.relay.configure_packet_receiver(client, fixture.config, fixture.info, fixture.membership, fixture.adapter, _receive_native, controls),
				Relay.Code.TOO_LARGE,
				"relay queue cap includes lane overhead",
			)
			controls.max_pending_bytes = frame
			controls.max_socket_buffered_bytes = frame - 1
			context.equal(
				fixture.relay.configure_packet_receiver(client, fixture.config, fixture.info, fixture.membership, fixture.adapter, _receive_native, controls),
				Relay.Code.TOO_LARGE,
				"relay socket cap includes lane overhead",
			)
			controls.max_socket_buffered_bytes = frame
		context.equal(
			fixture.relay.configure_packet_receiver(client, fixture.config, fixture.info, fixture.membership, fixture.adapter, _receive_native, controls),
			Relay.Code.OK,
			"exact lane cap accepted",
		)
		var packets: Array[Peer.Packet] = [_packet(fixture, 9)]
		packets[0].bytes.resize(44)
		var oversized: Array[Peer.Packet] = [packets[0], _packet(fixture, 10)]
		context.equal(fixture.relay.enqueue_batch(oversized), Relay.Code.TOO_LARGE, "even an empty relay queue cannot own both wire frames")
		context.equal(fixture.relay.status().pending_bytes, 0, "oversized wire batch leaves no owned bytes")
		context.equal(fixture.relay.enqueue_batch(packets), Relay.Code.OK, "queue owns exact wire cap")
		context.equal(fixture.relay.status().pending_bytes, frame, "queued wire occupancy")
		context.equal(fixture.relay.enqueue_batch(packets), Relay.Code.BACKPRESSURE, "no queue growth after full wire cap")
		client.transport.buffered = 1
		context.equal(fixture.relay.poll(0).code, Relay.Code.BACKPRESSURE, "one extra buffered byte blocks send")
		client.transport.buffered = 0
		context.equal(fixture.relay.poll(1).sent, 1, "exact buffered cap sends")
		context.equal(fixture.relay.status().pending_bytes, 0, "drain returns exact wire occupancy")
		context.equal(fixture.relay.enqueue_batch(packets), Relay.Code.OK, "queue a second maximum wire frame")
		fixture.config.max_buffered_bytes = frame - 1
		context.equal(fixture.relay.poll(2).code, Relay.Code.BACKPRESSURE, "lowered SDK budget includes negotiated wire overhead")
		context.equal(fixture.relay.status().pending_bytes, frame, "wire frame remains owned until the SDK cap can fit it")
		fixture.config.max_buffered_bytes = frame
		context.equal(fixture.relay.poll(3).sent, 1, "a fitting SDK cap permits the original frame")
		_destroy(fixture)


func _addressed_fences(context: RefCounted) -> void:
	var complete: Array = [{ "player_id": V, "epoch": 2 }, { "player_id": W, "epoch": 3 }]
	var client: AddressedClient = AddressedClient.new()
	var fixture: Dictionary = _addressed_fixture(context, client, complete, _addressed_controls())
	var packets: Array[Peer.Packet] = [_packet(fixture, 7), Peer.Packet.new(fixture.membership.identity(W), PackedByteArray([8]))]
	context.equal(fixture.relay.enqueue_batch(packets), Relay.Code.OK, "queue both private seats")
	var envelope: PackedByteArray = Envelope.encode(fixture.membership.handshake_message().session_id, U, V, PackedByteArray([7]))
	packets[0].bytes[0] = 99
	client.private_code = ERR_BUSY
	context.equal(fixture.relay.poll(0).code, Relay.Code.BACKPRESSURE, "private refusal is retryable")
	context.equal(fixture.relay.status().pending_packets, 2, "private refusal keeps the exact head")
	context.equal(client.sent.size(), 0, "private refusal cannot become broadcast")
	context.equal(client.attempts, [{ "recipient": V, "bytes": envelope }], "private uses the frozen UUID and byte-identical envelope")
	client.private_code = OK
	context.equal(fixture.relay.poll(1).sent, 2, "retry preserves FIFO")
	context.equal(client.attempts[1], client.attempts[0], "private retry descriptor is unchanged")
	context.equal(client.attempts[2].recipient, W, "the next peer remains behind the retry")
	context.equal(fixture.relay.enqueue_batch(packets), Relay.Code.OK, "queue before changed-negotiation fence")
	fixture.plan.data.addressed_binary_peers = [{ "player_id": V, "epoch": 4 }, complete[1]]
	client.session_plan.emit(fixture.plan)
	fixture.plan.data.addressed_binary_peers = complete
	client.session_plan.emit(fixture.plan)
	context.equal(fixture.relay.poll(2).code, Relay.Code.WRONG_STATE, "same UUID changing epoch and returning leaves a fence")
	context.equal(client.attempts.size(), 3, "old-lifetime private packets cannot send")
	context.equal(client.sent.size(), 0, "old-lifetime private packets cannot broadcast")
	_destroy(fixture)

	for changed: Array in [[{ "player_id": V, "epoch": 4 }, complete[1]], [complete[0]]]:
		client = AddressedClient.new()
		fixture = _addressed_fixture(context, client, complete, _addressed_controls(), true)
		var authority: Dictionary = fixture.adapter.status()
		fixture.plan.data.addressed_binary_peers = [complete[1], complete[0]]
		client.session_plan.emit(fixture.plan)
		context.equal(fixture.adapter.status(), authority, "reordering equivalent addressed recipients preserves authority")
		fixture.plan.data.addressed_binary_peers = changed
		client.session_plan.emit(fixture.plan)
		context.equal(fixture.adapter.status().route, "restart_required", "the same generation cannot change addressed authority")
		fixture.plan.data.addressed_binary_peers = complete
		client.session_plan.emit(fixture.plan)
		context.equal(fixture.adapter.status().route, "restart_required", "returning the original addressed plan cannot undo its fence")
		_destroy(fixture)


# Value: protects=owned relay bytes across fresh plans; fails_when=private delivery binds to a retired plan or changes the FIFO head; seam=relay send and SDK plan signal
func _addressed_replans(context: RefCounted) -> void:
	var complete: Array = [{ "player_id": V, "epoch": 2 }, { "player_id": W, "epoch": 3 }]
	var client: AddressedClient = AddressedClient.new()
	var fixture: Dictionary = _addressed_fixture(context, client, complete, _addressed_controls(), true)
	var plan: Fixtures.Plan = fixture.plan
	var relay: Relay = fixture.relay
	var packets: Array[Peer.Packet] = [_packet(fixture, 7)]
	var envelope: PackedByteArray = Envelope.encode(fixture.membership.handshake_message().session_id, U, V, packets[0].bytes)
	context.equal(relay.enqueue_batch(packets), Relay.Code.OK, "retain the first relay envelope")
	client.private_code = ERR_BUSY
	context.equal(relay.poll(0).code, Relay.Code.BACKPRESSURE, "the addressed SDK refuses the original head")
	context.equal(client.attempts, [{ "recipient": V, "bytes": envelope }], "the first attempt uses the complete relay plan")
	packets[0].bytes[0] = 99
	plan.data.generation = "10000000-0000-0000-0000-000000000071"
	plan.data.topology = "mesh"
	plan.data.transport = "webrtc"
	plan.data.peers = [{ "player_id": V, "initiate": true }, { "player_id": W, "initiate": false }]
	client.session_plan.emit(plan)
	client.private_code = OK
	context.equal(relay.poll(1).sent, 1, "a fresh mesh plan continues addressed relay")
	context.equal(client.attempts, [{ "recipient": V, "bytes": envelope }, { "recipient": V, "bytes": envelope }], "mesh fallback sends the exact refused head")
	context.equal(client.sent.size(), 0, "a complete mesh plan avoids broadcast copies")
	context.equal(relay.status().pending_bytes, 0, "acceptance releases the full reserved size")

	context.equal(relay.enqueue_batch(packets), Relay.Code.OK, "own another envelope before capabilities change")
	plan.data.generation = "10000000-0000-0000-0000-000000000072"
	plan.data.addressed_binary_peers = [complete[0]]
	client.session_plan.emit(plan)
	context.equal(relay.poll(2).sent, 1, "an incomplete plan uses broadcast")
	context.equal(client.sent, [Envelope.encode(fixture.membership.handshake_message().session_id, U, V, packets[0].bytes)], "broadcast sends the retained bytes")

	context.equal(relay.enqueue_batch(packets), Relay.Code.OK, "retain bytes before epoch changes")
	plan.data.generation = "10000000-0000-0000-0000-000000000073"
	plan.data.addressed_binary_peers = [{ "player_id": V, "epoch": 4 }]
	client.session_plan.emit(plan)
	context.equal(relay.poll(3).code, Relay.Code.WRONG_STATE, "even a partial list cannot move output to a replacement epoch")
	context.equal(client.attempts.size(), 2, "epoch change reaches neither SDK send")
	context.equal(client.sent.size(), 1, "epoch change reaches neither SDK send")
	_destroy(fixture)

	client = AddressedClient.new()
	fixture = _addressed_fixture(context, client, complete, _addressed_controls(), true)
	packets = [_packet(fixture, 12)]
	context.equal(fixture.relay.enqueue_batch(packets), Relay.Code.OK, "queue before malformed recipient authority")
	fixture.plan.data.generation = "10000000-0000-0000-0000-000000000074"
	fixture.plan.data.addressed_binary_peers = [{ "player_id": V, "epoch": 4 }, complete[1], complete[0]]
	client.session_plan.emit(fixture.plan)
	context.equal(fixture.relay.poll(4).code, Relay.Code.WRONG_STATE, "malformed authority cannot bypass the epoch check")
	context.equal(client.attempts.is_empty() and client.sent.is_empty(), true, "malformed authority publishes no retained bytes")
	_destroy(fixture)


func _addressed_reentry(context: RefCounted) -> void:
	var complete: Array = [{ "player_id": V, "epoch": 2 }, { "player_id": W, "epoch": 3 }]
	var client: AddressedClient = AddressedClient.new()
	var fixture: Dictionary = _addressed_fixture(context, client, complete, _addressed_controls())
	var packets: Array[Peer.Packet] = [_packet(fixture, 7)]
	context.equal(fixture.relay.enqueue_batch(packets), Relay.Code.OK, "own a packet before the buffer read")
	client.transport.on_buffered = func() -> void:
		client.on_identity = fixture.relay.detach
	var detached: Relay.Result = fixture.relay.poll(0)
	context.equal(detached.code, Relay.Code.WRONG_STATE, "deferred detach stops the poll")
	context.equal(detached.sent, 0, "identity callback detaches before the SDK call")
	context.equal(client.attempts.size(), 0, "detach in the dynamic gate prevents private emission")
	context.equal(fixture.relay.status().pending_packets, 0, "deferred detach clears queue after unwind")
	_destroy(fixture)

	for during_gate: bool in [false, true]:
		client = AddressedClient.new()
		fixture = _addressed_fixture(context, client, complete, _addressed_controls())
		packets = [_packet(fixture, 8)]
		context.equal(fixture.relay.enqueue_batch(packets), Relay.Code.OK, "own a packet before the transport replacement")
		var replacement: Transport = Transport.new()
		replacement.buffered = 262144
		var swap: Callable = func() -> void:
			client.transport = replacement
		var gated_swap: Callable = func() -> void:
			client.on_identity = swap
		client.transport.on_buffered = gated_swap if during_gate else swap
		var replaced: Relay.Result = fixture.relay.poll(0)
		context.equal(replaced.code, Relay.Code.SDK_FAILURE, "transport replaced during %s" % ("identity gate" if during_gate else "buffer read"))
		context.equal(client.attempts.size(), 0, "a different physical socket cannot use the old socket budget")
		context.equal(fixture.relay.status().pending_packets, 1, "the unsent packet remains owned")
		_destroy(fixture)

	for send_result: Error in [OK, ERR_BUSY]:
		client = AddressedClient.new()
		client.private_code = send_result
		fixture = _addressed_fixture(context, client, complete, _addressed_controls())
		packets = [_packet(fixture, 9)]
		context.equal(fixture.relay.enqueue_batch(packets), Relay.Code.OK, "own one packet before send reentry")
		client.on_send = func() -> void:
			fixture.plan.data.addressed_binary_peers = [{ "player_id": V, "epoch": 4 }, complete[1]]
			client.session_plan.emit(fixture.plan)
		var fenced: Relay.Result = fixture.relay.poll(0)
		context.equal(fenced.code, Relay.Code.WRONG_STATE, "send callback publishes the expired plan immediately")
		context.equal(fenced.sent, int(send_result == OK), "account for an accepted send before the fence")
		context.equal(fixture.relay.status().pending_packets, int(send_result == ERR_BUSY), "retain only an unaccepted send")
		context.equal(client.attempts.size(), 1, "an expired plan cannot dispatch a second send")
		context.equal(client.sent.size(), 0, "a refused or invalidated private send cannot broadcast")
		_destroy(fixture)

	client = AddressedClient.new()
	fixture = _addressed_fixture(context, client, complete, _addressed_controls())
	packets = [_packet(fixture, 10), _packet(fixture, 11)]
	context.equal(fixture.relay.enqueue_batch(packets), Relay.Code.OK, "own a head and tail before synchronous detach")
	client.on_send = func() -> void:
		context.equal(fixture.relay.poll(0).code, Relay.Code.INVALID_ARGUMENT, "nested poll cannot start a send")
		context.equal(fixture.relay.enqueue_batch(packets), Relay.Code.WRONG_STATE, "nested enqueue cannot take ownership")
		fixture.relay.detach()
		context.equal(fixture.relay.status().pending_packets, 2, "active send owns data until its SDK call returns")
	var stopped: Relay.Result = fixture.relay.poll(0)
	context.equal(stopped.code, Relay.Code.WRONG_STATE, "synchronous send detach is surfaced")
	context.equal(stopped.sent, 1, "SDK accepted the head before deferred cleanup")
	context.equal(client.attempts.size(), 1, "detaching send cannot dispatch the tail")
	context.equal(fixture.relay.status().pending_packets, 0, "deferred cleanup releases the queue")
	context.equal(client.get_signal_connection_list("game_data_binary_received").size(), 0, "deferred cleanup releases the signal")
	_destroy(fixture)

	client = AddressedClient.new()
	fixture = _addressed_fixture(context, client, complete, _addressed_controls())
	packets = [_packet(fixture, 12)]
	context.equal(fixture.relay.enqueue_batch(packets), Relay.Code.OK, "own a frame before the SDK lifetime check")
	var frame: int = Envelope.HEADER_BYTES + packets[0].bytes.size() + 17
	var lower_budget: Callable = func() -> void:
		fixture.config.max_buffered_bytes = frame - 1
	client.transport.on_buffered = func() -> void:
		client.on_identity = lower_budget
	context.equal(fixture.relay.poll(0).code, Relay.Code.BACKPRESSURE, "the new cap applies immediately after the lifetime check")
	context.equal(client.attempts.size(), 0, "an older budget cannot dispatch the frame")
	context.equal(fixture.relay.status().pending_packets, 1, "the frame stays owned under the new budget")
	_destroy(fixture)

	client = AddressedClient.new()
	fixture = _addressed_fixture(context, client, complete, _addressed_controls(), true)
	packets = [_packet(fixture, 13), _packet(fixture, 14)]
	context.equal(fixture.relay.enqueue_batch(packets), Relay.Code.OK, "own two frames before checking send order")
	var config: SDKConfig = fixture.config
	var schedule_budget_change: Callable = func() -> void:
		client.on_identity = func() -> void:
			config.max_buffered_bytes = frame - 1
	client.transport.on_buffered = func() -> void:
		client.on_identity = schedule_budget_change
	client.on_send = func() -> void:
		context.equal(config.max_buffered_bytes >= frame, true, "no callback invalidates the byte budget before the SDK send")
	var ordered: Relay.Result = fixture.relay.poll(0)
	context.equal(ordered.sent, 1, "the SDK accepts the first frame under its valid budget")
	context.equal(ordered.code, Relay.Code.BACKPRESSURE, "the reduced budget holds the second frame")
	context.equal(fixture.relay.status().pending_packets, 1, "the second frame remains owned")
	_destroy(fixture)
	_send_lifetime_getters(context)


func _send_lifetime_getters(context: RefCounted) -> void:
	var complete: Array = [{ "player_id": V, "epoch": 2 }, { "player_id": W, "epoch": 3 }]
	for transport_getter: bool in [false, true]:
		var client: AddressedClient = AddressedClient.new()
		var fixture: Dictionary = _addressed_fixture(context, client, complete, _addressed_controls(), true)
		var adapter: Adapter = fixture.adapter
		var relay: Relay = fixture.relay
		var packets: Array[Peer.Packet] = [_packet(fixture, 14)]
		context.equal(relay.enqueue_batch(packets), Relay.Code.OK, "queue output before the late getter")
		var replace: Callable = func() -> void:
			adapter.detach()
			context.equal(adapter.attach(client, fixture.mesh, fixture.membership, true), OK, "reattach during the getter")
			client.session_plan.emit(fixture.plan)
		if transport_getter:
			client.transport.on_buffered = func() -> void:
				client.on_transport_read = replace
		else:
			fixture.config.on_buffered_limit = replace
		var result: Relay.Result = relay.poll(0)
		context.equal(result.code, Relay.Code.WRONG_STATE, "late getter cannot authorize a replacement attachment")
		context.equal(result.sent, 0, "the late getter cannot send queued bytes")
		context.equal(relay.status().pending_packets, 1, "retain the unsent packet until cleanup")
		context.equal(client.attempts.size() + client.sent.size(), 0, "no SDK send after late getter replacement")
		_destroy(fixture)


# Value: protects=single setup owner; fails_when=an SDK getter starts a second binding or resurrects a canceled one; seam=public configuration
func _setup_ownership(context: RefCounted) -> void:
	for mode: String in ["continue", "cancel", "adapter_detach", "limit_changed", "late_limit_changed", "format_getter", "server_limit_changed"]:
		var cancel: bool = mode != "continue"
		var fixture: Dictionary = _build(context)
		var relay: Relay = fixture.relay
		relay.detach()
		var options: Relay.Options = Relay.Options.new()
		options.max_packet_bytes = 512
		fixture.config.on_buffered_limit = func() -> void:
			var nested: int = relay.configure(fixture.client, fixture.config, fixture.info, fixture.membership, fixture.adapter, fixture.peer, options)
			context.equal(nested, Relay.Code.WRONG_STATE, "nested setup cannot publish a binding")
			if mode == "cancel":
				relay.detach()
			elif mode == "server_limit_changed":
				fixture.info.max_outbound_message_size = 1
		if mode == "adapter_detach":
			fixture.info.on_outbound_limit = fixture.adapter.detach
		elif mode == "limit_changed":
			fixture.info.on_outbound_limit = func() -> void:
				fixture.config.max_inbound_frame_bytes = 1
		elif mode in ["late_limit_changed", "format_getter"]:
			var lower_limit: Callable = func() -> void:
				fixture.config.max_inbound_frame_bytes = 1
			fixture.info.on_outbound_limit = func() -> void:
				if mode == "format_getter":
					fixture.config.on_format = func() -> void:
						fixture.config.on_buffered_limit = lower_limit
				else:
					fixture.config.on_buffered_limit = lower_limit
		var code: int = relay.configure(fixture.client, fixture.config, fixture.info, fixture.membership, fixture.adapter, fixture.peer, options)
		var expected: int = Relay.Code.OK
		if cancel:
			expected = Relay.Code.TOO_LARGE if mode == "limit_changed" else Relay.Code.WRONG_STATE
		context.equal(code, expected, "only a live outer setup with sufficient limits commits")
		context.equal(fixture.client.get_signal_connection_list("game_data_binary_received").size(), 0 if cancel else 1, "only a committed binding connects ingress")
		if mode == "adapter_detach":
			context.equal(fixture.adapter.attach(fixture.client, fixture.mesh, fixture.membership), OK, "fresh adapter attachment")
			var plan: Fixtures.Plan = Fixtures.Plan.new()
			plan.data.topology = "relay"
			plan.data.transport = "relay"
			plan.data.peers.clear()
			fixture.client.session_plan.emit(plan)
		if mode in ["limit_changed", "late_limit_changed", "format_getter"]:
			fixture.config.max_inbound_frame_bytes = 4096
		if mode == "server_limit_changed":
			fixture.info.max_outbound_message_size = 4096
		if cancel:
			var retry: int = relay.configure(fixture.client, fixture.config, fixture.info, fixture.membership, fixture.adapter, fixture.peer, options)
			context.equal(retry, Relay.Code.OK, "fresh setup can retry after cancellation")
		var packets: Array[Peer.Packet] = [_packet(fixture, 42)]
		context.equal(relay.enqueue_batch(packets), Relay.Code.OK, "fresh binding owns packets")
		context.equal(relay.poll(0).sent, 1, "fresh binding sends")
		_destroy(fixture)


class Client:
	extends Fixtures.FakeClient
	signal game_data_binary_received(from_uuid: String, encoding: int, bytes: PackedByteArray)
	var on_transport_read: Callable
	var transport: Transport = Transport.new():
		get:
			if on_transport_read.is_valid():
				var callback: Callable = on_transport_read
				on_transport_read = Callable()
				callback.call()
			return transport
	var busy: bool = false
	var sent: Array[PackedByteArray] = []


	func send_game_data_binary(bytes: PackedByteArray) -> Error:
		if busy:
			return ERR_BUSY
		sent.append(bytes.duplicate())
		return OK


class NegotiatedOnlyClient:
	extends Client

	var negotiated: bool = true


	func has_addressed_binary_game_data() -> bool:
		return negotiated


class AddressedClient:
	extends NegotiatedOnlyClient

	var private_code: Error = OK
	var attempts: Array[Dictionary] = []
	var on_identity: Callable
	var on_send: Callable


	func get_player_id() -> String:
		if on_identity.is_valid():
			var callback: Callable = on_identity
			on_identity = Callable()
			callback.call()
		return super.get_player_id()


	func send_game_data_binary_to(recipient: String, bytes: PackedByteArray) -> Error:
		attempts.append({ "recipient": recipient, "bytes": bytes.duplicate() })
		if on_send.is_valid():
			on_send.call()
		return private_code


class Transport:
	extends RefCounted
	var buffered: int = 0
	var max_packets_per_poll: int = 256
	var can_receive_packet: Callable
	var on_buffered: Callable = Callable()


	func get_buffered_amount() -> int:
		if on_buffered.is_valid():
			on_buffered.call()
		return buffered


class SDKConfig:
	extends RefCounted
	var on_format: Callable
	var game_data_format: String = "message_pack":
		get:
			if on_format.is_valid():
				var callback: Callable = on_format
				on_format = Callable()
				callback.call()
			return game_data_format
	var decode_msgpack_payloads: bool = false
	var max_inbound_packets_per_poll: int = 2
	var on_buffered_limit: Callable
	var max_buffered_bytes: int = 1024:
		get:
			if on_buffered_limit.is_valid():
				var callback: Callable = on_buffered_limit
				on_buffered_limit = Callable()
				callback.call()
			return max_buffered_bytes
	var max_outbound_frame_bytes: int = 1024
	var max_inbound_frame_bytes: int = 4096


class Info:
	extends RefCounted
	var protocol_version: int = 3
	var on_outbound_limit: Callable
	var max_outbound_message_size: int = 4096:
		get:
			if on_outbound_limit.is_valid():
				var callback: Callable = on_outbound_limit
				on_outbound_limit = Callable()
				callback.call()
			return max_outbound_message_size
	var formats: Array[String] = ["message_pack"]


	func to_dict() -> Dictionary:
		return { "game_data_formats": formats, "protocol_version": protocol_version }
