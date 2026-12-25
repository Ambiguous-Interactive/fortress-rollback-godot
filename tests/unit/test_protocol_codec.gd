extends RefCounted

# Value: protects=untrusted packet bounds and canonical fields; fails_when=wire drift or malformed bytes accepted; why_new=first protocol codec; seam=none
const Codec = preload("res://addons/fortress_rollback/protocol/protocol_codec.gd")
const Types = preload("res://addons/fortress_rollback/protocol/protocol_types.gd")
const ProtocolReader = preload("res://addons/fortress_rollback/protocol/protocol_reader.gd")
const Endpoint = preload("res://addons/fortress_rollback/protocol/input_endpoint.gd")
const EndpointTypes = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")
const LifecycleTypes = preload("res://addons/fortress_rollback/protocol/lifecycle_types.gd")
const HandshakeTypes = preload("res://addons/fortress_rollback/protocol/handshake_types.gd")
const EndpointFixture = preload("res://tests/unit/test_input_endpoint.gd")


func cases() -> PackedStringArray:
	return PackedStringArray(
		[
			"golden",
			"barrier_golden",
			"truncation",
			"malformed",
			"limits",
			"types",
			"ownership",
			"semantics",
			"hostile_bytes",
			"bounded_wire_admission",
			"decode_gate",
			"arbitrary_bytes",
		]
	)


func run_case(name: String, context: RefCounted) -> void:
	match name:
		"golden":
			_golden(context)
		"barrier_golden":
			_barrier_golden(context)
		"truncation":
			_truncation(context)
		"malformed":
			_malformed(context)
		"limits":
			_limits(context)
		"types":
			_types(context)
		"ownership":
			_ownership(context)
		"semantics":
			_semantics(context)
		"hostile_bytes":
			_hostile_bytes(context)
		"bounded_wire_admission":
			_bounded_wire_admission(context)
		"decode_gate":
			_decode_gate(context)
		"arbitrary_bytes":
			_arbitrary_bytes(context)
	context.finish()


func _fixtures() -> Dictionary:
	var fixture: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://tests/fixtures/protocol/golden.json"))
	for key: String in fixture.packets:
		fixture.packets[key] = "".join(fixture.packets[key])
	return fixture


func _message(kind: int) -> Types.Message:
	var message: Types.Message = Types.Message.new()
	message.kind = kind
	message.session_id = "000102030405060708090a0b0c0d0e0f".hex_decode()
	message.sender_id = "1011121314151617".hex_decode()
	message.connection_id = "18191a1b1c1d1e1f".hex_decode()
	message.token = "202122232425262728292a2b2c2d2e2f".hex_decode()
	message.config_digest = "3031323334353637".hex_decode()
	message.start_frame = 3
	message.ack_frame = -1
	message.frame_count = 2
	message.players = PackedByteArray([0, 1])
	var first: RefCounted = Types.Status.new()
	first.last_frame = -1
	var second: RefCounted = Types.Status.new()
	second.disconnected = true
	second.last_frame = 2147483647
	second.epoch = 65535
	message.statuses.append(first)
	message.statuses.append(second)
	message.data = PackedByteArray([0, 255, 128, 1])
	message.frame_advantage = -32768
	message.frame = 2147483647
	message.checksum = message.token.duplicate()
	message.reason = 255
	message.round_seq = 4294967295
	message.floors = PackedInt32Array([-1, 2147483647])
	return message


func _golden(context: RefCounted) -> void:
	var fixture: Dictionary = _fixtures()
	var limits: Types.Limits = Types.Limits.new()
	for kind: int in range(1, 12):
		_assert_golden(context, fixture, str(kind), _message(kind), limits)
	context.bytes_equal(Codec.encode_config(Types.Config.new(), limits).bytes, fixture.config.hex_decode(), 0, "config golden")


func _barrier_golden(context: RefCounted) -> void:
	var fixture: Dictionary = _fixtures()
	var limits: Types.Limits = Types.Limits.new()
	limits.player_count = 4

	var report: Types.Message = _barrier_message(2, 1, 0x0102038b, 0x01020303)
	report.witnessed = 1
	report.chunk_count = 17
	report.bytes = "010201ffffffffffffffff03040302018b030201".hex_decode()
	_assert_golden(context, fixture, "12_inventory_report", report, limits)

	var plan: Types.Message = _barrier_message(1, 5, 0x0102038c, 0x01020304)
	plan.cut_digest = 0x123456789abcdef0
	# The plan assigns slot 2 a 272-byte budget, leaving two bytes in the final chunk.
	plan.bytes = "021001".hex_decode()
	_assert_golden(context, fixture, "12_history_plan", plan, limits)

	var chunk: Types.Message = _barrier_message(3, 5, 0x0102038c, 0x01020304)
	chunk.available_through = 2
	chunk.chunk_index = 1
	chunk.chunk_count = 2
	chunk.bytes = "80ff".hex_decode()
	_assert_golden(context, fixture, "12_history_chunk", chunk, limits)


func _barrier_message(phase: int, stage: int, cut: int, bound: int) -> Types.Message:
	var message: Types.Message = _message(Types.Kind.DROP_BARRIER)
	message.phase = phase
	message.stage = stage
	message.reason = 0
	message.coordinator_generation = 0x1234
	message.operation = 0x89abcdef
	message.target_set_digest = 0x725364758697a8b9
	message.participants_digest = 0x6fedcba987654321
	message.cut = cut
	message.bound = bound
	message.data = "01785603bc9a".hex_decode()
	return message


func _assert_golden(context: RefCounted, fixture: Dictionary, key: String, message: Types.Message, limits: Types.Limits) -> void:
	var expected: PackedByteArray = fixture.packets[key].hex_decode()
	var encoded: Types.Result = Codec.encode(message, limits)
	context.equal(encoded.code, 0, "golden encode " + key)
	context.bytes_equal(encoded.bytes, expected, message.kind, "independent golden " + key)
	var decoded: Types.Result = Codec.decode(expected, limits)
	context.equal(decoded.code, Types.Code.OK, "golden decode " + key)
	if decoded.code == Types.Code.OK:
		context.equal(decoded.message.kind, message.kind, "kind preserved " + key)
		var projected: Types.Result = Codec.semantic_projection(decoded.message, limits)
		context.equal(projected.code, Types.Code.OK, "projection validated " + key)
		var projection: String = JSON.stringify(_integers(fixture.projections[key]), "", true)
		context.equal(JSON.stringify(projected.projection, "", true), projection, "independent semantic projection " + key)
		context.bytes_equal(Codec.encode(decoded.message, limits).bytes, expected, message.kind, "canonical round trip " + key)
	context.state(message.kind, encoded.bytes)


func _truncation(context: RefCounted) -> void:
	var limits: Types.Limits = Types.Limits.new()
	var packets: Dictionary = _fixtures().packets
	for key: String in packets:
		limits.player_count = 4 if key.begins_with("12_") else 2
		var packet: PackedByteArray = packets[key].hex_decode()
		for size: int in range(packet.size()):
			context.equal(Codec.decode(packet.slice(0, size), limits).code != 0, true, "truncation %s %d/%d" % [key, size, packet.size()])
		packet.append(0)
		context.equal(Codec.decode(packet, limits).code != 0, true, "trailing garbage " + key)


func _mutated(context: RefCounted, kind: int, offset: int, replacement: PackedByteArray, label: String) -> void:
	var packet: PackedByteArray = _fixtures().packets[str(kind)].hex_decode()
	for index: int in range(replacement.size()):
		packet[offset + index] = replacement[index]
	context.equal(Codec.decode(packet, Types.Limits.new()).code != 0, true, label)


func _malformed(context: RefCounted) -> void:
	_mutated(context, 8, 0, PackedByteArray([0]), "bad magic")
	_mutated(context, 8, 4, PackedByteArray([Codec.VERSION + 1, 0]), "unsupported version")
	_mutated(context, 8, 6, PackedByteArray([0]), "zero kind")
	_mutated(context, 8, 6, PackedByteArray([255]), "unknown kind")
	_mutated(context, 8, 7, PackedByteArray([1]), "reserved flags")
	_mutated(context, 8, 40, PackedByteArray([255, 255, 255, 255]), "hostile payload size")
	_mutated(context, 3, 44, PackedByteArray([255, 255, 255, 255]), "null input start")
	_mutated(context, 3, 48, PackedByteArray([254, 255, 255, 255]), "invalid ack negative")
	_mutated(context, 3, 52, PackedByteArray([0, 0]), "zero frames")
	_mutated(context, 3, 52, PackedByteArray([255, 255]), "hostile frames")
	_mutated(context, 3, 54, PackedByteArray([255]), "hostile player count")
	_mutated(context, 3, 55, PackedByteArray([1, 0]), "unsorted players")
	_mutated(context, 3, 55, PackedByteArray([0, 0]), "duplicate players")
	_mutated(context, 3, 56, PackedByteArray([2]), "outside roster player")
	_mutated(context, 3, 57, PackedByteArray([255]), "hostile status count")
	_mutated(context, 3, 58, PackedByteArray([2]), "invalid bool")
	_mutated(context, 3, 59, PackedByteArray([254, 255, 255, 255]), "invalid status negative")
	_mutated(context, 3, 72, PackedByteArray([255, 255, 255, 255]), "hostile data count")
	_mutated(context, 7, 44, PackedByteArray([255, 255, 255, 255]), "null checksum frame")
	_mutated(context, 1, 65, PackedByteArray([0]), "zero config players")
	_mutated(context, 1, 66, PackedByteArray([255, 255, 255, 255]), "hostile config width")
	_mutated(context, 11, 48, PackedByteArray([255]), "hostile floor count")
	_mutated(context, 11, 49, PackedByteArray([254, 255, 255, 255]), "invalid floor negative")


func _limits(context: RefCounted) -> void:
	var limits: RefCounted = Types.Limits.new()
	var packet: PackedByteArray = _fixtures().packets["3"].hex_decode()
	limits.max_packet_bytes = packet.size()
	context.equal(Codec.decode(packet, limits).code, 0, "exact packet cap")
	limits.max_packet_bytes = packet.size() - 1
	context.equal(Codec.decode(packet, limits).code != 0, true, "one above packet cap")
	limits = Types.Limits.new()
	limits.max_input_frames = 1
	context.equal(Codec.decode(packet, limits).code != 0, true, "negotiated frame cap")
	limits = Types.Limits.new()
	limits.input_width = 2
	context.equal(Codec.decode(packet, limits).code != 0, true, "negotiated width mismatch")
	for field: String in ["expected_session_id", "expected_sender_id", "expected_connection_id"]:
		limits = Types.Limits.new()
		limits.set(field, PackedByteArray([255]))
		context.equal(Codec.decode(packet, limits).code != 0, true, "invalid identity width " + field)
		limits.set(field, _message(3).get(field.trim_prefix("expected_")).duplicate())
		context.equal(Codec.decode(packet, limits).code, 0, "matching identity " + field)
		limits.get(field)[0] = 255
		context.equal(Codec.decode(packet, limits).code != 0, true, "mismatched identity " + field)
	var message: RefCounted = _message(3)
	limits = Types.Limits.new()
	message.frame_count = limits.max_input_frames
	message.data.resize(message.frame_count * 2)
	context.equal(Codec.encode(message, limits).code, 0, "maximum frame count")
	message.start_frame = 2147483647
	context.equal(Codec.encode(message, limits).code != 0, true, "frame range overflow")

	limits = Types.Limits.new()
	limits.player_count = 8
	limits.input_width = 65536
	limits.max_packet_bytes = 1048576
	var config: RefCounted = Types.Config.new()
	config.player_count = 8
	config.input_width = 65536
	config.neutral_input.resize(65536)
	config.roster.clear()
	for slot: int in range(8):
		config.roster.append(PackedByteArray([slot, 0, 0, 0, 0, 0, 0, 0]))
	config.fps = 4294967295
	config.max_prediction = 128
	config.input_delay = 65535
	config.desync_interval = 4294967295
	config.input_format = 4294967295
	config.snapshot_format = 4294967295
	config.checksum_algorithm = 4294967295
	config.queue_capacity = 65536
	message = _message(1)
	message.config = config
	var encoded: RefCounted = Codec.encode(message, limits)
	context.equal(encoded.code, 0, "maximum configuration bounds")
	if encoded.code == 0:
		var decoded: RefCounted = Codec.decode(encoded.bytes, limits)
		context.equal(decoded.code, 0, "maximum config decode")
		if decoded.code == 0:
			context.equal(Codec.configuration_matches(config, decoded.message.config, limits), true, "maximum config semantic projection")
	config.input_delay = 65536
	context.equal(Codec.encode(message, limits).code != 0, true, "config u16 overflow")
	config.input_delay = 0
	for capacity: int in [1, 65537]:
		config.queue_capacity = capacity
		context.equal(Codec.encode(message, limits).code != 0, true, "queue capacity outside the session range")


func _types(context: RefCounted) -> void:
	# Variant is intentional: exercise callers at the public untrusted boundary.
	for wrong: Variant in [null, 1, true, 1.0, "bytes", [], { }, PackedInt32Array([1]), RefCounted.new()]:
		context.equal(Codec.decode(wrong, Types.Limits.new()).code != 0, true, "wrong packet type")
		context.equal(Codec.encode(wrong, Types.Limits.new()).code != 0, true, "wrong message type")
		context.equal(Codec.decode(PackedByteArray(), wrong).code != 0, true, "wrong limits type")
		context.equal(Codec.encode_config(wrong, Types.Limits.new()).code != 0, true, "wrong config type")
	var limits: RefCounted = Types.Limits.new()
	limits.player_count = 0
	context.equal(Codec.encode(_message(8), limits).code != 0, true, "zero roster limits")
	var message: RefCounted = _message(3)
	message.statuses[0] = null
	context.equal(Codec.encode(message, Types.Limits.new()).code != 0, true, "null nested status object")
	for field: String in ["session_id", "sender_id", "connection_id", "token", "checksum", "config_digest"]:
		message = _message(7 if field == "checksum" else 1)
		message.set(field, PackedByteArray([1]))
		context.equal(Codec.encode(message, Types.Limits.new()).code != 0, true, "wrong field byte width " + field)
	for field: String in ["ack_frame", "frame", "reason", "round_seq"]:
		message = _message({ "ack_frame": 4, "frame": 7, "reason": 9, "round_seq": 10 }[field])
		message.set(field, -2)
		context.equal(Codec.encode(message, Types.Limits.new()).code != 0, true, "negative scalar " + field)


func _ownership(context: RefCounted) -> void:
	var message: RefCounted = _message(3)
	var limits: RefCounted = Types.Limits.new()
	var encoded: RefCounted = Codec.encode(message, limits)
	var original: PackedByteArray = encoded.bytes.duplicate()
	message.data.fill(7)
	message.session_id.fill(7)
	message.statuses[0].epoch = 1
	context.bytes_equal(encoded.bytes, original, 0, "encode owns bytes")
	var decoded: RefCounted = Codec.decode(encoded.bytes, limits)
	encoded.bytes.fill(7)
	context.bytes_equal(Codec.encode(decoded.message, limits).bytes, original, 0, "decode owns packet fields")
	var projected: RefCounted = Codec.semantic_projection(decoded.message, limits)
	projected.projection.statuses[0].epoch = 99
	projected.projection.players[0] = 1
	context.bytes_equal(Codec.encode(decoded.message, limits).bytes, original, 0, "projection owns nested records")
	var second: RefCounted = Codec.decode(original, limits)
	decoded.message.data.fill(9)
	decoded.message.statuses[0].epoch = 2
	context.bytes_equal(Codec.encode(second.message, limits).bytes, original, 0, "decodes share no mutable fields")
	var fresh: Types.Message = Types.Message.new()
	var other: Types.Message = Types.Message.new()
	context.equal(fresh.token.size(), 16, "fresh message token default")
	context.equal(fresh.config_digest.size(), 8, "fresh message digest default")
	context.equal(fresh.checksum.size(), 16, "fresh message checksum default")
	context.equal(fresh.floors.is_empty(), true, "fresh message floors default")
	context.equal(fresh.bytes.is_empty(), true, "fresh message bytes default")
	fresh.token[0] = 7
	fresh.config.player_count = 3
	context.equal(other.token[0], 0, "message token defaults are independent")
	context.equal(other.config.player_count, 2, "message config defaults are independent")
	other.token = PackedByteArray()
	context.equal(other.token.is_empty(), true, "explicit empty token assignment is preserved")
	other.checksum = PackedByteArray()
	context.equal(other.checksum.is_empty(), true, "explicit empty checksum assignment is preserved")
	other.floors = PackedInt32Array([4])
	context.equal(other.floors, PackedInt32Array([4]), "assigned floors replace the lazy default")
	other.config = null
	context.equal(other.config == null, true, "explicit null config assignment is preserved")
	var untouched: Types.Message = Types.Message.new()
	untouched.config = null
	context.equal(untouched.config == null, true, "explicit null config on untouched message is preserved")
	var reader_source: PackedByteArray = PackedByteArray([1, 2, 3, 4])
	var reader: RefCounted = ProtocolReader.new(reader_source)
	reader_source.fill(9)
	context.equal(reader.take(2), PackedByteArray([1, 2]), "reader default construction owns caller bytes")
	var reader_second: RefCounted = ProtocolReader.new(PackedByteArray([5, 6, 7, 8]))
	var first_take: PackedByteArray = reader_second.take(2)
	var second_take: PackedByteArray = reader_second.take(2)
	first_take.fill(0)
	context.equal(second_take, PackedByteArray([7, 8]), "reader takes own independent byte arrays")
	var negative_offset: RefCounted = ProtocolReader.new(PackedByteArray([1, 2]), false, -1)
	context.equal(negative_offset.valid, false, "reader rejects a negative start offset")
	context.equal(negative_offset.remaining(), 0, "invalid reader reports no remaining bytes")
	var failed_reader: RefCounted = ProtocolReader.new(PackedByteArray([1, 2]))
	context.equal(failed_reader.take(3).is_empty(), true, "reader rejects a short take")
	context.equal(failed_reader.remaining(), 0, "failed reader reports no remaining bytes")


func _semantics(context: RefCounted) -> void:
	var limits: RefCounted = Types.Limits.new()
	var decoded: RefCounted = Codec.decode(_fixtures().packets["3"].hex_decode(), limits).message
	context.equal(decoded.start_frame, 3, "input start")
	context.equal(decoded.ack_frame, -1, "ack null sentinel")
	context.equal(decoded.frame_count, 2, "frame count")
	context.equal(decoded.players, PackedByteArray([0, 1]), "selected slots")
	context.equal(decoded.statuses[0].disconnected, false, "connected bool")
	context.equal(decoded.statuses[0].last_frame, -1, "status null sentinel")
	context.equal(decoded.statuses[1].disconnected, true, "disconnected bool")
	context.equal(decoded.statuses[1].epoch, 65535, "status epoch")
	context.equal(decoded.statuses[1].last_frame, 2147483647, "full frame domain")
	context.equal(decoded.data, PackedByteArray([0, 255, 128, 1]), "frame-major input bytes")
	context.equal(Codec.decode(_fixtures().packets["5"].hex_decode(), limits).message.frame_advantage, -32768, "signed i16 lower")
	var message: RefCounted = _message(5)
	message.frame_advantage = 32767
	context.equal(Codec.decode(Codec.encode(message, limits).bytes, limits).message.frame_advantage, 32767, "signed i16 upper")
	message.frame_advantage = 32768
	context.equal(Codec.encode(message, limits).code != 0, true, "reject i16 overflow")
	var first: RefCounted = Types.Config.new()
	var second: RefCounted = Types.Config.new()
	context.equal(Codec.configuration_matches(first, second, limits), true, "equal configuration")
	for field: String in ["fps", "max_prediction", "input_delay", "desync_interval", "input_format", "snapshot_format", "checksum_algorithm", "queue_capacity"]:
		second = Types.Config.new()
		second.set(field, second.get(field) + 1)
		context.equal(Codec.configuration_matches(first, second, limits), false, "config mismatch " + field)
	second = Types.Config.new()
	second.neutral_input[0] = 1
	context.equal(Codec.configuration_matches(first, second, limits), false, "neutral mismatch")
	second = Types.Config.new()
	second.roster[0][0] = 1
	context.equal(Codec.configuration_matches(first, second, limits), false, "roster mismatch")


func _hostile_bytes(context: RefCounted) -> void:
	var state: int = 1701
	var packets: Dictionary = _fixtures().packets
	for iteration: int in range(512):
		state = (state * 1664525 + 1013904223) & 4294967295
		var packet: PackedByteArray = packets[str(1 + state % 11)].hex_decode()
		if iteration % 4 == 0:
			packet.resize(state % 256)
		for mutation: int in range(1 + iteration % 4):
			state = (state * 1664525 + 1013904223) & 4294967295
			if packet.is_empty():
				break
			var offset: int = state % packet.size()
			state = (state * 1664525 + 1013904223) & 4294967295
			packet[offset] = (state >> 16) & 255
		var decoded: RefCounted = Codec.decode(packet, Types.Limits.new())
		context.equal(decoded.code >= 0 and decoded.code <= Types.Code.IDENTITY_MISMATCH, true, "hostile parser typed result")
		if decoded.code == 0:
			context.bytes_equal(Codec.encode(decoded.message, Types.Limits.new()).bytes, packet, iteration, "accepted hostile bytes canonical")


class FuzzSource:
	extends RefCounted
	var state: int = 0


	func _init(initial_state: int) -> void:
		state = initial_state & 4294967295


	func next() -> int:
		state = (state * 1664525 + 1013904223) & 4294967295
		return state


	func byte() -> int:
		return (next() >> 24) & 255


	func bytes(size: int) -> PackedByteArray:
		var result: PackedByteArray = PackedByteArray()
		result.resize(size)
		for index: int in range(size):
			result[index] = byte()
		return result


	func below(bound: int) -> int:
		return next() % bound


# Value: protects=arbitrary-byte codec refusal, canonical accepted round-trip and atomic endpoint rejection;
# fails_when=any decode returns an untyped or out-of-range code, an accepted packet re-encodes differently,
# or a rejected packet mutates the caller bytes or a running endpoint; why_new=hostile_bytes only mutates
# known golden fixtures; seam=production Codec decode/encode and a running FortressInputEndpoint
func _arbitrary_bytes(context: RefCounted) -> void:
	# Upstream obligation map:
	# - fuzz_message_parsing: arbitrary bytes decode without panic or unbounded allocation, and accepted
	#   messages re-encode; every raw/protocol-shaped packet below decodes and accepted bytes round-trip.
	# - fuzz_protocol_input_packet: arbitrary raw/INPUT-shaped bodies cover decode refusal, and codec-valid
	#   INPUT envelopes exercise wrong-slot, wrong-connection, unsupported-status and conflict admission
	#   refusals without state mutation; broader accepted-field history bounds stay in the endpoint and
	#   mixed-transport suites.
	const FUZZ_SEED: int = 1701
	var source: FuzzSource = FuzzSource.new(FUZZ_SEED)
	var limits: Types.Limits = Types.Limits.new()
	limits.max_packet_bytes = 512
	limits.player_count = 2
	limits.input_width = 1
	limits.max_input_frames = 8
	var corpus: Array[PackedByteArray] = []
	for size: int in [0, 1, 2, 4, 43, 44, 45, 46, 47, 48, 63, 64, 128, 511, 512, 513]:
		corpus.append(source.bytes(size))
	for count: int in range(192):
		corpus.append(source.bytes(source.below(514)))
	for count: int in range(48):
		var prefixed: PackedByteArray = PackedByteArray(Codec.MAGIC)
		prefixed.append_array(source.bytes(4 + source.below(256)))
		corpus.append(prefixed)
	var versions: Array[int] = [Codec.VERSION, Codec.VERSION + 1, 0, 255]
	var kinds: Array[int] = [0, 1, 3, 8, 12, 13, 255]
	for count: int in range(96):
		var body: PackedByteArray = source.bytes(source.below(192))
		var version: int = versions[count % versions.size()]
		var kind: int = kinds[(count / versions.size()) % kinds.size()]
		var flags: int = 0 if count % 5 != 0 else 1 + source.below(3)
		var declared: int = body.size()
		var mode: int = (count / (versions.size() * kinds.size())) % 4
		if mode == 1:
			declared = body.size() + 1
		elif mode == 2:
			declared = maxi(0, body.size() - 1)
		elif mode == 3:
			declared = 0xffffffff
		corpus.append(_envelope(kind, body, version, flags, declared))
	var malformed_lengths: Array[Dictionary] = []
	var malformed_input_samples: Array[PackedByteArray] = []
	for kind: int in [Types.Kind.SYNC_REQUEST, Types.Kind.INPUT, Types.Kind.INPUT_ACK, Types.Kind.KEEP_ALIVE]:
		for mode: int in [1, 2, 3]:
			var length_body: PackedByteArray = source.bytes(16 + source.below(16))
			var length_declared: int = length_body.size() + 1 if mode == 1 else (length_body.size() - 1 if mode == 2 else 0xffffffff)
			var length_packet: PackedByteArray = _envelope(kind, length_body, Codec.VERSION, 0, length_declared)
			corpus.append(length_packet)
			malformed_lengths.append({ "kind": kind, "mode": mode, "packet": length_packet })
			if kind == Types.Kind.INPUT:
				malformed_input_samples.append(length_packet)
	for count: int in range(32):
		corpus.append(_envelope(Types.Kind.INPUT, source.bytes(source.below(160))))
	for kind: int in range(Types.Kind.SYNC_REQUEST, Types.Kind.FLOOR_REPLY + 1):
		var encoded_message: Types.Result = Codec.encode(_message(kind), limits)
		if encoded_message.code == Types.Code.OK:
			corpus.append(encoded_message.bytes)
	var fixture_packets: Dictionary = _fixtures().packets
	var keys: Array = fixture_packets.keys()
	keys.sort()
	for key: String in keys:
		var canonical: PackedByteArray = fixture_packets[key].hex_decode()
		corpus.append(canonical)
		for size: int in [0, 1, 4, 43, 44, 45, canonical.size() - 1]:
			if size >= 0 and size < canonical.size():
				corpus.append(canonical.slice(0, size))
		var trailing: PackedByteArray = canonical.duplicate()
		trailing.append(0)
		corpus.append(trailing)
		for mutation: Dictionary in [
			{ "offset": 0, "bytes": PackedByteArray([0]) },
			{ "offset": 4, "bytes": PackedByteArray([Codec.VERSION + 1, 0]) },
			{ "offset": 6, "bytes": PackedByteArray([0]) },
			{ "offset": 6, "bytes": PackedByteArray([13]) },
			{ "offset": 7, "bytes": PackedByteArray([1]) },
			{ "offset": 40, "bytes": PackedByteArray([0, 0, 0, 0]) },
			{ "offset": 40, "bytes": PackedByteArray([255, 255, 255, 255]) },
		]:
			corpus.append(_mutated_packet(canonical, mutation.offset, mutation.bytes))
		for count: int in range(6):
			var mutated: PackedByteArray = canonical.duplicate()
			var offset: int = source.below(mutated.size())
			mutated[offset] = source.byte()
			corpus.append(mutated)
	var seen: Dictionary = { }
	var accepted: int = 0
	var rejected: int = 0
	var endpoint_raw_samples: Array[PackedByteArray] = []
	for packet: PackedByteArray in corpus:
		var snapshot: PackedByteArray = packet.duplicate()
		var decoded: Types.Result = Codec.decode(packet, limits)
		context.equal(decoded.code >= Types.Code.OK and decoded.code <= Types.Code.IDENTITY_MISMATCH, true, "arbitrary bytes return a typed decode code")
		seen[decoded.code] = true
		context.equal(packet, snapshot, "decode leaves caller bytes unchanged")
		if decoded.code == Types.Code.OK:
			accepted += 1
			context.equal(decoded.message != null, true, "accepted packet owns a message")
			if decoded.message == null:
				continue
			context.equal(decoded.message.kind, packet[6], "accepted kind matches header")
			_assert_canonical_packet(context, packet)
			var encoded: Types.Result = Codec.encode(decoded.message, limits)
			context.equal(encoded.code, Types.Code.OK, "accepted packet re-encodes")
			if encoded.code == Types.Code.OK:
				context.bytes_equal(encoded.bytes, packet, 0, "accepted packet re-encodes canonically")
		else:
			rejected += 1
			context.equal(decoded.message == null, true, "rejected decode owns no message")
			context.equal(decoded.bytes.is_empty(), true, "rejected decode owns no bytes")
			if decoded.code == Types.Code.INVALID_PACKET and endpoint_raw_samples.size() < 24 and packet.size() <= 256:
				endpoint_raw_samples.append(packet.duplicate())
	context.equal(accepted > 0, true, "corpus decodes accepted packets")
	context.equal(rejected > 0, true, "corpus decodes rejected packets")
	for sample: Dictionary in malformed_lengths:
		var length_result: Types.Result = Codec.decode(sample.packet, limits)
		context.equal(
			length_result.code in [Types.Code.INVALID_PACKET, Types.Code.LIMIT_EXCEEDED],
			true,
			"supported-version malformed length mode %d kind %d refused" % [int(sample.mode), int(sample.kind)],
		)
	context.equal(malformed_input_samples.size(), 3, "supported-version malformed INPUT bodies cover every length mode")
	var endpoint_samples: Array[PackedByteArray] = []
	endpoint_samples.append_array(endpoint_raw_samples)
	endpoint_samples.append_array(malformed_input_samples)
	for expected_code: int in [Types.Code.OK, Types.Code.INVALID_PACKET, Types.Code.UNSUPPORTED_VERSION, Types.Code.UNSUPPORTED_KIND, Types.Code.LIMIT_EXCEEDED]:
		context.equal(seen.has(expected_code), true, "corpus reaches decode code %d" % expected_code)
	var identity_limits: Types.Limits = Types.Limits.new()
	identity_limits.max_packet_bytes = 512
	identity_limits.expected_session_id = _id(255, 16)
	var mismatch: Types.Result = Codec.decode(_fixtures().packets["8"].hex_decode(), identity_limits)
	context.equal(mismatch.code, Types.Code.IDENTITY_MISMATCH, "identity mismatch stays a typed rejection")
	context.equal(mismatch.message == null, true, "identity mismatch owns no message")
	var endpoint_fixture: RefCounted = EndpointFixture.new()
	var endpoint_sink: RefCounted = EndpointFixture.Sink.new()
	var endpoint: Endpoint = Endpoint.new()
	var handshake: HandshakeTypes.Options = HandshakeTypes.Options.new()
	handshake.roundtrips = 1
	var configured: int = endpoint.configure(
		endpoint_fixture._local(),
		endpoint_fixture._id(2),
		handshake,
		EndpointTypes.Options.new(),
		endpoint_sink.accept,
		LifecycleTypes.Options.new(),
	)
	context.equal(configured, EndpointTypes.Code.OK, "arbitrary-byte endpoint configures")
	if configured != EndpointTypes.Code.OK:
		return
	context.equal(endpoint.begin(0, endpoint_fixture._id(1, 16)), EndpointTypes.Code.OK, "arbitrary-byte endpoint begins")
	endpoint.drain_outbox()
	var sync_reply: Types.Message = endpoint_fixture._local(2)
	sync_reply.kind = Types.Kind.SYNC_REPLY
	sync_reply.token = endpoint_fixture._id(1, 16)
	context.equal(endpoint.receive(endpoint_fixture._encode(sync_reply), endpoint_fixture._id(2), 1), EndpointTypes.Code.OK, "arbitrary-byte endpoint syncs")
	endpoint.drain_events()
	endpoint.drain_transitions()
	endpoint.drain_outbox()
	context.equal(endpoint.status().get("state", ""), "running", "arbitrary-byte endpoint is running")
	var before: String = JSON.stringify(endpoint.status(), "", true)
	var malformed_input_keys: Dictionary = { }
	for packet: PackedByteArray in malformed_input_samples:
		malformed_input_keys[packet.hex_encode()] = true
	var endpoint_malformed_inputs: int = 0
	for sample: PackedByteArray in endpoint_samples:
		var calls_before: int = endpoint_sink.calls
		context.equal(endpoint.receive(sample, endpoint_fixture._id(2), 2), EndpointTypes.Code.INVALID_PACKET, "endpoint rejects malformed sample")
		context.equal(endpoint_sink.calls, calls_before, "rejected malformed sample never reaches input sink")
		context.equal(JSON.stringify(endpoint.status(), "", true), before, "rejected sample leaves endpoint status unchanged")
		context.equal(endpoint.drain_outbox().is_empty(), true, "rejected sample queues no output")
		context.equal(endpoint.drain_events().is_empty(), true, "rejected sample publishes no event")
		context.equal(endpoint.drain_transitions().is_empty(), true, "rejected sample records no transition")
		if malformed_input_keys.has(sample.hex_encode()):
			endpoint_malformed_inputs += 1
	context.equal(endpoint_raw_samples.size() > 0, true, "raw endpoint rejection samples exercised")
	context.equal(endpoint_malformed_inputs, 3, "supported-version malformed INPUT envelopes reach endpoint refusal checks")
	var admission_limits: Types.Limits = Types.Limits.new()
	admission_limits.max_packet_bytes = 512
	admission_limits.player_count = 2
	admission_limits.input_width = 1
	var wrong_players: Types.Message = endpoint_fixture._input(0, PackedByteArray([7]), -1, PackedByteArray([0]))
	var wrong_connection: Types.Message = endpoint_fixture._input(0, PackedByteArray([7]))
	wrong_connection.connection_id = endpoint_fixture._id(99)
	var unsupported_status: Types.Message = endpoint_fixture._input(0, PackedByteArray([7]))
	unsupported_status.statuses[0].disconnected = true
	var admission_samples: Array[Dictionary] = [
		{ "label": "wrong players", "message": wrong_players, "code": EndpointTypes.Code.INVALID_PACKET },
		{ "label": "wrong connection", "message": wrong_connection, "code": EndpointTypes.Code.WRONG_CONNECTION },
		{ "label": "unsupported status", "message": unsupported_status, "code": EndpointTypes.Code.UNSUPPORTED_KIND },
	]
	var admission_time: int = 2
	for row: Dictionary in admission_samples:
		var sample_packet: PackedByteArray = endpoint_fixture._encode(row.message)
		context.equal(Codec.decode(sample_packet, admission_limits).code, Types.Code.OK, "decoded INPUT admission sample: " + str(row.label))
		var admission_before: String = JSON.stringify(endpoint.status(), "", true)
		var admission_sink_calls: int = endpoint_sink.calls
		context.equal(endpoint.receive(sample_packet, endpoint_fixture._id(2), admission_time), int(row.code), "decoded INPUT admission refused: " + str(row.label))
		context.equal(endpoint_sink.calls, admission_sink_calls, "decoded INPUT refusal never reaches input sink: " + str(row.label))
		context.equal(JSON.stringify(endpoint.status(), "", true), admission_before, "decoded INPUT refusal leaves state unchanged: " + str(row.label))
		context.equal(endpoint.drain_outbox().is_empty(), true, "decoded INPUT refusal queues no output: " + str(row.label))
		context.equal(endpoint.drain_events().is_empty(), true, "decoded INPUT refusal publishes no event: " + str(row.label))
		context.equal(endpoint.drain_transitions().is_empty(), true, "decoded INPUT refusal records no transition: " + str(row.label))
		admission_time += 1
	var accepted_input: PackedByteArray = endpoint_fixture._encode(endpoint_fixture._input(0, PackedByteArray([7])))
	context.equal(Codec.decode(accepted_input, admission_limits).code, Types.Code.OK, "decoded accepted INPUT sample")
	context.equal(endpoint.receive(accepted_input, endpoint_fixture._id(2), admission_time), EndpointTypes.Code.OK, "valid decoded INPUT admitted")
	context.equal(endpoint_sink.calls, 1, "valid decoded INPUT reaches the registered input sink exactly once")
	endpoint.drain_outbox()
	endpoint.drain_events()
	endpoint.drain_transitions()
	var conflict_before: String = JSON.stringify(endpoint.status(), "", true)
	var conflict_sink_calls: int = endpoint_sink.calls
	var conflict_input: PackedByteArray = endpoint_fixture._encode(endpoint_fixture._input(0, PackedByteArray([8])))
	context.equal(Codec.decode(conflict_input, admission_limits).code, Types.Code.OK, "decoded conflicting INPUT sample")
	context.equal(endpoint.receive(conflict_input, endpoint_fixture._id(2), admission_time + 1), EndpointTypes.Code.CONFLICT, "decoded conflicting INPUT refused")
	context.equal(endpoint_sink.calls, conflict_sink_calls, "conflicting INPUT refusal never reaches input sink")
	context.equal(JSON.stringify(endpoint.status(), "", true), conflict_before, "conflicting INPUT refusal leaves state unchanged")
	context.equal(endpoint.drain_outbox().is_empty(), true, "conflicting INPUT refusal queues no output")
	context.equal(endpoint.drain_events().is_empty(), true, "conflicting INPUT refusal publishes no event")
	context.equal(endpoint.drain_transitions().is_empty(), true, "conflicting INPUT refusal records no transition")


func _assert_canonical_packet(context: RefCounted, packet: PackedByteArray) -> void:
	context.equal(packet.size() >= Codec.HEADER_BYTES, true, "canonical packet has a header")
	if packet.size() < Codec.HEADER_BYTES:
		return
	context.equal(packet.slice(0, 4), PackedByteArray(Codec.MAGIC), "canonical magic")
	context.equal(packet.decode_u16(4), Codec.VERSION, "canonical version")
	context.equal(packet[6] >= Types.Kind.SYNC_REQUEST and packet[6] <= Types.Kind.DROP_BARRIER, true, "canonical kind range")
	context.equal(packet[7], 0, "canonical reserved flags")
	context.equal(packet.decode_u32(40), packet.size() - Codec.HEADER_BYTES, "canonical body length")


# Variant traverses JSON fixture trees; only known integral fixture numbers convert.
func _integers(value: Variant) -> Variant:
	if value is float:
		return int(value)
	if value is Array:
		for index: int in range(value.size()):
			value[index] = _integers(value[index])
	if value is Dictionary:
		for key: Variant in value:
			value[key] = _integers(value[key])
	return value


# Value: protects=bounded wire admission and canonical framing; fails_when=pinned v6 or hostile counts are admitted; why_new=first codec.rs audit; seam=none
func _bounded_wire_admission(context: RefCounted) -> void:
	_pinned_refusal(context)
	_envelope_taxonomy(context)
	_count_fences(context)
	_frame_domain(context)
	_endpoint_atomicity(context)


func _pinned_fixture() -> Dictionary:
	return JSON.parse_string(FileAccess.get_file_as_string("res://tests/fixtures/protocol/pinned_v6.json"))


func _pinned_v6() -> Dictionary:
	var fixture: Dictionary = _pinned_fixture()
	for key: String in fixture.packets:
		var chunks: PackedStringArray = PackedStringArray(fixture.packets[key])
		fixture.packets[key] = "".join(chunks)
	return fixture.packets


# The pinned envelope is 8 header bytes plus a 4-byte variant; zero-pad short pins so the local version/kind precedence is observable.
func _pinned_local(packet: PackedByteArray, normalize_version: bool) -> PackedByteArray:
	var result: PackedByteArray = packet.duplicate()
	if result.size() < Codec.HEADER_BYTES:
		result.resize(Codec.HEADER_BYTES)
	for index: int in range(Codec.MAGIC.size()):
		result[index] = Codec.MAGIC[index]
	# Keep the pinned version byte for the version fence; normalize to local v3 and
	# a packet-specific out-of-range local kind for the second fence.
	result.encode_u16(4, packet[2] if packet.size() >= 3 else 0)
	if normalize_version:
		result.encode_u16(4, Codec.VERSION)
		result[6] = 13 + (packet[8] % 100) if packet.size() >= 9 else 13
	return result


func _pinned_refusal(context: RefCounted) -> void:
	var fixture: Dictionary = _pinned_fixture()
	var packets: Dictionary = _pinned_v6()
	context.equal(packets.size(), 23, "pinned v6 fixture count")
	context.equal(fixture.provenance.revision, "25e8020d1a5fd40c4f16b37f97b5ec5329a8566d", "pinned v6 revision")
	context.equal(fixture.provenance.sha256, "7e1b97f26bfc25cd6293813ccbe936fbd6bad5dcdfdd17d1f667905961e324e9", "pinned v6 digest")
	var keys: Array = packets.keys()
	keys.sort()
	var content: String = ""
	for key: String in keys:
		var raw: PackedByteArray = packets[key].hex_decode()
		content += key + "\n" + str(raw.size()) + "\n" + raw.hex_encode() + "\n"
	context.equal(content.sha256_text(), fixture.provenance.content_sha256, "pinned v6 content digest")
	var limits: Types.Limits = Types.Limits.new()
	# Pins under 44 bytes stop at the local minimum header; longer pins stop at the local magic.
	for key: String in packets:
		var raw: PackedByteArray = packets[key].hex_decode()
		context.bytes_equal(raw.slice(0, 4), PackedByteArray([0xF5, 0x52, 0x06, 0x00]), 0, "pinned %s v6 header" % key)
		context.equal(Codec.decode(raw, limits).code, Types.Code.INVALID_PACKET, "pinned %s raw header refused" % key)
		context.equal(Codec.decode(_pinned_local(raw, false), limits).code, Types.Code.UNSUPPORTED_VERSION, "pinned %s local version fence" % key)
		context.equal(Codec.decode(_pinned_local(raw, true), limits).code, Types.Code.UNSUPPORTED_KIND, "pinned %s local kind fence" % key)
	var endpoint: Endpoint = _running_endpoint(context)
	if endpoint == null:
		return
	context.equal(endpoint.status().get("state", ""), "running", "pinned endpoint running")
	var before: String = JSON.stringify(endpoint.status(), "", true)
	for key: String in packets:
		var raw: PackedByteArray = packets[key].hex_decode()
		context.equal(endpoint.receive(raw, _id(2), 2), EndpointTypes.Code.INVALID_PACKET, "pinned %s endpoint refused" % key)
		context.equal(JSON.stringify(endpoint.status(), "", true), before, "pinned %s endpoint status" % key)
		var quiet: bool = endpoint.drain_outbox().is_empty() and endpoint.drain_events().is_empty() and endpoint.drain_transitions().is_empty()
		context.equal(quiet, true, "pinned %s endpoint quiet" % key)


func _envelope_taxonomy(context: RefCounted) -> void:
	var limits: Types.Limits = Types.Limits.new()
	var keepalive: PackedByteArray = _fixtures().packets["8"].hex_decode()
	var input: PackedByteArray = _fixtures().packets["3"].hex_decode()
	var rows: Array[Dictionary] = []
	rows.append(_decode_row(PackedByteArray(), limits, Types.Code.INVALID_PACKET, "empty packet"))
	rows.append(_decode_row(PackedByteArray([0xF5]), limits, Types.Code.INVALID_PACKET, "one byte"))
	var short: PackedByteArray = PackedByteArray()
	short.resize(Codec.HEADER_BYTES - 1)
	rows.append(_decode_row(short, limits, Types.Code.INVALID_PACKET, "header one byte short"))
	var zero: PackedByteArray = PackedByteArray()
	zero.resize(Codec.HEADER_BYTES)
	rows.append(_decode_row(zero, limits, Types.Code.INVALID_PACKET, "zero header"))
	rows.append(_decode_row(_mutated_packet(keepalive, 0, PackedByteArray([0])), limits, Types.Code.INVALID_PACKET, "bad magic"))
	for version: int in [0, 1, 2, 4, 5, 6, 255]:
		rows.append(_decode_row(_envelope(Types.Kind.KEEP_ALIVE, PackedByteArray(), version), limits, Types.Code.UNSUPPORTED_VERSION, "version %d" % version))
	for kind: int in [0, 13, 255]:
		rows.append(_decode_row(_envelope(kind, PackedByteArray()), limits, Types.Code.UNSUPPORTED_KIND, "kind %d" % kind))
	for flags: int in [1, 255]:
		rows.append(_decode_row(_envelope(Types.Kind.KEEP_ALIVE, PackedByteArray(), Codec.VERSION, flags), limits, Types.Code.INVALID_PACKET, "flags %d" % flags))
	rows.append(_decode_row(_envelope(Types.Kind.SYNC_REQUEST, PackedByteArray(), Codec.VERSION, 0, 0), limits, Types.Code.INVALID_PACKET, "declared empty body"))
	rows.append(_decode_row(_envelope(Types.Kind.KEEP_ALIVE, PackedByteArray(), Codec.VERSION, 0, 1), limits, Types.Code.INVALID_PACKET, "declared body one over"))
	rows.append(_decode_row(_envelope(Types.Kind.KEEP_ALIVE, PackedByteArray(), Codec.VERSION, 0, 0xffffffff), limits, Types.Code.INVALID_PACKET, "declared body hostile"))
	rows.append(_decode_row(input.slice(0, input.size() - 1), limits, Types.Code.INVALID_PACKET, "input one byte short"))
	var trailing: PackedByteArray = input.duplicate()
	trailing.append(0)
	rows.append(_decode_row(trailing, limits, Types.Code.INVALID_PACKET, "input one trailing byte"))
	var exact: Types.Limits = Types.Limits.new()
	exact.max_packet_bytes = input.size()
	rows.append(_decode_row(input, exact, Types.Code.OK, "packet cap exact"))
	var over: Types.Limits = Types.Limits.new()
	over.max_packet_bytes = input.size() - 1
	rows.append(_decode_row(input, over, Types.Code.LIMIT_EXCEEDED, "packet cap one over"))
	for row: Dictionary in _invalid_limit_rows():
		rows.append(row)
	rows.append(_decode_row("not a packet", limits, Types.Code.INVALID_TYPE, "wrong packet type"))
	rows.append(_decode_row(keepalive, null, Types.Code.INVALID_TYPE, "wrong limits type"))
	var matching: Types.Limits = Types.Limits.new()
	matching.expected_session_id = input.slice(8, 24)
	matching.expected_sender_id = input.slice(24, 32)
	matching.expected_connection_id = input.slice(32, 40)
	rows.append(_decode_row(input, matching, Types.Code.OK, "matching identity"))
	var wrong: Types.Limits = Types.Limits.new()
	wrong.expected_session_id = _id(255, 16)
	rows.append(_decode_row(keepalive, wrong, Types.Code.IDENTITY_MISMATCH, "identity mismatch"))
	var precedence: Types.Limits = Types.Limits.new()
	precedence.expected_sender_id = _id(255)
	rows.append(_decode_row(_mutated_packet(input, 57, PackedByteArray([0])), precedence, Types.Code.IDENTITY_MISMATCH, "identity precedes body"))
	var bad_magic: PackedByteArray = _envelope(Types.Kind.KEEP_ALIVE, PackedByteArray(), 4)
	bad_magic[0] = 0
	rows.append(_decode_row(bad_magic, limits, Types.Code.INVALID_PACKET, "bad magic precedes version"))
	rows.append(_decode_row(_envelope(0, PackedByteArray(), 4), limits, Types.Code.UNSUPPORTED_VERSION, "bad version precedes kind"))
	_decode_rows(context, rows)


func _invalid_limit_rows() -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	rows.append(_limits_row("max_packet_bytes", 43))
	rows.append(_limits_row("max_packet_bytes", 1048577))
	rows.append(_limits_row("max_input_frames", 0))
	rows.append(_limits_row("max_input_frames", 65536))
	rows.append(_limits_row("player_count", 1))
	rows.append(_limits_row("player_count", 9))
	rows.append(_limits_row("input_width", 0))
	rows.append(_limits_row("input_width", 65537))
	rows.append(_limits_row("expected_session_id", _id(0, 1)))
	rows.append(_limits_row("expected_sender_id", _id(0, 7)))
	rows.append(_limits_row("expected_connection_id", _id(0, 9)))
	return rows


func _limits_row(field: String, value: Variant) -> Dictionary:
	var limits: Types.Limits = Types.Limits.new()
	limits.set(field, value)
	var packet: PackedByteArray = _fixtures().packets["8"].hex_decode()
	return _decode_row(packet, limits, Types.Code.INVALID_LIMITS, "limits %s %s" % [field, str(value)])


func _count_fences(context: RefCounted) -> void:
	var limits: Types.Limits = Types.Limits.new()
	var input: PackedByteArray = _fixtures().packets["3"].hex_decode()
	var floor_reply: PackedByteArray = _fixtures().packets["11"].hex_decode()
	var quality_reply: PackedByteArray = _fixtures().packets["6"].hex_decode()
	var checksum: PackedByteArray = _fixtures().packets["7"].hex_decode()
	var keepalive: PackedByteArray = _fixtures().packets["8"].hex_decode()
	var rows: Array[Dictionary] = []
	rows.append(_decode_row(_mutated_packet(input, 57, PackedByteArray([0])), limits, Types.Code.INVALID_PACKET, "input zero statuses"))
	rows.append(_decode_row(_mutated_packet(input, 57, PackedByteArray([3])), limits, Types.Code.INVALID_PACKET, "input statuses one over"))
	rows.append(_decode_row(_mutated_packet(input, 72, PackedByteArray([7, 0, 0, 0])), limits, Types.Code.INVALID_PACKET, "input data count mismatch"))
	rows.append(_decode_row(_mutated_packet(input, 72, PackedByteArray([255, 255, 255, 255])), limits, Types.Code.INVALID_PACKET, "input data count hostile"))
	rows.append(_decode_row(_mutated_packet(input, 54, PackedByteArray([0])), limits, Types.Code.INVALID_PACKET, "input zero players"))
	rows.append(_decode_row(_mutated_packet(input, 54, PackedByteArray([3])), limits, Types.Code.INVALID_PACKET, "input players above roster"))
	rows.append(_decode_row(_mutated_packet(input, 52, PackedByteArray([0, 0])), limits, Types.Code.INVALID_PACKET, "input zero frames"))
	rows.append(_decode_row(_mutated_packet(input, 52, PackedByteArray([255, 255])), limits, Types.Code.INVALID_PACKET, "input hostile frames"))
	rows.append(_decode_row(_mutated_packet(input, 58, PackedByteArray([2])), limits, Types.Code.INVALID_PACKET, "input status flag 2"))
	rows.append(_decode_row(_mutated_packet(input, 59, PackedByteArray([254, 255, 255, 255])), limits, Types.Code.INVALID_PACKET, "input status frame -2"))
	rows.append(_decode_row(_mutated_packet(floor_reply, 48, PackedByteArray([0])), limits, Types.Code.INVALID_PACKET, "floor zero count"))
	rows.append(_decode_row(_mutated_packet(floor_reply, 48, PackedByteArray([3])), limits, Types.Code.INVALID_PACKET, "floor count one over"))
	rows.append(_decode_row(_mutated_packet(floor_reply, 48, PackedByteArray([255])), limits, Types.Code.INVALID_PACKET, "floor count hostile"))
	rows.append(_decode_row(_mutated_packet(floor_reply, 49, PackedByteArray([254, 255, 255, 255])), limits, Types.Code.INVALID_PACKET, "floor frame -2"))
	var short_quality: PackedByteArray = quality_reply.slice(0, quality_reply.size() - 1)
	short_quality.encode_u32(40, 15)
	rows.append(_decode_row(short_quality, limits, Types.Code.INVALID_PACKET, "quality token 15"))
	var long_quality: PackedByteArray = quality_reply.duplicate()
	long_quality.append(0)
	long_quality.encode_u32(40, 17)
	rows.append(_decode_row(long_quality, limits, Types.Code.INVALID_PACKET, "quality token 17"))
	rows.append(_decode_row(_mutated_packet(checksum, 44, PackedByteArray([254, 255, 255, 255])), limits, Types.Code.INVALID_PACKET, "checksum frame -2"))
	var body_byte: PackedByteArray = keepalive.duplicate()
	body_byte.append(0)
	body_byte.encode_u32(40, 1)
	rows.append(_decode_row(body_byte, limits, Types.Code.INVALID_PACKET, "keepalive one body byte"))
	var barrier_limits: Types.Limits = _bounded_barrier_limits()
	var barrier_message: Types.Message = _bounded_barrier_message()
	var barrier_encoded: Types.Result = Codec.encode(barrier_message, barrier_limits)
	context.equal(barrier_encoded.code, Types.Code.OK, "barrier fixture encodes")
	var barrier: PackedByteArray = barrier_encoded.bytes
	rows.append(_decode_row(_mutated_packet(barrier, 90, PackedByteArray([255, 255, 255, 255])), barrier_limits, Types.Code.INVALID_PACKET, "barrier target count hostile"))
	rows.append(_decode_row(_mutated_packet(barrier, 97, PackedByteArray([255, 255, 255, 255])), barrier_limits, Types.Code.INVALID_PACKET, "barrier payload count hostile"))
	var payload_limit: Types.Message = _bounded_barrier_message()
	payload_limit.bytes.resize(4096)
	var payload_packet: PackedByteArray = Codec.encode(payload_limit, barrier_limits).bytes
	rows.append(_decode_row(_oversized_barrier(payload_packet), barrier_limits, Types.Code.INVALID_PACKET, "barrier payload above 4096"))
	rows.append(_decode_row(_mutated_packet(barrier, 94, PackedByteArray([3])), barrier_limits, Types.Code.INVALID_PACKET, "barrier target slot outside roster"))
	rows.append(_decode_row(_mutated_packet(barrier, 44, PackedByteArray([0])), barrier_limits, Types.Code.INVALID_PACKET, "barrier phase 0"))
	rows.append(_decode_row(_mutated_packet(barrier, 44, PackedByteArray([6])), barrier_limits, Types.Code.INVALID_PACKET, "barrier phase 6"))
	rows.append(_decode_row(_mutated_packet(barrier, 45, PackedByteArray([6])), barrier_limits, Types.Code.INVALID_PACKET, "barrier stage 6"))
	rows.append(_decode_row(_mutated_packet(barrier, 86, PackedByteArray([65, 0])), barrier_limits, Types.Code.INVALID_PACKET, "barrier chunk count 65"))
	rows.append(_decode_row(_mutated_packet(barrier, 88, PackedByteArray([2])), barrier_limits, Types.Code.INVALID_PACKET, "barrier witnessed 2"))
	var sync: PackedByteArray = _fixtures().packets["1"].hex_decode()
	rows.append(_decode_row(_mutated_packet(sync, 65, PackedByteArray([1])), limits, Types.Code.INVALID_PACKET, "sync player count 1"))
	rows.append(_decode_row(_mutated_packet(sync, 65, PackedByteArray([9])), limits, Types.Code.INVALID_PACKET, "sync player count 9"))
	rows.append(_decode_row(_mutated_packet(sync, 66, PackedByteArray([0, 0, 0, 0])), limits, Types.Code.INVALID_PACKET, "sync width 0"))
	rows.append(_decode_row(_mutated_packet(sync, 66, PackedByteArray([1, 0, 1, 0])), limits, Types.Code.INVALID_PACKET, "sync width 65537"))
	_decode_rows(context, rows)

	var encode_rows: Array[Dictionary] = []
	var message: Types.Message = _input_count_message(limits, 0)
	encode_rows.append(_encode_row(message, limits, Types.Code.INVALID_MESSAGE, "input encode zero statuses"))
	message = _input_count_message(limits, 3)
	encode_rows.append(_encode_row(message, limits, Types.Code.INVALID_MESSAGE, "input encode statuses one over"))
	message = _input_count_message(limits, 2)
	message.data.append(0)
	encode_rows.append(_encode_row(message, limits, Types.Code.INVALID_MESSAGE, "input encode data mismatch"))
	message = _input_count_message(limits, 2)
	message.players.clear()
	encode_rows.append(_encode_row(message, limits, Types.Code.INVALID_MESSAGE, "input encode no players"))
	encode_rows.append(_encode_row(_floor_message(limits, PackedInt32Array()), limits, Types.Code.INVALID_MESSAGE, "floor encode zero count"))
	encode_rows.append(_encode_row(_floor_message(limits, PackedInt32Array([-1, -1, -1])), limits, Types.Code.INVALID_MESSAGE, "floor encode count one over"))
	encode_rows.append(_encode_row(_floor_message(limits, PackedInt32Array([-2, -1])), limits, Types.Code.INVALID_MESSAGE, "floor encode frame -2"))
	var barrier_invalid: Types.Message = _bounded_barrier_message()
	barrier_invalid.phase = 0
	encode_rows.append(_encode_row(barrier_invalid, barrier_limits, Types.Code.INVALID_MESSAGE, "barrier encode phase 0"))
	barrier_invalid = _bounded_barrier_message()
	barrier_invalid.chunk_count = 65
	encode_rows.append(_encode_row(barrier_invalid, barrier_limits, Types.Code.INVALID_MESSAGE, "barrier encode chunk count 65"))
	barrier_invalid = _bounded_barrier_message()
	barrier_invalid.witnessed = 2
	encode_rows.append(_encode_row(barrier_invalid, barrier_limits, Types.Code.INVALID_MESSAGE, "barrier encode witnessed 2"))
	barrier_invalid = _bounded_barrier_message()
	barrier_invalid.bytes.resize(4097)
	encode_rows.append(_encode_row(barrier_invalid, barrier_limits, Types.Code.INVALID_MESSAGE, "barrier encode payload above 4096"))
	barrier_invalid = _bounded_barrier_message()
	barrier_invalid.data = PackedByteArray([3, 0, 0])
	encode_rows.append(_encode_row(barrier_invalid, barrier_limits, Types.Code.INVALID_MESSAGE, "barrier encode target slot outside roster"))
	var sync_invalid: Types.Message = _sync_message()
	sync_invalid.config.roster.resize(1)
	encode_rows.append(_encode_row(sync_invalid, limits, Types.Code.INVALID_MESSAGE, "sync encode roster mismatch"))
	sync_invalid = _sync_message()
	sync_invalid.config.neutral_input.resize(2)
	encode_rows.append(_encode_row(sync_invalid, limits, Types.Code.INVALID_MESSAGE, "sync encode neutral mismatch"))
	var quality_invalid: Types.Message = _quality_message()
	quality_invalid.token.resize(15)
	encode_rows.append(_encode_row(quality_invalid, limits, Types.Code.INVALID_MESSAGE, "quality encode token 15"))
	quality_invalid = _quality_message()
	quality_invalid.token.resize(17)
	encode_rows.append(_encode_row(quality_invalid, limits, Types.Code.INVALID_MESSAGE, "quality encode token 17"))
	_encode_rows(context, encode_rows)

	var roundtrips: Array[Dictionary] = []
	roundtrips.append(_roundtrip_row(_sync_message(), limits, "sync canonical"))
	roundtrips.append(_roundtrip_row(_bounded_barrier_message(), barrier_limits, "barrier canonical"))
	var payload_message: Types.Message = _bounded_barrier_message()
	payload_message.bytes.resize(4096)
	roundtrips.append(_roundtrip_row(payload_message, barrier_limits, "barrier payload 4096"))
	_roundtrip_rows(context, roundtrips)


func _frame_domain(context: RefCounted) -> void:
	var limits: Types.Limits = Types.Limits.new()
	var input: PackedByteArray = _fixtures().packets["3"].hex_decode()
	var floor_reply: PackedByteArray = _fixtures().packets["11"].hex_decode()
	var checksum: PackedByteArray = _fixtures().packets["7"].hex_decode()
	var rows: Array[Dictionary] = []
	rows.append(_decode_row(_mutated_packet(input, 44, PackedByteArray([255, 255, 255, 255])), limits, Types.Code.INVALID_PACKET, "input start -1"))
	rows.append(_decode_row(_mutated_packet(input, 44, PackedByteArray([255, 255, 255, 127])), limits, Types.Code.INVALID_PACKET, "input start max two frames"))
	rows.append(_decode_row(input, limits, Types.Code.OK, "input ack -1 accepted"))
	rows.append(_decode_row(_mutated_packet(input, 48, PackedByteArray([254, 255, 255, 255])), limits, Types.Code.INVALID_PACKET, "input ack -2"))
	rows.append(_decode_row(_mutated_packet(input, 59, PackedByteArray([254, 255, 255, 255])), limits, Types.Code.INVALID_PACKET, "status frame -2"))
	rows.append(_decode_row(_mutated_packet(input, 59, PackedByteArray([0, 0, 0, 128])), limits, Types.Code.INVALID_PACKET, "status frame i32 min"))
	rows.append(_decode_row(_mutated_packet(floor_reply, 49, PackedByteArray([254, 255, 255, 255])), limits, Types.Code.INVALID_PACKET, "floor frame -2"))
	rows.append(_decode_row(_mutated_packet(checksum, 44, PackedByteArray([254, 255, 255, 255])), limits, Types.Code.INVALID_PACKET, "checksum frame -2"))
	rows.append(_decode_row(_mutated_packet(checksum, 44, PackedByteArray([0, 0, 0, 128])), limits, Types.Code.INVALID_PACKET, "checksum frame i32 min"))
	_decode_rows(context, rows)

	var encode_rows: Array[Dictionary] = []
	encode_rows.append(_encode_row(_input_message(limits, -1, -1, 1, -1), limits, Types.Code.INVALID_MESSAGE, "input encode start -1"))
	encode_rows.append(_encode_row(_input_message(limits, 0, -2, 1, -1), limits, Types.Code.INVALID_MESSAGE, "input encode ack -2"))
	encode_rows.append(_encode_row(_input_message(limits, 2147483647, -1, 2, -1), limits, Types.Code.INVALID_MESSAGE, "input encode start max two frames"))
	encode_rows.append(_encode_row(_input_message(limits, 0, -1, 1, -2), limits, Types.Code.INVALID_MESSAGE, "status encode frame -2"))
	encode_rows.append(_encode_row(_floor_message(limits, PackedInt32Array([-2, -1])), limits, Types.Code.INVALID_MESSAGE, "floor encode frame -2"))
	encode_rows.append(_encode_row(_checksum_message(-1), limits, Types.Code.INVALID_MESSAGE, "checksum encode frame -1"))
	encode_rows.append(_encode_row(_checksum_message(-2), limits, Types.Code.INVALID_MESSAGE, "checksum encode frame -2"))
	_encode_rows(context, encode_rows)

	var roundtrips: Array[Dictionary] = []
	roundtrips.append(_roundtrip_row(_input_message(limits, 2147483647, -1, 1, -1), limits, "input start max one frame"))
	for value: int in [-1, 0, 2147483647]:
		roundtrips.append(_roundtrip_row(_input_message(limits, 0, -1, 1, value), limits, "status frame %d" % value))
		roundtrips.append(_roundtrip_row(_floor_message(limits, PackedInt32Array([value, -1])), limits, "floor frame %d" % value))
	for value: int in [0, 2147483647]:
		roundtrips.append(_roundtrip_row(_checksum_message(value), limits, "checksum frame %d" % value))
	_roundtrip_rows(context, roundtrips)


func _endpoint_atomicity(context: RefCounted) -> void:
	var endpoint: Endpoint = _running_endpoint(context)
	if endpoint == null:
		return
	context.equal(endpoint.status().get("state", ""), "running", "bounded endpoint running")
	var keepalive: PackedByteArray = _fixtures().packets["8"].hex_decode()
	var input: PackedByteArray = _fixtures().packets["3"].hex_decode()
	var classes: Array[Dictionary] = [
		{ "label": "truncated", "packet": input.slice(0, 43) },
		{ "label": "magic", "packet": _mutated_packet(keepalive, 0, PackedByteArray([0])) },
		{ "label": "version", "packet": _mutated_packet(keepalive, 4, PackedByteArray([4, 0])) },
		{ "label": "kind", "packet": _mutated_packet(keepalive, 6, PackedByteArray([0])) },
		{ "label": "flags", "packet": _mutated_packet(keepalive, 7, PackedByteArray([1])) },
		{ "label": "body length", "packet": _mutated_packet(keepalive, 40, PackedByteArray([1, 0, 0, 0])) },
		{ "label": "status count", "packet": _mutated_packet(input, 57, PackedByteArray([0])) },
		{ "label": "pinned v6", "packet": _pinned_v6().input.hex_decode() },
	]
	for row: Dictionary in classes:
		var before: String = JSON.stringify(endpoint.status(), "", true)
		context.equal(endpoint.receive(row.packet, _id(2), 2), EndpointTypes.Code.INVALID_PACKET, row.label + " endpoint refused")
		context.equal(JSON.stringify(endpoint.status(), "", true), before, row.label + " status atomic")
		var quiet: bool = endpoint.drain_outbox().is_empty() and endpoint.drain_events().is_empty() and endpoint.drain_transitions().is_empty()
		context.equal(quiet, true, row.label + " queues atomic")


func _running_endpoint(context: RefCounted) -> Endpoint:
	var fixture: RefCounted = EndpointFixture.new()
	var sink: RefCounted = EndpointFixture.Sink.new()
	var endpoint: Endpoint = Endpoint.new()
	var handshake: HandshakeTypes.Options = HandshakeTypes.Options.new()
	handshake.roundtrips = 1
	var configured: int = endpoint.configure(fixture._local(), fixture._id(2), handshake, EndpointTypes.Options.new(), sink.accept, LifecycleTypes.Options.new())
	context.equal(configured, EndpointTypes.Code.OK, "bounded endpoint configures")
	if configured != EndpointTypes.Code.OK:
		return null
	var began: int = endpoint.begin(0, fixture._id(1, 16))
	context.equal(began, EndpointTypes.Code.OK, "bounded endpoint begins")
	if began != EndpointTypes.Code.OK:
		return null
	endpoint.drain_outbox()
	var reply: Types.Message = fixture._local(2)
	reply.kind = Types.Kind.SYNC_REPLY
	reply.token = fixture._id(1, 16)
	var synced: int = endpoint.receive(fixture._encode(reply), fixture._id(2), 1)
	context.equal(synced, EndpointTypes.Code.OK, "bounded endpoint syncs")
	if synced != EndpointTypes.Code.OK:
		return null
	endpoint.drain_events()
	endpoint.drain_transitions()
	return endpoint


func _input_count_message(limits: Types.Limits, statuses: int) -> Types.Message:
	var message: Types.Message = _input_message(limits, 0, -1, 1, -1)
	message.statuses.clear()
	for _slot: int in range(statuses):
		var status: Types.Status = Types.Status.new()
		message.statuses.append(status)
	return message


func _input_message(limits: Types.Limits, start_frame: int, ack_frame: int, frame_count: int, last_frame: int) -> Types.Message:
	var message: Types.Message = Types.Message.new()
	message.kind = Types.Kind.INPUT
	message.start_frame = start_frame
	message.ack_frame = ack_frame
	message.frame_count = frame_count
	message.players = PackedByteArray([0])
	for _slot: int in range(limits.player_count):
		var status: Types.Status = Types.Status.new()
		status.last_frame = last_frame
		message.statuses.append(status)
	message.data.resize(frame_count * message.players.size() * limits.input_width)
	return message


func _floor_message(_limits: Types.Limits, floors: PackedInt32Array) -> Types.Message:
	var message: Types.Message = Types.Message.new()
	message.kind = Types.Kind.FLOOR_REPLY
	message.round_seq = 42
	message.floors = floors.duplicate()
	return message


func _checksum_message(frame: int) -> Types.Message:
	var message: Types.Message = Types.Message.new()
	message.kind = Types.Kind.CHECKSUM_REPORT
	message.frame = frame
	return message


func _sync_message() -> Types.Message:
	var message: Types.Message = Types.Message.new()
	message.kind = Types.Kind.SYNC_REQUEST
	message.token = _id(1, 16)
	message.features = 1
	return message


func _quality_message() -> Types.Message:
	var message: Types.Message = Types.Message.new()
	message.kind = Types.Kind.QUALITY_REPLY
	return message


func _bounded_barrier_limits() -> Types.Limits:
	var limits: Types.Limits = Types.Limits.new()
	limits.player_count = 3
	return limits


func _bounded_barrier_message() -> Types.Message:
	var message: Types.Message = Types.Message.new()
	message.kind = Types.Kind.DROP_BARRIER
	message.phase = 1
	message.stage = 5
	message.coordinator = 2
	message.coordinator_generation = 7
	message.operation = 0x10203040
	message.target_set_digest = 0x0102030405060708
	message.cut = -1
	message.bound = -1
	message.available_through = -1
	message.cut_digest = 0x1112131415161718
	message.chunk_count = 2
	message.data = PackedByteArray([0, 0, 0])
	message.participants_digest = 0x2122232425262728
	return message


func _oversized_barrier(packet: PackedByteArray) -> PackedByteArray:
	var result: PackedByteArray = packet.duplicate()
	result.insert(result.size() - 8, 0)
	result.encode_u32(97, 4097)
	result.encode_u32(40, result.size() - Codec.HEADER_BYTES)
	return result


func _envelope(kind: int, body: PackedByteArray, version: int = Codec.VERSION, flags: int = 0, declared: int = -1) -> PackedByteArray:
	var packet: PackedByteArray = PackedByteArray(Codec.MAGIC)
	packet.resize(Codec.HEADER_BYTES)
	packet.encode_u16(4, version)
	packet[6] = kind
	packet[7] = flags
	packet.encode_u32(40, declared if declared >= 0 else body.size())
	packet.append_array(body)
	return packet


func _mutated_packet(packet: PackedByteArray, offset: int, replacement: PackedByteArray) -> PackedByteArray:
	var result: PackedByteArray = packet.duplicate()
	for index: int in range(replacement.size()):
		result[offset + index] = replacement[index]
	return result


func _id(value: int, width: int = 8) -> PackedByteArray:
	var result: PackedByteArray = PackedByteArray()
	result.resize(width)
	result[0] = value
	return result


# Value: protects=the configure-time canonical decode gate; fails_when=an encode or decode failure is ignored
# or a failed result latches a message; why_new=#787 construction audit follow-up; seam=none
func _decode_gate(context: RefCounted) -> void:
	var limits: Types.Limits = Types.Limits.new()
	limits.player_count = 2
	limits.input_width = 1
	var message: Types.Message = _message(Types.Kind.SYNC_REQUEST)
	var encoded: Types.Result = Codec.encode(message, limits)
	context.equal(encoded.code, Types.Code.OK, "gate fixture encodes")
	var decoded: Types.Result = Codec.decode_encoded(encoded, limits)
	context.equal(decoded.code, Types.Code.OK, "gate accepts canonical bytes")
	context.equal(decoded.message != null, true, "gate returns the decoded message")
	if decoded.code == Types.Code.OK:
		context.bytes_equal(Codec.encode(decoded.message, limits).bytes, encoded.bytes, 0, "gate preserves canonical bytes")
	var failed_encode: Types.Message = _message(Types.Kind.SYNC_REQUEST)
	failed_encode.token = PackedByteArray()
	var failed: Types.Result = Codec.encode(failed_encode, limits)
	context.equal(failed.code, Types.Code.INVALID_MESSAGE, "gate fixture fails encode")
	var refused_encode: Types.Result = Codec.decode_encoded(failed, limits)
	context.equal(refused_encode.code, Types.Code.INVALID_MESSAGE, "gate propagates the encode code")
	context.equal(refused_encode.message, null, "gate latches no message after a failed encode")
	var corruptions: Array[Dictionary] = [
		{ "label": "truncated", "code": Types.Code.INVALID_PACKET, "bytes": encoded.bytes.slice(0, encoded.bytes.size() - 1) },
		{ "label": "empty", "code": Types.Code.INVALID_PACKET, "bytes": PackedByteArray() },
		{ "label": "magic", "code": Types.Code.INVALID_PACKET, "bytes": _mutated_packet(encoded.bytes, 0, PackedByteArray([0])) },
		{ "label": "body length", "code": Types.Code.INVALID_PACKET, "bytes": _mutated_packet(encoded.bytes, 40, PackedByteArray([0, 0, 0, 0])) },
	]
	for row: Dictionary in corruptions:
		var corrupt: Types.Result = Types.Result.new()
		corrupt.bytes = row.bytes
		var refused: Types.Result = Codec.decode_encoded(corrupt, limits)
		context.equal(refused.code, row.code, "gate rejects " + row.label)
		context.equal(refused.message, null, "gate latches no message for " + row.label)
	context.equal(Codec.decode(encoded.bytes, limits).code, Types.Code.OK, "gate leaves the encoded result decodable")


func _decode_row(packet: Variant, limits: Variant, code: int, label: String) -> Dictionary:
	return { "packet": packet, "limits": limits, "code": code, "label": label }


func _encode_row(message: Types.Message, limits: Types.Limits, code: int, label: String) -> Dictionary:
	return { "message": message, "limits": limits, "code": code, "label": label }


func _roundtrip_row(message: Types.Message, limits: Types.Limits, label: String) -> Dictionary:
	return { "message": message, "limits": limits, "label": label }


func _decode_rows(context: RefCounted, rows: Array[Dictionary]) -> void:
	for row: Dictionary in rows:
		var limits: Variant = row.limits
		var result: Types.Result = Codec.decode(row.packet, limits)
		var label: String = row.label
		context.equal(result.code, row.code, label + " code")
		if result.code == Types.Code.OK:
			var packet: PackedByteArray = row.packet
			context.bytes_equal(Codec.encode(result.message, limits).bytes, packet, 0, label + " canonical")
		else:
			context.equal(result.message, null, label + " no message")


func _encode_rows(context: RefCounted, rows: Array[Dictionary]) -> void:
	for row: Dictionary in rows:
		var result: Types.Result = Codec.encode(row.message, row.limits)
		context.equal(result.code, row.code, row.label + " code")


func _roundtrip_rows(context: RefCounted, rows: Array[Dictionary]) -> void:
	for row: Dictionary in rows:
		var encoded: Types.Result = Codec.encode(row.message, row.limits)
		var label: String = row.label
		context.equal(encoded.code, Types.Code.OK, label + " encode")
		if encoded.code != Types.Code.OK:
			continue
		var decoded: Types.Result = Codec.decode(encoded.bytes, row.limits)
		context.equal(decoded.code, Types.Code.OK, label + " decode")
		if decoded.code == Types.Code.OK:
			context.bytes_equal(Codec.encode(decoded.message, row.limits).bytes, encoded.bytes, 0, label + " canonical")
