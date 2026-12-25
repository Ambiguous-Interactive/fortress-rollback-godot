class_name FortressProtocolCodec
extends RefCounted

const T = preload("res://addons/fortress_rollback/protocol/protocol_types.gd")
const V = preload("res://addons/fortress_rollback/protocol/protocol_validation.gd")
const Projector = preload("res://addons/fortress_rollback/protocol/protocol_projection.gd")
const Reader = preload("res://addons/fortress_rollback/protocol/protocol_reader.gd")
const VERSION: int = 3
const HEADER_BYTES: int = 44
const MAGIC: Array[int] = [70, 82, 71, 80]


## Variant accepts untrusted callers without engine argument-conversion errors.
static func encode(message: Variant, limits: Variant) -> T.Result:
	if not message is T.Message or not limits is T.Limits:
		return T.Result.new(T.Code.INVALID_TYPE)
	if not V.limits(limits):
		return T.Result.new(T.Code.INVALID_LIMITS)
	if message.kind < T.Kind.SYNC_REQUEST or message.kind > T.Kind.DROP_BARRIER:
		return T.Result.new(T.Code.UNSUPPORTED_KIND)
	var size: int = V.body_size(message, limits)
	if size < 0:
		return T.Result.new(T.Code.INVALID_MESSAGE)
	if size > limits.max_packet_bytes - HEADER_BYTES:
		return T.Result.new(T.Code.LIMIT_EXCEEDED)
	if not V.identity(message, limits):
		return T.Result.new(T.Code.IDENTITY_MISMATCH)
	var writer: StreamPeerBuffer = _writer()
	writer.put_data(PackedByteArray(MAGIC))
	writer.put_u16(VERSION)
	writer.put_u8(message.kind)
	writer.put_u8(0)
	writer.put_data(message.session_id)
	writer.put_data(message.sender_id)
	writer.put_data(message.connection_id)
	writer.put_u32(size)
	_write_body(writer, message)
	var result: T.Result = T.Result.new()
	result.bytes = writer.data_array.duplicate()
	return result


## Packet size is checked before copying or constructing a reader.
static func decode(packet: Variant, limits: Variant) -> T.Result:
	if not packet is PackedByteArray or not limits is T.Limits:
		return T.Result.new(T.Code.INVALID_TYPE)
	if not V.limits(limits):
		return T.Result.new(T.Code.INVALID_LIMITS)
	if packet.size() > limits.max_packet_bytes:
		return T.Result.new(T.Code.LIMIT_EXCEEDED)
	if packet.size() < HEADER_BYTES:
		return T.Result.new(T.Code.INVALID_PACKET)
	if packet[0] != MAGIC[0] or packet[1] != MAGIC[1] or packet[2] != MAGIC[2] or packet[3] != MAGIC[3]:
		return T.Result.new(T.Code.INVALID_PACKET)
	if packet.decode_u16(4) != VERSION:
		return T.Result.new(T.Code.UNSUPPORTED_VERSION)
	var kind: int = packet.decode_u8(6)
	if kind < T.Kind.SYNC_REQUEST or kind > T.Kind.DROP_BARRIER:
		return T.Result.new(T.Code.UNSUPPORTED_KIND)
	if packet.decode_u8(7) != 0:
		return T.Result.new(T.Code.INVALID_PACKET)
	var message: T.Message = T.Message.new()
	message.kind = kind
	message.session_id = packet.slice(8, 24)
	message.sender_id = packet.slice(24, 32)
	message.connection_id = packet.slice(32, 40)
	if packet.decode_u32(40) != packet.size() - HEADER_BYTES:
		return T.Result.new(T.Code.INVALID_PACKET)
	if not V.identity(message, limits):
		return T.Result.new(T.Code.IDENTITY_MISMATCH)
	if message.kind == T.Kind.INPUT:
		if _read_input(packet, HEADER_BYTES, message, limits) != packet.size():
			return T.Result.new(T.Code.INVALID_PACKET)
	else:
		var reader: Reader = Reader.new(packet, true, HEADER_BYTES)
		_read_body(reader, message, limits)
		if not reader.valid or reader.remaining() != 0 or V.body_size(message, limits) < 0:
			return T.Result.new(T.Code.INVALID_PACKET)
	var result: T.Result = T.Result.new()
	result.message = message
	return result


static func encode_config(config: Variant, limits: Variant) -> T.Result:
	if not config is T.Config or not limits is T.Limits:
		return T.Result.new(T.Code.INVALID_TYPE)
	if not V.limits(limits):
		return T.Result.new(T.Code.INVALID_LIMITS)
	if not V.config(config):
		return T.Result.new(T.Code.INVALID_MESSAGE)
	if V.CONFIG_FIXED_BYTES + config.input_width + config.player_count * 8 > limits.max_packet_bytes:
		return T.Result.new(T.Code.LIMIT_EXCEEDED)
	var writer: StreamPeerBuffer = _writer()
	_write_config(writer, config)
	var result: T.Result = T.Result.new()
	result.bytes = writer.data_array.duplicate()
	return result


static func configuration_matches(first: Variant, second: Variant, limits: Variant) -> bool:
	var a: T.Result = encode_config(first, limits)
	var b: T.Result = encode_config(second, limits)
	return a.code == T.Code.OK and b.code == T.Code.OK and a.bytes == b.bytes


## Layout-independent owned fields for differential oracles; irrelevant fields are omitted.
static func semantic_projection(message: Variant, limits: Variant) -> T.Result:
	var result: T.Result = encode(message, limits)
	if result.code == T.Code.OK:
		result.bytes = PackedByteArray()
		result.projection = Projector.project(message)
	return result


## Read a quality token from an already encoded or accepted legacy packet.
static func quality_token(packet: PackedByteArray, kind: int) -> PackedByteArray:
	var prefix: int = 2 if kind == T.Kind.QUALITY_REPORT else 0
	if packet.size() != HEADER_BYTES + prefix + 16 or packet[6] != kind:
		return PackedByteArray()
	return packet.slice(HEADER_BYTES + prefix)


static func _writer() -> StreamPeerBuffer:
	var writer: StreamPeerBuffer = StreamPeerBuffer.new()
	writer.big_endian = false
	return writer


static func _write_config(writer: StreamPeerBuffer, config: T.Config) -> void:
	writer.put_u8(config.player_count)
	writer.put_u32(config.input_width)
	writer.put_u32(config.fps)
	writer.put_u16(config.max_prediction)
	writer.put_u16(config.input_delay)
	writer.put_u32(config.desync_interval)
	writer.put_u32(config.input_format)
	writer.put_u32(config.snapshot_format)
	writer.put_u32(config.checksum_algorithm)
	writer.put_u32(config.queue_capacity)
	writer.put_data(config.neutral_input)
	for identity: PackedByteArray in config.roster:
		writer.put_data(identity)


static func _write_body(writer: StreamPeerBuffer, message: T.Message) -> void:
	match message.kind:
		T.Kind.SYNC_REQUEST, T.Kind.SYNC_REPLY:
			writer.put_data(message.token)
			writer.put_u8(message.min_compat_version)
			writer.put_u32(message.features)
			_write_config(writer, message.config)
			writer.put_data(message.config_digest)
			writer.put_u32(message.max_packet_bytes)
		T.Kind.INPUT:
			writer.put_32(message.start_frame)
			writer.put_32(message.ack_frame)
			writer.put_u16(message.frame_count)
			writer.put_u8(message.players.size())
			writer.put_data(message.players)
			writer.put_u8(message.statuses.size())
			for status: T.Status in message.statuses:
				writer.put_u8(1 if status.disconnected else 0)
				writer.put_32(status.last_frame)
				writer.put_u16(status.epoch)
			writer.put_u32(message.data.size())
			writer.put_data(message.data)
		T.Kind.INPUT_ACK:
			writer.put_32(message.ack_frame)
		T.Kind.QUALITY_REPORT:
			writer.put_16(message.frame_advantage)
			writer.put_data(message.token)
		T.Kind.QUALITY_REPLY:
			writer.put_data(message.token)
		T.Kind.CHECKSUM_REPORT:
			writer.put_32(message.frame)
			writer.put_data(message.checksum)
		T.Kind.GOODBYE:
			writer.put_u8(message.reason)
		T.Kind.FLOOR_REQUEST, T.Kind.FLOOR_REPLY:
			writer.put_u32(message.round_seq)
			if message.kind == T.Kind.FLOOR_REPLY:
				writer.put_u8(message.floors.size())
				for frame: int in message.floors:
					writer.put_32(frame)
		T.Kind.DROP_BARRIER:
			writer.put_u8(message.phase)
			writer.put_u8(message.stage)
			writer.put_u8(message.reason)
			writer.put_u8(0)
			writer.put_u16(message.coordinator)
			writer.put_u16(message.coordinator_generation)
			writer.put_u32(message.operation)
			writer.put_u64(message.target_set_digest)
			writer.put_32(message.cut)
			writer.put_32(message.bound)
			writer.put_32(message.available_through)
			writer.put_u64(message.cut_digest)
			writer.put_u16(message.chunk_index)
			writer.put_u16(message.chunk_count)
			writer.put_u8(message.witnessed)
			writer.put_u8(0)
			writer.put_u32(message.data.size())
			writer.put_data(message.data)
			writer.put_u32(message.bytes.size())
			writer.put_data(message.bytes)
			writer.put_u64(message.participants_digest)


static func _read_config(reader: Reader) -> T.Config:
	var config: T.Config = T.Config.new()
	config.player_count = reader.number(1)
	config.input_width = reader.number(4)
	config.fps = reader.number(4)
	config.max_prediction = reader.number(2)
	config.input_delay = reader.number(2)
	config.desync_interval = reader.number(4)
	config.input_format = reader.number(4)
	config.snapshot_format = reader.number(4)
	config.checksum_algorithm = reader.number(4)
	config.queue_capacity = reader.number(4)
	if config.player_count < 2 or config.player_count > 8 or config.input_width < 1 or config.input_width > 65536:
		reader.valid = false
		return config
	config.neutral_input = reader.take(config.input_width)
	config.roster.clear()
	for index: int in range(config.player_count):
		config.roster.append(reader.take(8))
	return config


static func _read_body(reader: Reader, message: T.Message, limits: T.Limits) -> void:
	match message.kind:
		T.Kind.SYNC_REQUEST, T.Kind.SYNC_REPLY:
			message.token = reader.take(16)
			message.min_compat_version = reader.number(1)
			message.features = reader.number(4)
			message.config = _read_config(reader)
			message.config_digest = reader.take(8)
			message.max_packet_bytes = reader.number(4)
		T.Kind.INPUT_ACK:
			message.ack_frame = reader.number(4, true)
		T.Kind.QUALITY_REPORT:
			message.frame_advantage = reader.number(2, true)
			message.token = reader.take(16)
		T.Kind.QUALITY_REPLY:
			message.token = reader.take(16)
		T.Kind.CHECKSUM_REPORT:
			message.frame = reader.number(4, true)
			message.checksum = reader.take(16)
		T.Kind.GOODBYE:
			message.reason = reader.number(1)
		T.Kind.FLOOR_REQUEST, T.Kind.FLOOR_REPLY:
			message.round_seq = reader.number(4)
			if message.kind == T.Kind.FLOOR_REPLY:
				var count: int = reader.number(1)
				if count != limits.player_count:
					reader.valid = false
					return
				for index: int in range(count):
					message.floors.append(reader.number(4, true))
		T.Kind.DROP_BARRIER:
			message.phase = reader.number(1)
			message.stage = reader.number(1)
			message.reason = reader.number(1)
			if reader.number(1) != 0:
				reader.valid = false
				return
			message.coordinator = reader.number(2)
			message.coordinator_generation = reader.number(2)
			message.operation = reader.number(4)
			message.target_set_digest = reader.number(8)
			message.cut = reader.number(4, true)
			message.bound = reader.number(4, true)
			message.available_through = reader.number(4, true)
			message.cut_digest = reader.number(8)
			message.chunk_index = reader.number(2)
			message.chunk_count = reader.number(2)
			message.witnessed = reader.number(1)
			if message.witnessed > 1 or reader.number(1) != 0:
				reader.valid = false
				return
			var targets: int = reader.number(4)
			if targets < 0 or targets > limits.max_packet_bytes:
				reader.valid = false
				return
			message.data = reader.take(targets)
			var payload: int = reader.number(4)
			if payload < 0 or payload > limits.max_packet_bytes:
				reader.valid = false
				return
			message.bytes = reader.take(payload)
			message.participants_digest = reader.number(8)


## Parse the hot INPUT body directly from the packet. Header counts and frame
## domains, player content, status fields, exact status count and declared byte
## count are validated before status records or payload bytes are copied. The
## player slice is bounded by the configured roster size. Returns the next
## offset, or -1.
static func _read_input(packet: PackedByteArray, offset: int, message: T.Message, limits: T.Limits) -> int:
	var size: int = packet.size()
	if offset + 11 > size:
		return -1
	var start_frame: int = packet.decode_s32(offset)
	var ack_frame: int = packet.decode_s32(offset + 4)
	var frame_count: int = packet.decode_u16(offset + 8)
	var count: int = packet.decode_u8(offset + 10)
	offset += 11
	if not V.input_header_valid(start_frame, ack_frame, frame_count, count, limits):
		return -1
	if offset + count > size:
		return -1
	var players: PackedByteArray = packet.slice(offset, offset + count)
	if not V.input_players_valid(players, limits):
		return -1
	offset += count
	if offset >= size or packet.decode_u8(offset) != limits.player_count:
		return -1
	offset += 1
	var slots: int = limits.player_count
	if offset + slots * 7 + 4 > size:
		return -1
	var status_start: int = offset
	for index: int in range(slots):
		var status_offset: int = status_start + index * 7
		if packet.decode_u8(status_offset) > 1:
			return -1
		if not V.input_status_valid(packet.decode_s32(status_offset + 1), packet.decode_u16(status_offset + 5)):
			return -1
	offset = status_start + slots * 7
	var byte_count: int = packet.decode_u32(offset)
	offset += 4
	if byte_count != frame_count * count * limits.input_width or offset + byte_count != size:
		return -1
	var statuses: Array[T.Status] = []
	for index: int in range(slots):
		var status_offset: int = status_start + index * 7
		var status: T.Status = T.Status.new()
		status.disconnected = packet.decode_u8(status_offset) == 1
		status.last_frame = packet.decode_s32(status_offset + 1)
		status.epoch = packet.decode_u16(status_offset + 5)
		statuses.append(status)
	message.start_frame = start_frame
	message.ack_frame = ack_frame
	message.frame_count = frame_count
	message.players = players
	message.statuses = statuses
	message.data = packet.slice(offset, size)
	return size


## Decode the bytes a caller just encoded. A failed encode has no canonical
## bytes, so its code is returned instead of decoding an empty array.
static func decode_encoded(encoded: T.Result, limits: T.Limits) -> T.Result:
	if encoded.code != T.Code.OK:
		return T.Result.new(encoded.code)
	return decode(encoded.bytes, limits)
