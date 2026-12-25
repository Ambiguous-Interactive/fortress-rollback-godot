class_name FortressProtocolValidation
extends RefCounted

const T = preload("res://addons/fortress_rollback/protocol/protocol_types.gd")


static func frame(value: int, nullable: bool = true) -> bool:
	return value >= (-1 if nullable else 0) and value <= 2147483647


static func limits(value: T.Limits) -> bool:
	return (
		value.max_packet_bytes >= 44 and value.max_packet_bytes <= 1048576 and value.max_input_frames >= 1 and value.max_input_frames <= 65535
		and value.player_count >= 2 and value.player_count <= 8 and value.input_width >= 1 and value.input_width <= 65536
		and value.expected_session_id.size() in [0, 16] and value.expected_sender_id.size() in [0, 8] and value.expected_connection_id.size() in [0, 8]
	)


## Bounds for the receive packet limit a peer advertises while connecting.
const MIN_PACKET_BYTES: int = 44
const MAX_PACKET_BYTES: int = 1048576
## Fixed-width configuration bytes before the neutral input and roster.
const CONFIG_FIXED_BYTES: int = 33


## Peer-session symmetric delay budget: truncating (queue_capacity - 2 * max_prediction - 2) / 2.
static func max_input_delay(queue_capacity: int, max_prediction: int) -> int:
	return (queue_capacity - 2 * max_prediction - 2) / 2


static func config(value: T.Config) -> bool:
	if value == null:
		return false
	if value.player_count < 2 or value.player_count > 8 or value.input_width < 1 or value.input_width > 65536:
		return false
	if value.fps < 1 or value.fps > 4294967295 or value.max_prediction < 0 or value.max_prediction > 128:
		return false
	if value.input_delay < 0 or value.input_delay > 65535 or value.desync_interval < 0 or value.desync_interval > 4294967295:
		return false
	if value.queue_capacity < 2 or value.queue_capacity > 65536:
		return false
	for identifier: int in [value.input_format, value.snapshot_format, value.checksum_algorithm]:
		if identifier < 1 or identifier > 4294967295:
			return false
	if value.neutral_input.size() != value.input_width or value.roster.size() != value.player_count:
		return false
	for identity: PackedByteArray in value.roster:
		if identity.size() != 8:
			return false
	return true


static func identity(message: T.Message, bounds: T.Limits) -> bool:
	return (
		(bounds.expected_session_id.is_empty() or bounds.expected_session_id == message.session_id)
		and (bounds.expected_sender_id.is_empty() or bounds.expected_sender_id == message.sender_id)
		and (bounds.expected_connection_id.is_empty() or bounds.expected_connection_id == message.connection_id)
	)


## Negative length means malformed. Arithmetic stays below signed-64 bounds.
static func body_size(message: T.Message, bounds: T.Limits) -> int:
	if message.session_id.size() != 16 or message.sender_id.size() != 8 or message.connection_id.size() != 8:
		return -1
	match message.kind:
		T.Kind.SYNC_REQUEST, T.Kind.SYNC_REPLY:
			if message.token.size() != 16 or message.min_compat_version < 0 or message.min_compat_version > 255:
				return -1
			if message.features < 0 or message.features > 4294967295 or message.config_digest.size() != 8 or not config(message.config):
				return -1
			if message.max_packet_bytes < MIN_PACKET_BYTES or message.max_packet_bytes > MAX_PACKET_BYTES:
				return -1
			return 33 + CONFIG_FIXED_BYTES + message.config.input_width + message.config.player_count * 8
		T.Kind.INPUT:
			if not input_valid(message, bounds):
				return -1
			return 16 + message.players.size() + message.statuses.size() * 7 + message.data.size()
		T.Kind.INPUT_ACK:
			return 4 if frame(message.ack_frame) else -1
		T.Kind.QUALITY_REPORT:
			return 18 if message.token.size() == 16 and message.frame_advantage >= -32768 and message.frame_advantage <= 32767 else -1
		T.Kind.QUALITY_REPLY:
			return 16 if message.token.size() == 16 else -1
		T.Kind.CHECKSUM_REPORT:
			return 20 if frame(message.frame, false) and message.checksum.size() == 16 else -1
		T.Kind.KEEP_ALIVE:
			return 0
		T.Kind.GOODBYE:
			return 1 if message.reason >= 0 and message.reason <= 255 else -1
		T.Kind.FLOOR_REQUEST, T.Kind.FLOOR_REPLY:
			if message.round_seq < 0 or message.round_seq > 4294967295:
				return -1
			if message.kind == T.Kind.FLOOR_REQUEST:
				return 4
			if message.floors.size() != bounds.player_count:
				return -1
			for floor_frame: int in message.floors:
				if not frame(floor_frame):
					return -1
			return 5 + 4 * message.floors.size()
		T.Kind.DROP_BARRIER:
			if message.phase < 1 or message.phase > 5:
				return -1
			if message.stage < 0 or message.stage > 5:
				return -1
			if message.reason < 0 or message.reason > 255:
				return -1
			if message.coordinator < 0 or message.coordinator > 65535:
				return -1
			if message.coordinator_generation < 0 or message.coordinator_generation > 65535:
				return -1
			if message.operation < 0 or message.operation > 4294967295:
				return -1
			if message.target_set_digest < 0 or message.cut_digest < 0:
				return -1
			if message.participants_digest < 0:
				return -1
			if not frame(message.cut) or not frame(message.bound) or not frame(message.available_through):
				return -1
			if message.chunk_index < 0 or message.chunk_index > 65535:
				return -1
			if message.chunk_count < 0 or message.chunk_count > 64:
				return -1
			if message.witnessed < 0 or message.witnessed > 1:
				return -1
			if message.bytes.size() > 4096:
				return -1
			if not _targets(message.data, bounds.player_count):
				return -1
			return T.BARRIER_BODY_BYTES + message.data.size() + message.bytes.size()
	return -1


static func input_header_valid(start_frame: int, ack_frame: int, frame_count: int, player_count: int, bounds: T.Limits) -> bool:
	if not frame(start_frame, false) or not frame(ack_frame):
		return false
	if frame_count < 1 or frame_count > bounds.max_input_frames:
		return false
	if start_frame > 2147483647 - (frame_count - 1):
		return false
	return player_count >= 1 and player_count <= bounds.player_count


static func input_players_valid(players: PackedByteArray, bounds: T.Limits) -> bool:
	if players.is_empty() or players.size() > bounds.player_count:
		return false
	var previous: int = -1
	for player: int in players:
		if player <= previous or player >= bounds.player_count:
			return false
		previous = player
	return true


static func input_status_valid(last_frame: int, epoch: int) -> bool:
	return frame(last_frame) and epoch >= 0 and epoch <= 65535


## INPUT geometry shared by the body-size estimator and the direct decoder.
static func input_valid(message: T.Message, bounds: T.Limits) -> bool:
	if not input_header_valid(message.start_frame, message.ack_frame, message.frame_count, message.players.size(), bounds):
		return false
	if message.statuses.size() != bounds.player_count or not input_players_valid(message.players, bounds):
		return false
	for status: T.Status in message.statuses:
		if status == null or not input_status_valid(status.last_frame, status.epoch):
			return false
	if message.data.size() != message.frame_count * message.players.size() * bounds.input_width:
		return false
	return true


## The barrier's target list: a bounded count of strictly increasing slots, each with its era.
static func _targets(data: PackedByteArray, player_count: int) -> bool:
	if data.is_empty() or data.size() % 3 != 0:
		return false
	var previous: int = -1
	var index: int = 0
	while index < data.size():
		var slot: int = data[index]
		if slot <= previous or slot >= player_count:
			return false
		previous = slot
		index += 3
	return true
