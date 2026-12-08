extends RefCounted

# Value: protects=configured MessagePack payload fits server admission; fails_when=setup ignores the advertised cap or counts carrier bytes; seam=public relay setup

const F = preload("res://tests/unit/test_signalfish_relay.gd")
const Relay = F.Relay # gdlint-ignore constant-name
const Envelope = F.Envelope # gdlint-ignore constant-name
const Peer = F.Peer # gdlint-ignore constant-name
const U: String = F.U
const V: String = F.V
const W: String = F.W


func cases() -> PackedStringArray:
	return PackedStringArray(["server_payload_allowance"])


func run_case(_name: String, context: RefCounted) -> void:
	var helper: RefCounted = F.new()
	var complete: Array = [{ "player_id": V, "epoch": 2 }, { "player_id": W, "epoch": 3 }]
	for overhead: int in [0, 1, 17]:
		var client: F.Client = F.Client.new()
		if overhead != 0:
			client.free()
			client = F.NegotiatedOnlyClient.new() if overhead == 1 else F.AddressedClient.new()
		var options: Relay.Options = helper._addressed_controls()
		var payload_size: int = options.max_packet_bytes + Envelope.HEADER_BYTES
		var fixture: Dictionary = helper._addressed_fixture(context, client, complete, options)
		var relay: Relay = fixture.relay
		relay.detach()
		fixture.info = Info.new()
		fixture.info.raw_fields = { "game_data_limits": [{ "encoding": "message_pack", "max_bytes": float(payload_size - 1) }] }
		var code: int = relay.configure_packet_receiver(client, fixture.config, fixture.info, fixture.membership, fixture.adapter, helper._receive_native, options)
		context.equal(code, Relay.Code.TOO_LARGE, "one byte over disclosed server payload cap refuses setup")
		context.equal(client.get_signal_connection_list("game_data_binary_received").size(), 0, "refused setup installs no ingress observer")
		var packets: Array[Peer.Packet] = [helper._packet(fixture, 91)]
		packets[0].bytes.resize(options.max_packet_bytes)
		context.equal(relay.enqueue_batch(packets), Relay.Code.WRONG_STATE, "refused setup cannot own output")
		context.equal(relay.status().pending_bytes, 0, "refused setup keeps the queue empty")
		relay.detach()
		fixture.info.raw_fields.game_data_limits[0].max_bytes = float(payload_size)
		code = relay.configure_packet_receiver(client, fixture.config, fixture.info, fixture.membership, fixture.adapter, helper._receive_native, options)
		context.equal(code, Relay.Code.OK, "exact server payload cap excludes the carrier")
		context.equal(relay.enqueue_batch(packets), Relay.Code.OK, "exact payload can queue")
		context.equal(relay.status().pending_bytes, payload_size + overhead, "queue sizing still counts the carrier")
		context.equal(relay.poll(0).sent, 1, "send the exact admitted payload")
		var envelope: PackedByteArray = Envelope.encode(fixture.membership.handshake_message().session_id, U, V, packets[0].bytes)
		if overhead == 17:
			context.equal(client.attempts, [{ "recipient": V, "bytes": envelope }], "private send preserves exact envelope")
		else:
			context.equal(client.sent, [envelope], "broadcast preserves exact envelope")
		helper._destroy(fixture)

	var fixture: Dictionary = helper._build(context)
	var relay: Relay = fixture.relay
	relay.detach()
	fixture.info = Info.new()
	var options: Relay.Options = Relay.Options.new()
	options.max_packet_bytes = 512
	var valid_row: Dictionary = { "encoding": "message_pack", "max_bytes": 569 }
	var oversized_disclosure: Array = []
	oversized_disclosure.resize(17)
	oversized_disclosure.fill(valid_row)
	var invalid: Array = [
		null,
		{ },
		[],
		oversized_disclosure,
		[null],
		[{ }, valid_row],
		[valid_row, valid_row],
		[{ "encoding": 1, "max_bytes": 569 }],
		[{ "encoding": "", "max_bytes": 569 }],
	]
	for cap: Variant in [0, -1, 568.5, "569", true, INF, NAN, 67108865]:
		invalid.append([{ "encoding": "message_pack", "max_bytes": cap }])
	for disclosure: Variant in invalid:
		fixture.info.raw_fields = { "game_data_limits": disclosure }
		var code: int = relay.configure(fixture.client, fixture.config, fixture.info, fixture.membership, fixture.adapter, fixture.peer, options)
		context.equal(code, Relay.Code.INVALID_ARGUMENT, "malformed bounded payload disclosure refuses setup")
		context.equal(fixture.client.get_signal_connection_list("game_data_binary_received").size(), 0, "malformed disclosure installs no ingress observer")
		relay.detach()
	fixture.info.raw_fields = { "game_data_limits": [{ "encoding": "message_pack", "max_bytes": 568 }] }
	fixture.config.on_format = func() -> void:
		fixture.info.raw_fields.clear()
	var changed: int = relay.configure(fixture.client, fixture.config, fixture.info, fixture.membership, fixture.adapter, fixture.peer, options)
	context.equal(changed, Relay.Code.WRONG_STATE, "setup refuses a cap removed after the first SDK observation")
	context.equal(fixture.client.get_signal_connection_list("game_data_binary_received").size(), 0, "changed cap installs no ingress observer")
	relay.detach()
	fixture.config.on_buffered_limit = func() -> void:
		fixture.info.raw_fields = { "game_data_limits": [{ "encoding": "message_pack", "max_bytes": 568 }] }
	var tightened: int = relay.configure(fixture.client, fixture.config, fixture.info, fixture.membership, fixture.adapter, fixture.peer, options)
	context.equal(tightened, Relay.Code.WRONG_STATE, "setup refuses a cap tightened between setup observations")
	context.equal(fixture.client.get_signal_connection_list("game_data_binary_received").size(), 0, "late cap installs no ingress observer")
	relay.detach()
	fixture.info.raw_fields.clear()
	fixture.config.on_buffered_limit = func() -> void:
		fixture.info.on_to_dict = func() -> void:
			fixture.config.max_outbound_frame_bytes = 1
	var lowered_frame: int = relay.configure(fixture.client, fixture.config, fixture.info, fixture.membership, fixture.adapter, fixture.peer, options)
	context.equal(lowered_frame, Relay.Code.WRONG_STATE, "setup observes a frame cap lowered by the final ProtocolInfo read")
	context.equal(fixture.client.get_signal_connection_list("game_data_binary_received").size(), 0, "lowered frame cap installs no ingress observer")
	relay.detach()
	fixture.config.max_outbound_frame_bytes = 1024
	var retired_info: NodeInfo = NodeInfo.new()
	fixture.config.on_buffered_limit = func() -> void:
		fixture.config.on_buffered_limit = retired_info.free
	var retired: int = relay.configure(fixture.client, fixture.config, retired_info, fixture.membership, fixture.adapter, fixture.peer, options)
	context.equal(retired, Relay.Code.WRONG_STATE, "setup refuses a protocol info object freed during its final SDK read")
	context.equal(fixture.client.get_signal_connection_list("game_data_binary_received").size(), 0, "retired protocol info installs no ingress observer")
	relay.detach()
	for fields: Dictionary in [{ }, { "game_data_limits": [{ "encoding": "json", "max_bytes": 1 }] }]:
		fixture.info.raw_fields = fields
		var code: int = relay.configure(fixture.client, fixture.config, fixture.info, fixture.membership, fixture.adapter, fixture.peer, options)
		context.equal(code, Relay.Code.OK, "omitted and unrelated encoding caps preserve MessagePack setup")
		relay.detach()
	helper._destroy(fixture)
	context.finish()


class Info:
	extends F.Info

	var raw_fields: Dictionary = { }
	var on_to_dict: Callable


	func to_dict() -> Dictionary:
		if on_to_dict.is_valid():
			var callback: Callable = on_to_dict
			on_to_dict = Callable()
			callback.call()
		var data: Dictionary = super.to_dict()
		data.merge(raw_fields)
		return data


class NodeInfo:
	extends Node

	var protocol_version: int = 3
	var max_outbound_message_size: int = 4096


	func to_dict() -> Dictionary:
		return { "game_data_formats": ["message_pack"], "protocol_version": protocol_version }
