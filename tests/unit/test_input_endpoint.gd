extends RefCounted

# Value: protects=retention before ACK and loss recovery; fails_when=invalid packets trim history or duplicate traffic starves retries; why_new=first input endpoint; seam=none
const E = preload("res://addons/fortress_rollback/protocol/input_endpoint.gd")
const I = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")
const H = preload("res://addons/fortress_rollback/protocol/handshake_types.gd")
const T = preload("res://addons/fortress_rollback/protocol/protocol_types.gd")
const Codec = preload("res://addons/fortress_rollback/protocol/protocol_codec.gd")
const L = preload("res://addons/fortress_rollback/protocol/lifecycle_types.gd")
const Checksums = preload("res://addons/fortress_rollback/core/peer_checksums.gd")
const SessionTypes = preload("res://addons/fortress_rollback/core/session_types.gd")
const PeerSession = preload("res://addons/fortress_rollback/core/peer_session.gd")

const CHECKSUM_KIND_OFFSET: int = 6
const CHECKSUM_BODY_LENGTH_OFFSET: int = 40
const CHECKSUM_FRAME_OFFSET: int = 44
const CHECKSUM_BYTES_OFFSET: int = 48
const FLOOR_KIND_OFFSET: int = 6
const FLOOR_BODY_LENGTH_OFFSET: int = 40
const FLOOR_BODY_OFFSET: int = 44
const FLOOR_COUNT_OFFSET: int = 48
const FLOOR_FLOORS_OFFSET: int = 49
const INPUT_BODY_LENGTH_OFFSET: int = 40
const INPUT_START_FRAME_OFFSET: int = 44
const INPUT_ACK_FRAME_OFFSET: int = 48
const INPUT_FRAME_COUNT_OFFSET: int = 52
const INPUT_PLAYERS_COUNT_OFFSET: int = 54
const INPUT_PLAYERS_OFFSET: int = 55
const INPUT_STATUSES_COUNT_OFFSET: int = 58
const INPUT_STATUSES_OFFSET: int = 59
const INPUT_FIRST_STATUS_LAST_FRAME_OFFSET: int = 60
const INPUT_BYTE_COUNT_OFFSET: int = 87
const INPUT_DATA_OFFSET: int = 91
const INPUT_BATCH_BYTES: int = 97
const INPUT_ZERO_PLAYER_BYTE_COUNT_OFFSET: int = 84
const INPUT_ACK_BODY_OFFSET: int = 44
const SINGLE_PLAYER_STATUSES_COUNT_OFFSET: int = 56
const SINGLE_PLAYER_FIRST_STATUS_LAST_FRAME_OFFSET: int = 58
const SINGLE_PLAYER_BYTE_COUNT_OFFSET: int = 71
const SINGLE_PLAYER_DATA_OFFSET: int = 75


class Sink:
	extends RefCounted
	var frames: Dictionary = { }
	var fail_frame: int = -1
	var calls: int = 0
	var endpoint: E = null
	var reentry: Array[int] = []


	func accept(frame: int, data: PackedByteArray) -> int:
		calls += 1
		if endpoint != null:
			reentry.append(endpoint.poll(100))
			reentry.append(endpoint.submit(0, PackedByteArray([1]), [], 100))
			reentry.append(endpoint.begin(100, PackedByteArray()))
			reentry.append(endpoint.receive(PackedByteArray(), PackedByteArray(), 100))
			reentry.append(endpoint.configure(null, null, null, null, null))
			reentry.append(endpoint.drain_outbox().size())
		if frame == fail_frame:
			return 1
		frames[frame] = data.duplicate()
		data.fill(255)
		return 0


class FailingDecodeEndpoint:
	extends E
	var remaining_failures: int = 0


	func _decode_local(encoded: T.Result, limits: T.Limits) -> T.Result:
		if remaining_failures > 0:
			remaining_failures -= 1
			return T.Result.new(T.Code.INVALID_PACKET)
		return super._decode_local(encoded, limits)


class ChecksumStatus:
	extends RefCounted
	var current_frame: int = 0
	var confirmed_frame: int = 0
	var pending_rollback_frame: int = -1


class ChecksumSource:
	extends RefCounted
	var current_frame: int = 0
	var confirmed_frame: int = 0
	var pending_rollback_frame: int = -1
	var saves: Array[Dictionary] = []


	func add_save(frame: int, checksum: PackedByteArray) -> void:
		saves.append({ "frame": frame, "checksum": checksum.duplicate() })


	func status() -> RefCounted:
		var result: ChecksumStatus = ChecksumStatus.new()
		result.current_frame = current_frame
		result.confirmed_frame = confirmed_frame
		result.pending_rollback_frame = pending_rollback_frame
		return result


	func confirmed_checksums(include_boundary: bool = false) -> Array[Dictionary]:
		var result: Array[Dictionary] = []
		if not include_boundary:
			return result
		for saved: Dictionary in saves:
			result.append({ "frame": saved.frame, "checksum": saved.checksum.duplicate() })
		return result


func cases() -> PackedStringArray:
	return PackedStringArray(
		[
			"loss_ack",
			"input_gap_regressions",
			"delayed_start",
			"reference_skip",
			"retry",
			"validation",
			"retention",
			"capacity",
			"pending_output_boundary",
			"ownership",
			"status_nudge",
			"status_nudge_transitions",
			"input_batch_shape",
			"input_ack_admission",
			"input_send_retransmission",
			"connect_status_convergence",
			"floor_round_admission",
			"checksum_report_retention",
			"datagram_budget_accounting",
			"construction_geometry",
			"decode_preflight",
		]
	)


func run_case(name: String, context: RefCounted) -> void:
	match name:
		"loss_ack":
			_loss_ack(context)
		"input_gap_regressions":
			_input_gap_regressions(context)
		"delayed_start":
			_delayed_start(context)
		"reference_skip":
			_reference_skip(context)
		"retry":
			_retry(context)
		"validation":
			_validation(context)
		"retention":
			_retention(context)
		"capacity":
			_capacity(context)
		"pending_output_boundary":
			_pending_output_boundary(context)
		"ownership":
			_ownership(context)
		"status_nudge":
			_status_nudge(context)
		"status_nudge_transitions":
			_status_nudge_transitions(context)
		"input_batch_shape":
			_input_batch_shape(context)
		"input_ack_admission":
			_input_ack_admission(context)
		"input_send_retransmission":
			_input_send_retransmission(context)
		"connect_status_convergence":
			_connect_status_convergence(context)
		"floor_round_admission":
			_floor_round_admission(context)
		"checksum_report_retention":
			_checksum_report_retention(context)
		"datagram_budget_accounting":
			_datagram_budget_accounting(context)
		"construction_geometry":
			_construction_geometry(context)
		"decode_preflight":
			_decode_preflight(context)
	context.finish()


func _id(value: int, width: int = 8) -> PackedByteArray:
	var result: PackedByteArray = PackedByteArray()
	result.resize(width)
	result[0] = value
	return result


func _local(sender: int = 1, roster: Array[PackedByteArray] = [], delay: int = 0) -> T.Message:
	var message: T.Message = T.Message.new()
	message.kind = T.Kind.SYNC_REQUEST
	message.sender_id = _id(sender)
	message.connection_id = _id(10 * sender)
	message.session_id = _id(9, 16)
	if roster.is_empty():
		message.config.roster = [_id(1), _id(2)]
	else:
		message.config.roster = roster
	message.config.player_count = message.config.roster.size()
	message.config.input_delay = delay
	return message


func _statuses(count: int = 2, last_frame: int = -1) -> Array[T.Status]:
	var result: Array[T.Status] = []
	for slot: int in range(count):
		var value: T.Status = T.Status.new()
		value.last_frame = last_frame
		result.append(value)
	return result


func _status_frames(statuses: Array[T.Status]) -> Array[int]:
	var result: Array[int] = []
	for value: T.Status in statuses:
		result.append(value.last_frame)
	return result


func _cache_frames(statuses: Array[Dictionary]) -> Array[int]:
	var result: Array[int] = []
	for value: Dictionary in statuses:
		result.append(value.last_frame)
	return result


func _ready(
	sink: Sink,
	options: I.Options = null,
	roster: Array[PackedByteArray] = [],
	delay: int = 0,
	max_packet: int = 65536,
	remote_packet: int = 65536,
	remote_delay: int = -1,
	begin_us: int = 0,
	lifecycle_options: L.Options = null,
) -> E:
	var endpoint: E = E.new()
	var handshake_options: H.Options = H.Options.new()
	handshake_options.roundtrips = 1
	handshake_options.max_packet_bytes = max_packet
	endpoint.configure(_local(1, roster, delay), _id(2), handshake_options, options if options != null else I.Options.new(), sink.accept, lifecycle_options)
	endpoint.begin(begin_us, _id(1, 16))
	endpoint.drain_outbox()
	var reply: T.Message = _local(2, roster, delay if remote_delay < 0 else remote_delay)
	reply.kind = T.Kind.SYNC_REPLY
	reply.token = _id(1, 16)
	reply.max_packet_bytes = remote_packet
	var limits: T.Limits = T.Limits.new()
	limits.player_count = reply.config.player_count
	endpoint.receive(Codec.encode(reply, limits).bytes, _id(2), begin_us + 1)
	endpoint.drain_events()
	endpoint.drain_transitions()
	return endpoint


func _input(start: int, bytes: PackedByteArray, ack: int = -1, players: PackedByteArray = PackedByteArray([1]), count: int = 2) -> T.Message:
	var message: T.Message = _local(2)
	message.kind = T.Kind.INPUT
	message.start_frame = start
	message.players = players
	message.frame_count = bytes.size() / players.size()
	message.statuses = _statuses(count)
	message.data = bytes
	message.ack_frame = ack
	return message


func _encode(message: T.Message, count: int = 2) -> PackedByteArray:
	var limits: T.Limits = T.Limits.new()
	limits.player_count = count
	return Codec.encode(message, limits).bytes


func _limits(count: int, max_frames: int = 128) -> T.Limits:
	var limits: T.Limits = T.Limits.new()
	limits.player_count = count
	limits.max_input_frames = max_frames
	return limits


func _encode_code(message: T.Message, count: int = 4) -> int:
	return Codec.encode(message, _limits(count)).code


func _floor_message(kind: int, sequence: int, floors: PackedInt32Array = PackedInt32Array()) -> T.Message:
	var message: T.Message = _local(2)
	message.kind = kind
	message.round_seq = sequence
	message.floors = floors.duplicate()
	return message


func _floor_request(sequence: int) -> T.Message:
	return _floor_message(T.Kind.FLOOR_REQUEST, sequence)


func _floor_reply(sequence: int, floors: PackedInt32Array) -> T.Message:
	return _floor_message(T.Kind.FLOOR_REPLY, sequence, floors)


func _floor_values(message: T.Message) -> Array[int]:
	var values: Array[int] = []
	for value: int in message.floors:
		values.append(value)
	return values


func _checksum_message(frame: int, checksum: PackedByteArray, sender: int = 2) -> T.Message:
	var message: T.Message = _local(sender)
	message.kind = T.Kind.CHECKSUM_REPORT
	message.frame = frame
	message.checksum = checksum.duplicate()
	return message


func _checksum_bytes(frame: int, checksum: PackedByteArray, sender: int = 2) -> PackedByteArray:
	return _encode(_checksum_message(frame, checksum, sender))


func _checksum_pattern(value: int) -> PackedByteArray:
	var result: PackedByteArray = PackedByteArray()
	result.resize(16)
	result.fill(value)
	return result


func _assert_preserved(context: RefCounted, endpoint: E, sink: Sink, before: Dictionary, label: String, sink_calls: int = 0) -> void:
	var actual: Dictionary = { "status": endpoint.status(), "outbox": endpoint.drain_outbox(), "events": endpoint.drain_events() }
	actual["transitions"] = endpoint.drain_transitions()
	actual["sink_calls"] = sink.calls
	context.equal(actual, { "status": before, "outbox": [], "events": [], "transitions": [], "sink_calls": sink_calls }, label)


func _ack_packet(frame: int) -> PackedByteArray:
	var message: T.Message = _local(2)
	message.kind = T.Kind.INPUT_ACK
	message.ack_frame = frame
	return _encode(message)


func _decoded(packet: PackedByteArray, count: int = 2) -> T.Message:
	var limits: T.Limits = T.Limits.new()
	limits.player_count = count
	return Codec.decode(packet, limits).message


func _loss_ack(context: RefCounted) -> void:
	var sink: Sink = Sink.new()
	var endpoint: E = _ready(sink)
	for frame: int in range(3):
		context.equal(endpoint.submit(frame, PackedByteArray([10 + frame]), _statuses(), 2 + frame), I.Code.OK, "retain consecutive local sample")
		var sent: T.Message = _decoded(endpoint.drain_outbox()[0])
		context.equal(sent.start_frame, 0, "resend oldest unacknowledged prefix")
		context.equal(sent.frame_count, frame + 1, "batch all retained inputs")
		context.equal(sent.ack_frame, -1, "no invented remote retention")
	context.equal(endpoint.receive(_ack_packet(3), _id(2), 5), I.Code.OK, "future ACK ignored")
	context.equal(endpoint.status().pending_frames, 3, "future ACK preserves history")
	context.equal(endpoint.receive(_ack_packet(1), _id(2), 6), I.Code.OK, "inclusive ACK")
	context.equal(endpoint.status().pending.keys(), [2], "ACK removes through its frame")
	context.equal(endpoint.receive(_ack_packet(0), _id(2), 7), I.Code.OK, "stale ACK")
	context.equal(endpoint.status().last_acked_frame, 1, "stale ACK cannot rewind")
	context.equal(endpoint.receive(_encode(_input(1, PackedByteArray([8]))), _id(2), 8), I.Code.OK, "initial gap ignored")
	context.equal(sink.frames, { }, "gap never reaches sink")
	context.equal(_decoded(endpoint.drain_outbox()[0]).ack_frame, -1, "gap reACKs contiguous floor")
	var bytes: PackedByteArray = _encode(_input(0, PackedByteArray([7, 8]), 2))
	context.equal(endpoint.receive(bytes, _id(2), 9), I.Code.OK, "complete missing prefix")
	context.equal(sink.frames, { 0: PackedByteArray([7]), 1: PackedByteArray([8]) }, "retain each frame before ack")
	context.equal(endpoint.status().pending_frames, 0, "valid piggyback inclusive ACK")
	context.equal(_decoded(endpoint.drain_outbox()[0]).ack_frame, 1, "advertise retained prefix")
	context.equal(endpoint.receive(bytes, _id(2), 10), I.Code.OK, "lost ACK repaired by duplicate")
	context.equal(sink.frames.size(), 2, "duplicate never reapplies input")
	context.equal(_decoded(endpoint.drain_outbox()[0]).ack_frame, 1, "duplicate cumulative ACK")
	context.state(0, JSON.stringify(endpoint.status()).to_utf8_buffer())


# Value: protects=post-start contiguous input; fails_when=gap advances retained frame or event; why_new=loss_ack covers initial gap; seam=none
func _input_gap_regressions(context: RefCounted) -> void:
	var sink: Sink = Sink.new()
	var endpoint: E = _ready(sink)
	var prefix: PackedByteArray = PackedByteArray()
	for frame: int in range(16):
		prefix.append(frame)
	context.equal(endpoint.receive(_encode(_input(0, prefix)), _id(2), 2), I.Code.OK, "establish the saved regression prefix")
	endpoint.drain_outbox()
	endpoint.drain_events()
	context.equal(endpoint.status().last_received_frame, 15, "retained frame before either saved case")
	var before: Dictionary = sink.frames.duplicate(true)
	var calls_before: int = sink.calls

	context.equal(endpoint.receive(_encode(_input(17, PackedByteArray([17]))), _id(2), 3), I.Code.OK, "gapped packet is handled")
	context.equal(endpoint.status().last_received_frame, 15, "a two-frame jump preserves the retained frontier")
	context.equal(endpoint.status().received.has(17), false, "a two-frame jump never enters receive history")
	context.equal(sink.calls, calls_before, "a two-frame jump never calls the retention sink")
	context.equal(sink.frames, before, "a two-frame jump preserves the retained sink bytes")
	context.equal(endpoint.drain_events(), [], "a two-frame jump publishes no input event")
	context.equal(_decoded(endpoint.drain_outbox()[0]).ack_frame, 15, "a two-frame jump re-ACKs only the retained prefix")

	context.equal(endpoint.receive(_encode(_input(16, PackedByteArray([16]))), _id(2), 4), I.Code.OK, "the exact next frame is accepted")
	context.equal(sink.frames.get(16), PackedByteArray([16]), "the next frame retains its bytes")
	var retained: Dictionary = endpoint.status()
	context.equal(retained.received.get(15), PackedByteArray([15]), "the endpoint retains the decode reference")
	context.equal(retained.received.get(16), PackedByteArray([16]), "the endpoint owns the exact next frame")
	context.equal(retained.received.has(17), false, "accepting the next frame does not stage the rejected jump")
	context.equal(retained.last_received_frame, 16, "only the next frame advances the frontier")
	context.equal(endpoint.drain_events(), [{ "kind": "inputs_received", "start_frame": 16, "frame_count": 1 }], "one contiguous input event")
	context.equal(_decoded(endpoint.drain_outbox()[0]).ack_frame, 16, "cumulative ACK includes the retained next frame")
	context.state(16, JSON.stringify(endpoint.status()).to_utf8_buffer())


func _delayed_start(context: RefCounted) -> void:
	# The first frame lands at the peer's own declared delay: a peer that starts two frames
	# late binds and its rows arrive on time, while an earlier start stays a refused gap.
	var sink: Sink = Sink.new()
	var endpoint: E = _ready(sink, null, [], 0, 65536, 65536, 2)
	context.equal(endpoint.receive(_encode(_input(2, PackedByteArray([9]))), _id(2), 2), I.Code.OK, "peer's declared delay starts its stream")
	context.equal(sink.frames, { 2: PackedByteArray([9]) }, "late-start row retained")
	context.equal(_decoded(endpoint.drain_outbox()[0]).ack_frame, 2, "cumulative ACK covers the delayed start")
	context.equal(endpoint.receive(_encode(_input(1, PackedByteArray([8]))), _id(2), 3), I.Code.OK, "a row below the bound start stays stale")
	context.equal(sink.frames.size(), 1, "no row below the declared start")
	context.equal(_decoded(endpoint.drain_outbox()[0]).ack_frame, 2, "stale row reACKs the floor")
	context.state(0, JSON.stringify(endpoint.status()).to_utf8_buffer())


func _reference_skip(context: RefCounted) -> void:
	# The pinned upstream decodes every flight against the row one frame before its start
	# (the zeroed seed when nothing has arrived yet): a mid-stream flight that re-sends an
	# unacknowledged prefix carries a reference the receiver never held, so it stages
	# nothing and re-acks its high-water — climbing past it desynchronizes the mesh's
	# acknowledged prefix, which the wrap-flood delay corpus caught against the oracle.
	var sink: Sink = Sink.new()
	var endpoint: E = _ready(sink, null, [], 0, 65536, 65536, 1)
	endpoint.submit(0, PackedByteArray([3]), _statuses(), 2)
	context.equal(_decoded(endpoint.drain_outbox()[0]).ack_frame, -1, "pending row awaits acknowledgement")
	context.equal(endpoint.receive(_encode(_input(1, PackedByteArray([9]))), _id(2), 3), I.Code.OK, "declared delay starts the stream")
	context.equal(sink.frames, { 1: PackedByteArray([9]) }, "first flight stages its row")
	context.equal(_decoded(endpoint.drain_outbox()[0]).ack_frame, 1, "ack covers the staged row")
	context.equal(endpoint.receive(_encode(_input(1, PackedByteArray([9, 10]), 0)), _id(2), 4), I.Code.OK, "flight against a missing reference accepted")
	context.equal(sink.frames, { 1: PackedByteArray([9]) }, "frame 2 never stages past its missing reference")
	context.equal(_decoded(endpoint.drain_outbox()[0]).ack_frame, 1, "reference skip reACKs the high-water")
	context.equal(endpoint.status().pending_frames, 0, "piggyback ACK consumed without staging")
	context.equal(endpoint.status().last_received_frame, 1, "high-water unchanged")
	context.equal(endpoint.receive(_encode(_input(2, PackedByteArray([10]))), _id(2), 5), I.Code.OK, "flight against the held reference decodes")
	context.equal(sink.frames, { 1: PackedByteArray([9]), 2: PackedByteArray([10]) }, "row past a held reference stages")
	context.equal(_decoded(endpoint.drain_outbox()[0]).ack_frame, 2, "ack covers the newly staged row")
	context.state(0, JSON.stringify(endpoint.status()).to_utf8_buffer())


func _retry(context: RefCounted) -> void:
	var options: I.Options = I.Options.new()
	options.retry_interval_us = 200
	var sink: Sink = Sink.new()
	var endpoint: E = _ready(sink, options)
	endpoint.submit(0, PackedByteArray([3]), _statuses(), 2)
	endpoint.drain_outbox()
	context.equal(endpoint.receive(_encode(_input(0, PackedByteArray([4]))), _id(2), 100), I.Code.OK, "new input refreshes pacer")
	endpoint.drain_outbox()
	context.equal(endpoint.receive(_encode(_input(0, PackedByteArray([4]))), _id(2), 290), I.Code.OK, "duplicate input")
	endpoint.drain_outbox()
	endpoint.receive(_ack_packet(-1), _id(2), 299)
	context.equal(endpoint.poll(300), I.Code.OK, "strict retry equality")
	context.equal(endpoint.drain_outbox().size(), 0, "duplicate and ACK cannot move retry")
	context.equal(endpoint.poll(301, null, _statuses(2, 9)), I.Code.OK, "retry after strict interval")
	var retry_packets: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(retry_packets.size(), 1, "duplicate traffic cannot suppress retry")
	if retry_packets.is_empty():
		return
	var retry: T.Message = _decoded(retry_packets[0])
	context.equal(retry.start_frame, 0, "retry retains oldest")
	context.equal(retry.statuses[0].last_frame, 9, "retry uses current gossip")
	context.equal(retry.ack_frame, 0, "retry piggybacks actual receive")
	context.equal(endpoint.submit(1, PackedByteArray([5]), _statuses(), 490), I.Code.OK, "new local send")
	endpoint.drain_outbox()
	context.equal(endpoint.poll(502), I.Code.OK, "local sends do not postpone retry")
	context.equal(endpoint.drain_outbox().size(), 1, "retry paced from preceding retry")
	context.equal(endpoint.status().connect_statuses[0].last_frame, 9, "stale gossip does not rewind")


func _validation(context: RefCounted) -> void:
	var sink: Sink = Sink.new()
	var endpoint: E = _ready(sink)
	endpoint.submit(0, PackedByteArray([5]), _statuses(), 2)
	endpoint.drain_outbox()
	var valid: T.Message = _input(0, PackedByteArray([6]), 0)
	var before: Dictionary = endpoint.status()
	var packets: Array[PackedByteArray] = [PackedByteArray([1])]
	var bad: T.Message = _input(0, PackedByteArray([6]), 0, PackedByteArray([0]))
	packets.append(_encode(bad))
	for packet: PackedByteArray in packets:
		context.equal(endpoint.receive(packet, _id(2), 3), I.Code.INVALID_PACKET, "malformed ownership packet")
		context.equal(endpoint.status(), before, "malformed packet preserves ACK and state")
	context.equal(endpoint.receive(_encode(valid), _id(3), 3), I.Code.WRONG_SOURCE, "attributed source")
	valid.sender_id = _id(3)
	context.equal(endpoint.receive(_encode(valid), _id(2), 3), I.Code.WRONG_SOURCE, "header source")
	valid.sender_id = _id(2)
	valid.connection_id = _id(21)
	context.equal(endpoint.receive(_encode(valid), _id(2), 3), I.Code.WRONG_CONNECTION, "connection era")
	valid.connection_id = _id(20)
	valid.statuses[0].disconnected = true
	context.equal(endpoint.receive(_encode(valid), _id(2), 3), I.Code.UNSUPPORTED_KIND, "disconnect lifecycle explicitly unsupported")
	context.equal(sink.frames.size(), 0, "invalid packets never call retention")
	context.equal(endpoint.status(), before, "all rejected packets atomic")
	for bad_time: Variant in [-1, 1, true, 2.0, null]:
		context.equal(endpoint.poll(bad_time), I.Code.INVALID_ARGUMENT, "clock exact integer and nondecreasing")
	context.equal(endpoint.submit(true, PackedByteArray([1]), _statuses(), 3), I.Code.INVALID_FRAME, "bool frame rejected")
	context.equal(endpoint.submit(1, PackedByteArray([1]), [null, null], 3), I.Code.INVALID_ARGUMENT, "status types rejected")
	context.equal(endpoint.poll(3, null, [null, null]), I.Code.INVALID_ARGUMENT, "poll statuses validated before retry")
	context.equal(endpoint.status(), before, "scalar rejects preserve state")


func _retention(context: RefCounted) -> void:
	var sink: Sink = Sink.new()
	var endpoint: E = _ready(sink)
	sink.endpoint = endpoint
	sink.fail_frame = 1
	endpoint.submit(0, PackedByteArray([3]), _statuses(), 2)
	endpoint.drain_outbox()
	context.equal(endpoint.receive(_encode(_input(0, PackedByteArray([7, 8]), 0)), _id(2), 3), I.Code.INPUT_FAILED, "sink refusal terminal")
	context.equal(endpoint.status().state, "terminated", "fail closed")
	context.equal(endpoint.status().last_received_frame, 0, "only accepted prefix retained")
	context.equal(endpoint.status().last_acked_frame, -1, "piggyback ACK never consumes on sink refusal")
	context.equal(endpoint.drain_outbox().size(), 0, "never ACK unretained frame")
	context.equal(endpoint.drain_events()[0], { "kind": "input_failed", "frame": 1 }, "failure has frame")
	context.equal(sink.reentry, [9, 9, 9, 9, 9, 0, 9, 9, 9, 9, 9, 0], "all mutation reentry guarded through callback")
	context.equal(endpoint.poll(4), I.Code.TERMINATED, "terminal cannot retry")
	context.equal(endpoint.submit(1, PackedByteArray([3]), _statuses(), 4), I.Code.TERMINATED, "terminal cannot submit")
	var retained: Sink = Sink.new()
	var options: I.Options = I.Options.new()
	options.max_received_frames = 1
	endpoint = _ready(retained, options)
	endpoint.receive(_encode(_input(0, PackedByteArray([1, 2, 3]))), _id(2), 2)
	endpoint.drain_outbox()
	context.equal(endpoint.receive(_encode(_input(2, PackedByteArray([99]))), _id(2), 3), I.Code.CONFLICT, "retained actual input immutable")
	context.equal(endpoint.receive(_encode(_input(0, PackedByteArray([99]))), _id(2), 3), I.Code.OK, "pruned stale input ignored")
	context.equal(_decoded(endpoint.drain_outbox()[0]).ack_frame, 2, "pruned stale retransmit reACKs actual prefix")
	context.equal(retained.frames[0], PackedByteArray([1]), "stale input never overwrites sink")


func _capacity(context: RefCounted) -> void:
	var options: I.Options = I.Options.new()
	options.max_pending_frames = 2
	options.max_outbox = 1
	var sink: Sink = Sink.new()
	var endpoint: E = _ready(sink, options)
	endpoint.submit(0, PackedByteArray([3]), _statuses(), 2)
	var before: Dictionary = endpoint.status()
	context.equal(endpoint.submit(1, PackedByteArray([4]), _statuses(), 3), I.Code.BACKPRESSURE, "publication capacity")
	context.equal(endpoint.status(), before, "failed submit never retains partial frame")
	context.equal(endpoint.receive(_encode(_input(0, PackedByteArray([7]), 0)), _id(2), 3), I.Code.BACKPRESSURE, "ACK publication reserved before sink")
	context.equal(sink.frames, { }, "capacity prevents irreversible sink")
	context.equal(endpoint.status(), before, "capacity preserves piggyback ACK")
	endpoint.drain_outbox()
	context.equal(endpoint.submit(1, PackedByteArray([4]), _statuses(), 3), I.Code.OK, "drain recovers")
	endpoint.drain_outbox()
	context.equal(endpoint.submit(2, PackedByteArray([5]), _statuses(), 4), I.Code.BACKPRESSURE, "history never discards oldest pending")
	context.equal(endpoint.status().pending_frames, 2, "bounded history")
	context.equal(endpoint.submit(1, PackedByteArray([4]), _statuses(), 4), I.Code.OK, "retained duplicate idempotent")
	context.equal(endpoint.submit(1, PackedByteArray([9]), _statuses(), 4), I.Code.CONFLICT, "retained duplicate conflict")
	options.max_input_frames = 1
	endpoint = _ready(Sink.new(), options)
	for frame: int in range(2):
		context.equal(endpoint.submit(frame, PackedByteArray([frame]), _statuses(), 2 + frame), I.Code.OK, "bounded batch submit")
		context.equal(_decoded(endpoint.drain_outbox()[0]).frame_count, 1, "oldest prefix obeys batch cap")
	context.equal(endpoint.receive(_ack_packet(1), _id(2), 4), I.Code.OK, "ACK unsent frame ignored")
	context.equal(endpoint.status().pending_frames, 2, "unsent frame cannot discard history")
	endpoint.receive(_ack_packet(0), _id(2), 5)
	endpoint.poll(200002)
	context.equal(_decoded(endpoint.drain_outbox()[0]).start_frame, 1, "next oldest after inclusive ack")
	options.max_pending_frames = 4097
	context.equal(E.new().configure(_local(), _id(2), H.Options.new(), options, sink.accept), I.Code.INVALID_ARGUMENT, "hard pending bound")
	options.max_pending_frames = 2
	options.max_buffer_bytes = 1
	context.equal(E.new().configure(_local(), _id(2), H.Options.new(), options, sink.accept), I.Code.INVALID_ARGUMENT, "retained memory budget")

	var large: I.Options = I.Options.new()
	var large_sink: Sink = Sink.new()
	endpoint = _ready(large_sink, large)
	var remote_bytes: PackedByteArray = PackedByteArray()
	for frame: int in range(128):
		context.equal(endpoint.submit(frame, PackedByteArray([frame]), _statuses(), 2 + frame), I.Code.OK, "maximum batch history")
		var sent: T.Message = _decoded(endpoint.drain_outbox()[0])
		context.equal(sent.frame_count, frame + 1, "maximum frame batch cap includes boundary")
		remote_bytes.append(frame)
	context.equal(endpoint.receive(_encode(_input(0, remote_bytes, 127)), _id(2), 130), I.Code.OK, "maximum batch retained before inclusive ACK")
	context.equal(large_sink.frames.size(), 128, "all maximum batch callbacks accounted")
	context.equal(endpoint.status().pending_frames, 0, "maximum batch ACK releases full prefix")
	context.equal(_decoded(endpoint.drain_outbox()[0]).ack_frame, 127, "maximum batch cumulative ACK")
	# max_input_frames caps what this peer sends. A peer with a larger cap must still be heard.
	var narrow: I.Options = I.Options.new()
	narrow.max_input_frames = 4
	var narrow_sink: Sink = Sink.new()
	endpoint = _ready(narrow_sink, narrow)
	context.equal(endpoint.receive(_encode(_input(0, PackedByteArray([0, 1, 2, 3, 4, 5]))), _id(2), 2), I.Code.OK, "larger remote batch accepted")
	context.equal(narrow_sink.frames.size(), 6, "every frame of a larger remote batch delivered")
	# 127 bytes is the exact two-player handshake size, which leaves room for 52 one-byte frames.
	# Either side's limit applies: a remote advertising 127 bytes caps a local 65536-byte endpoint the same way.
	for limits: Array in [[127, 65536], [65536, 127]]:
		endpoint = _ready(large_sink, large, [], 0, limits[0], limits[1])
		for frame: int in range(53):
			context.equal(endpoint.submit(frame, PackedByteArray([frame]), _statuses(), 2 + frame), I.Code.OK, "packet byte cap retains unsent suffix")
			var packets: Array[PackedByteArray] = endpoint.drain_outbox()
			context.equal(packets[0].size() <= 127, true, "every batch respects the smaller packet byte cap")
			context.equal(_decoded(packets[0]).frame_count, mini(52, frame + 1), "packet cap truncates oldest prefix")
		context.equal(endpoint.receive(_ack_packet(52), _id(2), 58), I.Code.OK, "packet-cap unsent ACK ignored")
		context.equal(endpoint.status().pending_frames, 53, "packet-cap suffix protected")
		endpoint.receive(_ack_packet(51), _id(2), 59)
		context.equal(endpoint.status().pending.keys(), [52], "inclusive transmitted prefix removed")


# Value: protects=default 128 pending boundary and ACK recovery; fails_when=cap shifts or refusal mutates/partial-samples state; why_new=capacity uses small caps; seam=none
func _pending_output_boundary(context: RefCounted) -> void:
	var default_options: I.Options = I.Options.new()
	context.equal(default_options.max_pending_frames, 128, "default pending-output boundary is 128")
	var batch_sink: Sink = Sink.new()
	var batch_endpoint: E = _ready(batch_sink)
	context.equal(batch_endpoint.can_submit_frames(0, 128), I.Code.OK, "exact-fill pending batch is admitted")
	context.equal(batch_endpoint.can_submit_frames(0, 129), I.Code.BACKPRESSURE, "over-fill pending batch is refused before change")
	var batch_rows: Array[PackedByteArray] = []
	for frame: int in range(128):
		batch_rows.append(PackedByteArray([frame + 1]))
	var over_rows: Array[PackedByteArray] = batch_rows.duplicate()
	over_rows.append(PackedByteArray([129]))
	var empty_batch: Dictionary = batch_endpoint.status()
	context.equal(batch_endpoint.submit_frames(0, over_rows, _statuses(), 2, 128), I.Code.BACKPRESSURE, "over-fill submit_frames is refused atomically")
	context.equal(batch_endpoint.status(), empty_batch, "refused over-fill batch preserves empty pending state")
	context.equal(batch_endpoint.submit_frames(0, batch_rows, _statuses(), 2, 128), I.Code.OK, "exact-fill submit_frames admits 128 rows")
	context.equal(batch_endpoint.status().pending_frames, 128, "exact-fill batch reaches the pending boundary")
	context.equal(batch_endpoint.status().last_submitted_frame, 127, "exact-fill batch advances to frame 127")
	batch_endpoint.drain_outbox()
	var sink: Sink = Sink.new()
	var endpoint: E = _ready(sink, I.Options.new(), [], 0, 65536, 65536, -1, 0, L.Options.new())
	context.equal(endpoint.receive(_encode(_input(0, PackedByteArray([7]))), _id(2), 2), I.Code.OK, "boundary fixture stages a remote frame")
	endpoint.drain_outbox()
	endpoint.drain_events()
	endpoint.drain_transitions()
	context.equal(endpoint.update_local_frame_advantage(10), I.Code.OK, "boundary fixture sets a nonzero lifecycle advantage")
	var sink_calls: int = sink.calls
	var retained: Dictionary = { }
	var expected_keys: Array[int] = []
	var expected_data: PackedByteArray = PackedByteArray()
	var last_batch: Array[PackedByteArray] = []
	for frame: int in range(128):
		var sample: PackedByteArray = PackedByteArray([frame + 1])
		retained[frame] = sample.duplicate()
		expected_keys.append(frame)
		expected_data.append(frame + 1)
		var submitted: int = endpoint.submit(frame, sample, _statuses(), 3 + frame)
		sample.fill(255)
		last_batch = endpoint.drain_outbox()
		context.equal(submitted, I.Code.OK, "default boundary accepts frame %d" % frame)
		context.equal(endpoint.status().pending_frames, frame + 1, "default boundary pending frames after frame %d" % frame)
	var boundary: Dictionary = endpoint.status()
	context.equal(boundary.pending_frames, 128, "default boundary retains exactly 128 pending frames")
	context.equal(boundary.last_submitted_frame, 127, "default boundary last submitted frame is 127")
	context.equal(boundary.last_acked_frame, -1, "default boundary starts with no acknowledged prefix")
	context.equal(boundary.pending.keys(), expected_keys, "default boundary pending keys are contiguous frames 0..127")
	context.equal(boundary.pending, retained, "default boundary retains exact owned bytes for every frame")
	var copied: Dictionary = endpoint.status()
	copied.pending[0].fill(99)
	copied.pending[127].fill(99)
	context.equal(endpoint.status().pending, retained, "status copies cannot rewrite retained boundary bytes")
	context.equal(last_batch.size(), 1, "frame 127 publishes one boundary input packet")
	if last_batch.size() == 1:
		var boundary_message: T.Message = _decoded(last_batch[0])
		context.equal(boundary_message.start_frame, 0, "boundary packet starts at frame 0")
		context.equal(boundary_message.frame_count, 128, "boundary packet carries all 128 rows")
		context.equal(boundary_message.data, expected_data, "boundary packet carries every owned row")
	context.equal(endpoint.status().local_advantages[0], -10, "boundary submits sample the lifecycle advantage")
	endpoint.drain_events()
	endpoint.drain_transitions()
	var refusal_bytes: PackedByteArray = PackedByteArray([129])
	# Change the live advantage so a refused 129th sample would be observable in status.
	context.equal(endpoint.update_local_frame_advantage(20), I.Code.OK, "boundary fixture advances lifecycle advantage before refusal")
	var refusal_before: Dictionary = endpoint.status()
	context.equal(endpoint.submit(128, refusal_bytes, _statuses(), 200), I.Code.BACKPRESSURE, "frame 128 beyond default 128 pending entries refused")
	_assert_preserved(context, endpoint, sink, refusal_before, "boundary refusal preserves status, queues and lifecycle samples", sink_calls)
	context.equal(refusal_bytes, PackedByteArray([129]), "boundary refusal leaves caller bytes intact")
	context.equal(endpoint.status().pending, retained, "boundary refusal preserves the exact retained prefix")
	var overflow_batch: Array[PackedByteArray] = [PackedByteArray([129]), PackedByteArray([130])]
	var batch_before: Dictionary = endpoint.status()
	context.equal(endpoint.submit_frames(128, overflow_batch, _statuses(), 201, 128), I.Code.BACKPRESSURE, "batch crossing pending boundary refused")
	_assert_preserved(context, endpoint, sink, batch_before, "boundary batch refusal preserves prefix and lifecycle samples", sink_calls)
	var ack_code: int = endpoint.receive(_ack_packet(0), _id(2), 202)
	context.equal(ack_code, I.Code.OK, "boundary standalone ACK frame 0 admitted")
	var after_ack: Dictionary = endpoint.status()
	var remaining: Dictionary = retained.duplicate(true)
	remaining.erase(0)
	var remaining_keys: Array[int] = []
	for frame: int in range(1, 128):
		remaining_keys.append(frame)
	context.equal(after_ack.pending_frames, 127, "boundary ACK frame 0 removes one prefix row")
	context.equal(after_ack.pending.keys(), remaining_keys, "boundary ACK frame 0 preserves frames 1..127")
	context.equal(after_ack.pending, remaining, "boundary ACK frame 0 preserves remaining owned bytes")
	context.equal(after_ack.last_acked_frame, 0, "boundary ACK frame 0 advances acknowledged floor")
	context.equal(after_ack.last_acked_input, PackedByteArray([1]), "boundary ACK frame 0 stores released row")
	context.equal(after_ack.last_submitted_frame, 127, "boundary ACK frame 0 preserves submitted frontier")
	context.equal(endpoint.drain_outbox(), [], "boundary standalone ACK emits no packet")
	endpoint.drain_events()
	endpoint.drain_transitions()
	var over_batch: Array[PackedByteArray] = [refusal_bytes, PackedByteArray([130])]
	var over_before: Dictionary = endpoint.status()
	context.equal(endpoint.submit_frames(128, over_batch, _statuses(), 203, 128), I.Code.BACKPRESSURE, "batch exceeding one freed boundary slot refused")
	_assert_preserved(context, endpoint, sink, over_before, "partial batch refusal preserves prefix and lifecycle samples", sink_calls)
	context.equal(endpoint.status().pending, remaining, "partial batch refusal keeps no frame 128 sample")
	context.equal(refusal_bytes, PackedByteArray([129]), "partial batch refusal leaves refused frame bytes intact")
	var recovered_code: int = endpoint.submit(128, refusal_bytes, _statuses(), 204)
	context.equal(recovered_code, I.Code.OK, "previously refused frame 128 accepted after boundary ACK")
	refusal_bytes.fill(255)
	var recovered: Dictionary = endpoint.status()
	var recovered_pending: Dictionary = remaining.duplicate(true)
	recovered_pending[128] = PackedByteArray([129])
	var recovered_keys: Array[int] = []
	for frame: int in range(1, 129):
		recovered_keys.append(frame)
	context.equal(recovered.pending_frames, 128, "ACK and retry restore the full 128-entry pending boundary")
	context.equal(recovered.last_submitted_frame, 128, "retry advances submitted frontier to frame 128")
	context.equal(recovered.pending.keys(), recovered_keys, "retry keeps frames 1..128 contiguous")
	context.equal(recovered.pending, recovered_pending, "retry retains the exact previously refused frame bytes")
	context.equal(recovered.last_acked_frame, 0, "retry preserves acknowledged prefix floor")
	context.equal(recovered.local_advantages[8], -20, "retry samples the frame 128 lifecycle advantage")
	context.equal(recovered.local_advantage_sum, -310, "retry updates the lifecycle sample sum once")
	var recovered_packets: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(recovered_packets.size(), 1, "retry publishes one refilled boundary packet")
	if recovered_packets.size() == 1:
		var recovered_message: T.Message = _decoded(recovered_packets[0])
		var expected_recovered: PackedByteArray = expected_data.slice(1)
		expected_recovered.append(129)
		context.equal(recovered_message.start_frame, 1, "refilled packet starts at the remaining prefix")
		context.equal(recovered_message.frame_count, 128, "refilled packet carries frames 1..128")
		context.equal(recovered_message.data, expected_recovered, "refilled packet carries the refused frame at its tail")
	endpoint.drain_events()
	endpoint.drain_transitions()
	context.equal(endpoint.receive(_ack_packet(128), _id(2), 205), I.Code.OK, "boundary ACK frame 128 admitted after recovery")
	context.equal(endpoint.status().pending_frames, 0, "inclusive frame 128 ACK releases the full refilled boundary")
	context.equal(endpoint.status().pending.keys(), [], "inclusive frame 128 ACK empties pending output")
	context.equal(endpoint.status().last_acked_frame, 128, "inclusive frame 128 ACK advances floor")
	context.equal(endpoint.status().last_acked_input, PackedByteArray([129]), "inclusive frame 128 ACK stores recovered row")
	context.state(0, JSON.stringify(endpoint.status()).to_utf8_buffer())


func _ownership(context: RefCounted) -> void:
	var roster: Array[PackedByteArray] = [_id(1), _id(2), _id(1), _id(2)]
	var sink: Sink = Sink.new()
	var endpoint: E = _ready(sink, null, roster)
	context.equal(endpoint.status().local_players, PackedByteArray([0, 2]), "sorted exact local slots")
	context.equal(endpoint.status().remote_players, PackedByteArray([1, 3]), "sorted exact remote slots")
	var sample: PackedByteArray = PackedByteArray([3, 4])
	var statuses: Array[T.Status] = _statuses(4, 8)
	context.equal(endpoint.submit(0, sample, statuses, 2), I.Code.OK, "multi-local input")
	sample.fill(99)
	statuses[0].last_frame = 99
	var sent: T.Message = _decoded(endpoint.drain_outbox()[0], 4)
	context.equal(sent.players, PackedByteArray([0, 2]), "canonical player ordering")
	context.equal(sent.data, PackedByteArray([3, 4]), "local bytes owned")
	context.equal(sent.statuses[0].last_frame, 8, "submitted statuses owned")
	context.equal(endpoint.status().peer_statuses[0].last_frame, -1, "outgoing statuses never fabricate peer observations")
	var remote: T.Message = _input(0, PackedByteArray([7, 8, 9, 10]), -1, PackedByteArray([1, 3]), 4)
	context.equal(endpoint.receive(_encode(remote, 4), _id(2), 3), I.Code.OK, "multi-remote batch retained")
	context.equal(sink.frames, { 0: PackedByteArray([7, 8]), 1: PackedByteArray([9, 10]) }, "remote packed slot bytes")
	var status: Dictionary = endpoint.status()
	status.pending[0].fill(99)
	status.received[1].fill(99)
	status.peer_statuses[0].last_frame = 99
	status.connect_statuses[0].last_frame = 99
	context.equal(endpoint.status().pending[0], PackedByteArray([3, 4]), "status pending owned")
	context.equal(endpoint.status().received[1], PackedByteArray([9, 10]), "sink and status cannot mutate retained bytes")
	context.equal(endpoint.status().peer_statuses[0].last_frame, -1, "status peer gossip owned")
	context.equal(endpoint.status().connect_statuses[0].last_frame, 8, "outgoing gossip cache owned")
	var delayed: Sink = Sink.new()
	endpoint = _ready(delayed, null, [], 2)
	context.equal(endpoint.receive(_encode(_input(2, PackedByteArray([7]))), _id(2), 2), I.Code.OK, "agreed initial delay allowed")
	context.equal(endpoint.status().last_received_frame, 2, "initial delay retained")
	context.equal(endpoint.submit(2, PackedByteArray([8]), _statuses(), 3), I.Code.OK, "local agreed initial delay allowed")
	context.equal(endpoint.submit(4, PackedByteArray([8]), _statuses(), 4), I.Code.INVALID_FRAME, "later gap rejected")
	context.state(0, JSON.stringify(endpoint.status()).to_utf8_buffer())


# Value: protects=idle status capacity and clocks; fails_when=ACK traffic postpones carrier or refusal commits it; why_new=pending retry never sends ACKed input; seam=none
func _status_nudge(context: RefCounted) -> void:
	# First-carrier clocks include the largest accepted integer, before any nudge timestamp exists.
	for now_us: int in [200010, 9223372036854775806, 9223372036854775807]:
		var boundary_options: I.Options = I.Options.new()
		boundary_options.max_outbox = 1
		var boundary_sink: Sink = Sink.new()
		var boundary_endpoint: E = _ready(boundary_sink, boundary_options)
		var boundary_statuses: Array[T.Status] = _statuses()
		boundary_endpoint.submit(0, PackedByteArray([7]), boundary_statuses, 9)
		boundary_endpoint.drain_outbox()
		boundary_endpoint.receive(_ack_packet(0), _id(2), 10)
		boundary_endpoint.drain_transitions()
		boundary_statuses[1].last_frame = 0
		boundary_endpoint.receive(_encode(_input(0, PackedByteArray([3]))), _id(2), 11)
		var boundary_before: Dictionary = boundary_endpoint.status()
		context.equal(boundary_endpoint.poll(now_us, null, boundary_statuses, true), I.Code.BACKPRESSURE, "wide-clock carrier respects queued ACK")
		context.equal(boundary_endpoint.status(), boundary_before, "wide-clock refusal preserves state and sentinel")
		context.equal(boundary_endpoint.drain_outbox().size(), 1, "wide-clock refusal preserves owned ACK")
		context.equal(boundary_endpoint.poll(now_us, null, boundary_statuses, true), I.Code.OK, "first carrier accepts wide clock")
		var boundary_packets: Array[PackedByteArray] = boundary_endpoint.drain_outbox()
		context.equal(boundary_packets.size(), 1, "first carrier publishes at wide clock")
		if boundary_packets.size() == 1:
			var boundary_message: T.Message = _decoded(boundary_packets[0])
			context.equal(boundary_message.data, PackedByteArray([7]), "wide-clock carrier preserves original sample")
			context.equal(boundary_message.statuses[1].last_frame, 0, "wide-clock carrier publishes fresh receipt")
		context.equal(boundary_endpoint.status().last_nudge_us, now_us, "wide-clock carrier commits nudge timestamp")
		context.equal(boundary_endpoint.poll(now_us, null, boundary_statuses, true), I.Code.OK, "same-clock repeated carrier poll accepted")
		context.equal(boundary_endpoint.drain_outbox().size(), 0, "same clock cannot publish a second carrier")
	var options: I.Options = I.Options.new()
	options.max_pending_frames = 1
	options.max_received_frames = 1
	options.max_outbox = 1
	options.max_buffer_bytes = 3
	var sink: Sink = Sink.new()
	var endpoint: E = _ready(sink, options)
	var statuses: Array[T.Status] = _statuses()
	var sample: PackedByteArray = PackedByteArray([7])
	context.equal(endpoint.submit(0, sample, statuses, 9), I.Code.OK, "minimum retained geometry includes acknowledged frame")
	sample[0] = 99
	endpoint.drain_outbox()
	context.equal(endpoint.receive(_ack_packet(0), _id(2), 10), I.Code.OK, "ACK frees ordinary pending queue")
	context.equal(endpoint.status().pending_frames, 0, "nudge requires no pending output")
	context.equal(endpoint.receive(_ack_packet(0), _id(2), 100000), I.Code.OK, "standalone ACK churn")
	context.equal(endpoint.poll(200009, null, statuses, true), I.Code.OK, "last input send equality excluded")
	context.equal(endpoint.drain_outbox().size(), 0, "strict nudge boundary")
	context.equal(endpoint.receive(_encode(_input(0, PackedByteArray([3]))), _id(2), 200009), I.Code.OK, "incoming input fills outbox with ACK")
	var before: Dictionary = endpoint.status()
	statuses[1].last_frame = 0
	context.equal(endpoint.poll(200010, null, statuses, true), I.Code.BACKPRESSURE, "carrier respects full outbox")
	context.equal(endpoint.status(), before, "failed carrier preserves bytes statuses and clocks")
	context.equal(endpoint.drain_outbox().size(), 1, "caller owns queued ACK")
	context.equal(endpoint.poll(200010, null, statuses, true), I.Code.OK, "same clock retry after pressure")
	var packets: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "one carrier at minimum capacity")
	if packets.size() != 1:
		return
	var message: T.Message = _decoded(packets[0])
	context.equal(message.data, PackedByteArray([7]), "carrier retains immutable submitted bytes")
	context.equal(message.start_frame, 0, "carrier repeats ACKed frame")
	context.equal(message.frame_count, 1, "carrier has bounded single frame")
	context.equal(message.ack_frame, 0, "carrier includes actual remote ACK floor")
	context.equal(message.statuses[1].last_frame, 0, "carrier refreshes receipt gossip")
	context.equal(endpoint.poll(200011, null, statuses, null), I.Code.INVALID_ARGUMENT, "nudge policy rejects hostile caller")
	context.equal(endpoint.submit(1, PackedByteArray([8]), statuses, 200012), I.Code.OK, "new traffic takes over carrier")
	endpoint.drain_outbox()
	context.equal(endpoint.receive(_ack_packet(1), _id(2), 200013), I.Code.OK, "new traffic fully acknowledged")
	context.equal(endpoint.poll(400012, null, statuses, true), I.Code.OK, "new input resets last input clock")
	context.equal(endpoint.drain_outbox().size(), 0, "input send equality suppresses carrier")
	context.equal(endpoint.poll(400013, null, statuses), I.Code.OK, "default standalone policy remains idle")
	context.equal(endpoint.drain_outbox().size(), 0, "policy disabled does not publish carrier")
	context.equal(endpoint.poll(400013, null, statuses, true), I.Code.OK, "explicit policy resumes gossip")
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "repeat nudge survives ACK drainage")
	if packets.size() == 1:
		context.equal(_decoded(packets[0]).data, PackedByteArray([8]), "latest ACKed bytes replace prior carrier")


# Value: protects=drained minimum transition capacity permits gossip; fails_when=idle retry and carrier need two slots; why_new=carrier test uses default traces; seam=none
func _status_nudge_transitions(context: RefCounted) -> void:
	var options: I.Options = I.Options.new()
	options.max_transitions = 1
	options.max_outbox = 1
	var endpoint: E = _ready(Sink.new(), options)
	var statuses: Array[T.Status] = _statuses()
	context.equal(endpoint.status().state, "running", "minimum transition capacity accepted")
	context.equal(endpoint.submit(0, PackedByteArray([7]), statuses, 9), I.Code.OK, "submit original carrier")
	endpoint.drain_outbox()
	endpoint.drain_transitions()
	context.equal(endpoint.receive(_ack_packet(0), _id(2), 10), I.Code.OK, "acknowledge original carrier")
	endpoint.drain_transitions()
	statuses[1].last_frame = 0
	context.equal(endpoint.poll(200010, null, statuses, true), I.Code.OK, "simultaneous idle retry and nudge fit minimum trace capacity")
	var packets: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "drained endpoint publishes a carrier")
	if packets.size() == 1:
		context.equal(_decoded(packets[0]).data, PackedByteArray([7]), "original acknowledged bytes survive collision")
		context.equal(_decoded(packets[0]).statuses[1].last_frame, 0, "carrier publishes current gossip")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "status_nudge", "disposition": "sent", "last_received_frame": -1, "last_acked_frame": 0, "pending_frames": 0 }],
		"one complete nudge transition",
	)
	context.equal(endpoint.status().last_input_progress_us, 200010, "idle retry clock still advances")
	context.equal(endpoint.status().last_nudge_us, 200010, "nudge clock commits")
	context.equal(endpoint.status().last_input_send_us, 9, "nudge preserves ordinary input send clock")
	context.equal(endpoint.poll(400010, null, statuses, true), I.Code.OK, "strict timer equality with minimum traces")
	context.equal(endpoint.drain_outbox().size(), 0, "no carrier at equality")
	context.equal(endpoint.drain_transitions().size(), 0, "no trace at equality")
	context.equal(endpoint.receive(_ack_packet(0), _id(2), 400010), I.Code.OK, "queue one unrelated transition")
	var before: Dictionary = endpoint.status()
	statuses[1].last_frame = 1
	context.equal(endpoint.poll(400011, null, statuses, true), I.Code.BACKPRESSURE, "undrained transition still bounds publication")
	context.equal(endpoint.status(), before, "trace pressure preserves gossip and all clocks")
	context.equal(endpoint.drain_outbox().size(), 0, "trace pressure publishes no carrier")
	context.equal(endpoint.drain_transitions().size(), 1, "caller drains existing ACK trace")
	context.equal(endpoint.poll(400011, null, statuses, true), I.Code.OK, "same-clock retry recovers after trace drain")
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "repeated simultaneous deadlines continue gossip")
	if packets.size() == 1:
		context.equal(_decoded(packets[0]).statuses[1].last_frame, 1, "recovered carrier publishes advanced gossip")
	context.equal(endpoint.drain_transitions().size(), 1, "repeated nudge remains one transition")
	context.equal(endpoint.poll(600012, null, statuses), I.Code.OK, "ordinary idle retry remains available")
	context.equal(endpoint.drain_outbox().size(), 0, "disabled nudge sends no input")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "retry", "disposition": "empty", "last_received_frame": -1, "last_acked_frame": 0, "pending_frames": 0 }],
		"ordinary idle retry observation is unchanged",
	)
	context.equal(endpoint.submit(1, PackedByteArray([8]), statuses, 600013), I.Code.OK, "pending traffic replaces nudge")
	endpoint.drain_outbox()
	endpoint.drain_transitions()
	context.equal(endpoint.poll(800013, null, statuses, true), I.Code.OK, "pending retry remains available with nudge policy")
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "ordinary pending retry publishes one packet")
	if packets.size() == 1:
		context.equal(_decoded(packets[0]).start_frame, 1, "pending retry uses unacknowledged input")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "retry", "disposition": "sent", "last_received_frame": -1, "last_acked_frame": 0, "pending_frames": 1 }],
		"ordinary pending retry observation is unchanged",
	)
	context.state(0, JSON.stringify(endpoint.status()).to_utf8_buffer())


# Value: protects=input batch wire shape and ownership; fails_when=a row is not three bytes or a wrong roster reaches the sink; why_new=recovery cases skip geometry; seam=none
func _input_batch_shape(context: RefCounted) -> void:
	# Slots 1 through 3 share remote identity 2, so one endpoint owns all three.
	var roster: Array[PackedByteArray] = [_id(1), _id(2), _id(2), _id(2)]
	var sink: Sink = Sink.new()
	var endpoint: E = _ready(sink, null, roster)
	var valid: T.Message = _input(0, PackedByteArray([10, 11, 12, 13, 14, 15]), -1, PackedByteArray([1, 2, 3]), 4)
	valid.statuses[1].last_frame = 7
	valid.statuses[2].last_frame = 2147483647
	valid.statuses[3].last_frame = 0
	var canonical: PackedByteArray = _encode(valid, 4)
	var status_region: PackedByteArray = PackedByteArray([0, 255, 255, 255, 255, 0, 0, 0, 7, 0, 0, 0, 0, 0, 0, 255, 255, 255, 127, 0, 0, 0, 0, 0, 0, 0, 0, 0])
	context.equal(canonical.size(), INPUT_BATCH_BYTES, "canonical two-frame packet size")
	context.equal(canonical.decode_u32(INPUT_BODY_LENGTH_OFFSET), 53, "canonical body length offset")
	context.equal(canonical.decode_u32(INPUT_START_FRAME_OFFSET), 0, "canonical start frame offset")
	context.equal(canonical.decode_u32(INPUT_ACK_FRAME_OFFSET), 4294967295, "canonical null ack offset")
	context.equal(canonical.decode_u16(INPUT_FRAME_COUNT_OFFSET), 2, "canonical frame count offset")
	context.equal(canonical[INPUT_PLAYERS_COUNT_OFFSET], 3, "canonical players count offset")
	context.equal(canonical.slice(INPUT_PLAYERS_OFFSET, INPUT_STATUSES_COUNT_OFFSET), PackedByteArray([1, 2, 3]), "canonical players offset")
	context.equal(canonical[INPUT_STATUSES_COUNT_OFFSET], 4, "canonical statuses count offset")
	context.equal(canonical.slice(INPUT_STATUSES_OFFSET, INPUT_BYTE_COUNT_OFFSET), status_region, "canonical status region bytes")
	context.equal(canonical.decode_u32(INPUT_BYTE_COUNT_OFFSET), 6, "canonical byte count offset")
	context.equal(canonical.slice(INPUT_DATA_OFFSET, INPUT_BATCH_BYTES), PackedByteArray([10, 11, 12, 13, 14, 15]), "canonical data offset")
	var canonical_result: T.Result = Codec.decode(canonical, _limits(4))
	context.equal(canonical_result.code, T.Code.OK, "canonical packet decodes")
	var decoded: T.Message = _decoded(canonical, 4) if canonical_result.code == T.Code.OK else T.Message.new()
	context.equal(decoded.statuses.size(), 4, "canonical decoded status count")
	var expected_last_frames: Array[int] = [-1, 7, 2147483647, 0]
	if decoded.statuses.size() == 4:
		for slot: int in range(4):
			context.equal(decoded.statuses[slot].last_frame, expected_last_frames[slot], "canonical decoded status %d last_frame" % slot)
			context.equal(decoded.statuses[slot].disconnected, false, "canonical decoded status %d disconnected" % slot)
			context.equal(decoded.statuses[slot].epoch, 0, "canonical decoded status %d epoch" % slot)

	var mutable: PackedByteArray = canonical.duplicate()
	context.equal(endpoint.receive(mutable, _id(2), 2), I.Code.OK, "two-frame three-slot batch accepted")
	context.equal(endpoint.status().last_received_frame, 1, "batch frontier is its last frame")
	context.equal(sink.frames, { 0: PackedByteArray([10, 11, 12]), 1: PackedByteArray([13, 14, 15]) }, "batch sink rows are exact three-byte slices")
	context.equal(endpoint.drain_events(), [{ "kind": "inputs_received", "start_frame": 0, "frame_count": 2 }], "batch emits one cumulative input event")
	var replies: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(replies.size(), 1, "batch publishes one cumulative ACK")
	if replies.size() == 1:
		context.equal(_decoded(replies[0], 4).ack_frame, 1, "batch ACK covers both frames")
	var transitions: Array[Dictionary] = endpoint.drain_transitions()
	context.equal(transitions.size(), 1, "batch records one transition")
	if transitions.size() == 1:
		context.equal(transitions[0].disposition, "progress", "batch transition advances")
	var retained: Dictionary = sink.frames.duplicate(true)
	var retained_received: Dictionary = endpoint.status().received.duplicate(true)
	mutable.fill(0)
	context.equal(sink.frames, retained, "caller packet mutation cannot rewrite retained rows")
	context.equal(endpoint.status().received, retained_received, "caller packet mutation cannot rewrite retained history")

	context.equal(endpoint.receive(canonical, _id(2), 3), I.Code.OK, "duplicate batch accepted")
	context.equal(sink.frames, retained, "duplicate batch never reapplies rows")
	var duplicates: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(duplicates.size(), 1, "duplicate refreshes one cumulative ACK")
	if duplicates.size() == 1:
		context.equal(_decoded(duplicates[0], 4).ack_frame, 1, "duplicate ACK stays cumulative")
	context.equal(endpoint.drain_events(), [], "duplicate batch emits no event")
	var duplicate_transitions: Array[Dictionary] = endpoint.drain_transitions()
	context.equal(duplicate_transitions.size(), 1, "duplicate records one transition")
	if duplicate_transitions.size() == 1:
		context.equal(duplicate_transitions[0].disposition, "duplicate", "duplicate disposition")

	context.equal(endpoint.submit(0, PackedByteArray([42]), _statuses(4), 5), I.Code.OK, "conflict fixture submits local frame")
	endpoint.drain_outbox()
	endpoint.drain_events()
	endpoint.drain_transitions()
	context.equal(endpoint.status().pending_frames, 1, "conflict fixture retains one local frame")
	context.equal(endpoint.status().last_acked_frame, -1, "conflict fixture has no acknowledged local frame")
	var conflicting: T.Message = _input(0, PackedByteArray([10, 11, 12, 13, 14, 99]), 0, PackedByteArray([1, 2, 3]), 4)
	context.equal(endpoint.receive(_encode(conflicting, 4), _id(2), 6), I.Code.CONFLICT, "conflicting duplicate batch rejected")
	context.equal(sink.frames, retained, "conflicting batch never rewrites retained rows")
	context.equal(endpoint.status().pending_frames, 1, "conflicting batch preserves pending local frame")
	context.equal(endpoint.status().last_acked_frame, -1, "conflicting batch never consumes piggyback ACK")
	context.equal(endpoint.drain_outbox().size(), 0, "conflicting batch emits no ACK")

	var five_bytes: T.Message = _input(0, PackedByteArray([1, 2, 3, 4, 5]), -1, PackedByteArray([1, 2, 3]), 4)
	var five_result: T.Result = Codec.encode(five_bytes, _limits(4))
	context.equal(five_result.code, T.Code.INVALID_MESSAGE, "five-byte row shape cannot be written")
	context.equal(five_result.bytes.is_empty(), true, "rejected five-byte shape writes no packet")
	var truncated: T.Message = _input(0, PackedByteArray([1, 2, 3, 4, 5, 6]), -1, PackedByteArray([1, 2, 3]), 4)
	truncated.data = truncated.data.slice(0, 5)
	context.equal(Codec.encode(truncated, _limits(4)).code, T.Code.INVALID_MESSAGE, "truncated row data rejected")
	var forced_one: T.Message = _input(0, PackedByteArray([1, 2, 3, 4, 5, 6]), -1, PackedByteArray([1, 2, 3]), 4)
	forced_one.frame_count = 1
	var six_bytes: PackedByteArray = PackedByteArray([1, 2, 3, 4, 5, 6])
	context.equal(_encode_code(forced_one), T.Code.INVALID_MESSAGE, "frame count cannot hide a second row")
	context.equal(_encode_code(_input(-1, PackedByteArray([1, 2, 3]), -1, PackedByteArray([1, 2, 3]), 4)), T.Code.INVALID_MESSAGE, "negative start frame rejected")
	context.equal(_encode_code(_input(2147483647, six_bytes, -1, PackedByteArray([1, 2, 3]), 4)), T.Code.INVALID_MESSAGE, "start frame overflow rejected")
	context.equal(_encode_code(_input(0, six_bytes, -1, PackedByteArray([2, 1, 3]), 4)), T.Code.INVALID_MESSAGE, "unsorted players rejected")
	context.equal(_encode_code(_input(0, six_bytes, -1, PackedByteArray([1, 1, 3]), 4)), T.Code.INVALID_MESSAGE, "duplicate players rejected")
	context.equal(_encode_code(_input(0, six_bytes, -1, PackedByteArray([1, 2, 4]), 4)), T.Code.INVALID_MESSAGE, "out-of-range player rejected")

	var zero_frames: PackedByteArray = canonical.slice(0, INPUT_DATA_OFFSET)
	zero_frames.encode_u16(INPUT_FRAME_COUNT_OFFSET, 0)
	zero_frames.encode_u32(INPUT_BYTE_COUNT_OFFSET, 0)
	zero_frames.encode_u32(INPUT_BODY_LENGTH_OFFSET, INPUT_DATA_OFFSET - INPUT_START_FRAME_OFFSET)
	context.equal(zero_frames.size(), INPUT_DATA_OFFSET, "zero-frame packet keeps structural length")
	context.equal(Codec.decode(zero_frames, _limits(4)).code, T.Code.INVALID_PACKET, "zero frame count rejected")
	var three_frames: PackedByteArray = canonical.duplicate()
	three_frames.encode_u16(INPUT_FRAME_COUNT_OFFSET, 3)
	context.equal(Codec.decode(three_frames, _limits(4)).code, T.Code.INVALID_PACKET, "frame count beyond row data rejected")
	var zero_players: PackedByteArray = canonical.slice(0, INPUT_PLAYERS_OFFSET)
	zero_players[INPUT_PLAYERS_COUNT_OFFSET] = 0
	zero_players.encode_u32(INPUT_BODY_LENGTH_OFFSET, 44)
	zero_players.append_array(canonical.slice(INPUT_STATUSES_COUNT_OFFSET, INPUT_DATA_OFFSET))
	zero_players.encode_u32(INPUT_ZERO_PLAYER_BYTE_COUNT_OFFSET, 0)
	context.equal(zero_players.size(), 88, "zero-player packet keeps structural length")
	context.equal(Codec.decode(zero_players, _limits(4)).code, T.Code.INVALID_PACKET, "zero players rejected")
	var three_statuses: PackedByteArray = canonical.duplicate()
	three_statuses[INPUT_STATUSES_COUNT_OFFSET] = 3
	context.equal(Codec.decode(three_statuses, _limits(4)).code, T.Code.INVALID_PACKET, "statuses must name every roster slot")
	var short_bytes: PackedByteArray = canonical.duplicate()
	short_bytes.encode_u32(INPUT_BYTE_COUNT_OFFSET, 5)
	context.equal(Codec.decode(short_bytes, _limits(4)).code, T.Code.INVALID_PACKET, "byte count must match row bytes")
	var appended: PackedByteArray = canonical.duplicate()
	appended.append(0)
	appended.encode_u32(INPUT_BODY_LENGTH_OFFSET, 54)
	context.equal(Codec.decode(appended, _limits(4)).code, T.Code.INVALID_PACKET, "trailing packet byte rejected")
	var truncated_packet: PackedByteArray = canonical.slice(0, INPUT_BATCH_BYTES - 1)
	truncated_packet.encode_u32(INPUT_BODY_LENGTH_OFFSET, 52)
	context.equal(Codec.decode(truncated_packet, _limits(4)).code, T.Code.INVALID_PACKET, "truncated packet data rejected")
	var malformed_ack: PackedByteArray = canonical.duplicate()
	malformed_ack.encode_u32(INPUT_ACK_FRAME_OFFSET, 0xFFFFFFFE)
	context.equal(Codec.decode(malformed_ack, _limits(4)).code, T.Code.INVALID_PACKET, "malformed ack rejected")
	var malformed_status_flag: PackedByteArray = canonical.duplicate()
	malformed_status_flag[INPUT_STATUSES_OFFSET] = 2
	context.equal(Codec.decode(malformed_status_flag, _limits(4)).code, T.Code.INVALID_PACKET, "malformed status flag rejected")
	var malformed_status_frame: PackedByteArray = canonical.duplicate()
	malformed_status_frame.encode_u32(INPUT_FIRST_STATUS_LAST_FRAME_OFFSET, 0xFFFFFFFE)
	context.equal(Codec.decode(malformed_status_frame, _limits(4)).code, T.Code.INVALID_PACKET, "malformed status frame rejected")
	context.equal(Codec.decode(canonical, _limits(4, 1)).code, T.Code.INVALID_PACKET, "configured frame cap rejects two-frame packet")
	context.equal(Codec.decode(canonical, _limits(2)).code, T.Code.INVALID_PACKET, "smaller player count rejects three named players")

	var reject_sink: Sink = Sink.new()
	var reject_endpoint: E = _ready(reject_sink, null, roster)
	reject_endpoint.drain_outbox()
	var wrong_roster: T.Message = _input(0, PackedByteArray([1, 2, 3, 4, 5, 6]), -1, PackedByteArray([0, 1, 2]), 4)
	context.equal(reject_endpoint.receive(_encode(wrong_roster, 4), _id(2), 2), I.Code.INVALID_PACKET, "wrong roster rejected")
	context.equal(reject_sink.frames, { }, "wrong roster never reaches the sink")
	context.equal(reject_endpoint.drain_outbox().size(), 0, "wrong roster emits no ACK")
	var missing_slot: T.Message = _input(0, PackedByteArray([1, 2, 3, 4]), -1, PackedByteArray([1, 2]), 4)
	context.equal(reject_endpoint.receive(_encode(missing_slot, 4), _id(2), 3), I.Code.INVALID_PACKET, "missing remote slot rejected")
	context.equal(reject_sink.frames, { }, "missing remote slot never reaches the sink")
	context.equal(reject_endpoint.drain_outbox().size(), 0, "missing remote slot emits no ACK")
	context.state(0, JSON.stringify(reject_endpoint.status()).to_utf8_buffer())


# Value: protects=input packet and ACK admission gates; fails_when=invalid packets consume ACKs or unsent ACKs drain input; why_new=input_batch_shape covers bytes; seam=none
func _input_ack_admission(context: RefCounted) -> void:
	var sink: Sink = Sink.new()
	var endpoint: E = _ready(sink)
	for frame: int in range(3):
		context.equal(endpoint.submit(frame, PackedByteArray([10 + frame]), _statuses(), 2 + frame), I.Code.OK, "standalone fixture retains local frame")
		endpoint.drain_outbox()
	endpoint.drain_transitions()
	context.equal(endpoint.status().pending.keys(), [0, 1, 2], "three unacknowledged local frames")
	context.equal(endpoint.status().last_acked_frame, -1, "no local ACK floor before ACK")
	context.equal(endpoint.status().last_acked_input, PackedByteArray(), "no acknowledged input before ACK")
	context.equal(endpoint.receive(_ack_packet(-1), _id(2), 5), I.Code.OK, "NULL ACK is admitted and ignored")
	context.equal(endpoint.status().pending.keys(), [0, 1, 2], "NULL ACK preserves pending output")
	context.equal(endpoint.status().last_acked_frame, -1, "NULL ACK preserves ACK floor")
	context.equal(endpoint.status().last_acked_input, PackedByteArray(), "NULL ACK stores no acknowledged input")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "receive_ack", "disposition": "ignored", "last_received_frame": -1, "last_acked_frame": -1, "pending_frames": 3 }],
		"NULL ACK records one ignored transition",
	)
	context.equal(endpoint.drain_outbox(), [], "standalone ACK emits no reply packet")
	context.equal(endpoint.drain_events(), [], "standalone ACK emits no event")

	var malformed: T.Message = _local(2)
	malformed.kind = T.Kind.INPUT_ACK
	malformed.ack_frame = -2
	context.equal(_encode_code(malformed), T.Code.INVALID_MESSAGE, "encoder refuses invalid ACK frame")
	var before: Dictionary = endpoint.status()
	var invalid_ack: PackedByteArray = _ack_packet(0)
	invalid_ack.encode_u32(INPUT_ACK_BODY_OFFSET, 0xFFFFFFFE)
	context.equal(endpoint.receive(invalid_ack, _id(2), 6), I.Code.INVALID_PACKET, "decoder rejects invalid standalone ACK frame")
	context.equal(endpoint.status(), before, "malformed ACK leaves every field unchanged")
	context.equal(endpoint.drain_outbox(), [], "malformed ACK emits no packet")
	context.equal(endpoint.drain_events(), [], "malformed ACK emits no event")
	context.equal(endpoint.drain_transitions(), [], "malformed ACK records no transition")

	context.equal(endpoint.receive(_ack_packet(3), _id(2), 7), I.Code.OK, "future standalone ACK is ignored")
	context.equal(endpoint.status().pending.keys(), [0, 1, 2], "future standalone ACK preserves pending output")
	context.equal(endpoint.status().last_acked_frame, -1, "future standalone ACK preserves ACK floor")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "receive_ack", "disposition": "ignored", "last_received_frame": -1, "last_acked_frame": -1, "pending_frames": 3 }],
		"future ACK records ignored transition",
	)
	context.equal(endpoint.receive(_ack_packet(1), _id(2), 8), I.Code.OK, "inclusive standalone ACK is admitted")
	context.equal(endpoint.status().pending.keys(), [2], "inclusive ACK removes every frame through its frame")
	context.equal(endpoint.status().last_acked_frame, 1, "inclusive ACK advances ACK floor")
	context.equal(endpoint.status().last_acked_input, PackedByteArray([11]), "inclusive ACK retains the last released row")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "receive_ack", "disposition": "applied", "last_received_frame": -1, "last_acked_frame": 1, "pending_frames": 1 }],
		"inclusive ACK records applied transition",
	)
	context.equal(endpoint.drain_outbox(), [], "applied standalone ACK emits no packet")
	context.equal(endpoint.drain_events(), [], "applied standalone ACK emits no event")
	for ack_frame: int in [1, 0, 3]:
		var stamp: int = 9
		if ack_frame != 1:
			stamp = 10 if ack_frame == 0 else 12
		context.equal(endpoint.receive(_ack_packet(ack_frame), _id(2), stamp), I.Code.OK, "stale or future ACK after application is ignored")
		context.equal(endpoint.status().pending.keys(), [2], "stale or future ACK preserves the remaining row")
		context.equal(endpoint.status().last_acked_frame, 1, "stale or future ACK cannot move the floor")
		context.equal(endpoint.status().last_acked_input, PackedByteArray([11]), "stale or future ACK cannot replace released input")
		context.equal(
			endpoint.drain_transitions(),
			[{ "action": "receive_ack", "disposition": "ignored", "last_received_frame": -1, "last_acked_frame": 1, "pending_frames": 1 }],
			"ignored ACK transition stays ignored",
		)
	context.equal(endpoint.receive(_ack_packet(2), _id(2), 13), I.Code.OK, "inclusive final ACK is admitted")
	context.equal(endpoint.status().pending.keys(), [], "inclusive final ACK empties pending output")
	context.equal(endpoint.status().last_acked_frame, 2, "inclusive final ACK reaches the highest frame")
	context.equal(endpoint.status().last_acked_input, PackedByteArray([12]), "inclusive final ACK stores the final row")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "receive_ack", "disposition": "applied", "last_received_frame": -1, "last_acked_frame": 2, "pending_frames": 0 }],
		"final ACK records applied transition",
	)
	context.equal(endpoint.receive(_ack_packet(5), _id(2), 14), I.Code.OK, "ACK beyond pending frames is ignored")
	context.equal(endpoint.status().pending.keys(), [], "empty pending keeps no row on ACK")
	context.equal(endpoint.status().last_acked_frame, 2, "ACK with no pending output cannot move the floor")
	context.equal(endpoint.status().last_acked_input, PackedByteArray([12]), "ACK with no pending output leaves released input")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "receive_ack", "disposition": "ignored", "last_received_frame": -1, "last_acked_frame": 2, "pending_frames": 0 }],
		"no-pending ACK records ignored transition",
	)

	sink = Sink.new()
	var options: I.Options = I.Options.new()
	options.max_received_frames = 2
	endpoint = _ready(sink, options)
	for frame: int in range(3):
		context.equal(endpoint.submit(frame, PackedByteArray([10 + frame]), _statuses(), 2 + frame), I.Code.OK, "piggyback fixture retains local frame")
		endpoint.drain_outbox()
	endpoint.drain_transitions()
	context.equal(endpoint.status().pending.keys(), [0, 1, 2], "piggyback fixture starts with three pending frames")
	var first_input: T.Message = _input(0, PackedByteArray([7]), 1)
	first_input.statuses[1].last_frame = 5
	context.equal(endpoint.receive(_encode(first_input), _id(2), 5), I.Code.OK, "valid piggyback ACK admits input")
	context.equal(sink.frames, { 0: PackedByteArray([7]) }, "piggyback packet retains its input row")
	context.equal(endpoint.status().pending.keys(), [2], "piggyback ACK removes frames through its frame")
	context.equal(endpoint.status().last_acked_frame, 1, "piggyback ACK advances ACK floor")
	context.equal(endpoint.status().last_acked_input, PackedByteArray([11]), "piggyback ACK retains released row")
	context.equal(endpoint.status().last_received_frame, 0, "piggyback packet advances remote frontier")
	context.equal(endpoint.status().peer_statuses[1].last_frame, 5, "piggyback packet merges fresh peer gossip")
	context.equal(endpoint.status().peer_statuses[0].last_frame, -1, "piggyback packet never invents local gossip")
	context.equal(endpoint.drain_events(), [{ "kind": "inputs_received", "start_frame": 0, "frame_count": 1 }], "piggyback packet publishes one input summary")
	var packets: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "piggyback packet publishes one cumulative ACK")
	if packets.size() == 1:
		context.equal(_decoded(packets[0]).ack_frame, 0, "cumulative ACK advertises the retained input frontier")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "receive_input", "disposition": "progress", "last_received_frame": 0, "last_acked_frame": 1, "pending_frames": 1 }],
		"piggyback packet records one input transition",
	)

	var second_input: T.Message = _input(1, PackedByteArray([8]), 3)
	second_input.statuses[1].last_frame = 9
	context.equal(endpoint.receive(_encode(second_input), _id(2), 6), I.Code.OK, "future piggyback ACK still admits valid input")
	context.equal(sink.frames, { 0: PackedByteArray([7]), 1: PackedByteArray([8]) }, "future piggyback ACK retains the new input row")
	context.equal(endpoint.status().pending.keys(), [2], "future piggyback ACK preserves pending output")
	context.equal(endpoint.status().last_acked_frame, 1, "future piggyback ACK preserves ACK floor")
	context.equal(endpoint.status().last_acked_input, PackedByteArray([11]), "future piggyback ACK preserves released row")
	context.equal(endpoint.status().last_received_frame, 1, "second piggyback packet advances remote frontier")
	context.equal(endpoint.status().peer_statuses[1].last_frame, 9, "second piggyback packet merges fresh gossip")
	context.equal(endpoint.drain_events(), [{ "kind": "inputs_received", "start_frame": 1, "frame_count": 1 }], "second piggyback packet publishes one input summary")
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "future piggyback ACK still publishes cumulative ACK")
	if packets.size() == 1:
		context.equal(_decoded(packets[0]).ack_frame, 1, "future piggyback ACK does not change the advertised frontier")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "receive_input", "disposition": "progress", "last_received_frame": 1, "last_acked_frame": 1, "pending_frames": 1 }],
		"future piggyback packet records one input transition",
	)

	var sink_snapshot: Dictionary = sink.frames.duplicate(true)
	var calls_before: int = sink.calls
	var duplicate_input: T.Message = _input(1, PackedByteArray([8]), 1)
	duplicate_input.statuses[1].last_frame = 4
	context.equal(endpoint.receive(_encode(duplicate_input), _id(2), 7), I.Code.OK, "stale piggyback ACK admits duplicate input")
	context.equal(sink.frames, sink_snapshot, "duplicate input never reapplies retained rows")
	context.equal(sink.calls, calls_before, "duplicate input never calls the retention sink again")
	context.equal(endpoint.status().pending.keys(), [2], "stale piggyback ACK preserves pending output")
	context.equal(endpoint.status().last_acked_frame, 1, "stale piggyback ACK preserves ACK floor")
	context.equal(endpoint.status().peer_statuses[1].last_frame, 9, "stale gossip cannot rewind a peer frontier")
	context.equal(endpoint.drain_events(), [], "duplicate input publishes no input summary")
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "duplicate input still publishes cumulative ACK")
	if packets.size() == 1:
		context.equal(_decoded(packets[0]).ack_frame, 1, "duplicate input reACKs the retained frontier")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "receive_input", "disposition": "duplicate", "last_received_frame": 1, "last_acked_frame": 1, "pending_frames": 1 }],
		"duplicate input records duplicate disposition",
	)

	var third_input: T.Message = _input(2, PackedByteArray([9]), 2)
	third_input.statuses[1].last_frame = 10
	context.equal(endpoint.receive(_encode(third_input), _id(2), 8), I.Code.OK, "matching piggyback ACK admits third input")
	context.equal(sink.frames, { 0: PackedByteArray([7]), 1: PackedByteArray([8]), 2: PackedByteArray([9]) }, "third input row retained")
	context.equal(endpoint.status().pending.keys(), [], "matching piggyback ACK empties pending output")
	context.equal(endpoint.status().last_acked_frame, 2, "matching piggyback ACK reaches highest pending frame")
	context.equal(endpoint.status().last_acked_input, PackedByteArray([12]), "matching piggyback ACK stores final released row")
	context.equal(endpoint.status().last_received_frame, 2, "third input advances remote frontier")
	context.equal(endpoint.status().peer_statuses[1].last_frame, 10, "third input merges fresh gossip")
	context.equal(endpoint.status().received.has(0), false, "received history prunes the oldest row at its bound")
	context.equal(endpoint.status().received.has(2), true, "received history retains the newest row")
	context.equal(endpoint.drain_events(), [{ "kind": "inputs_received", "start_frame": 2, "frame_count": 1 }], "third input publishes one summary")
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "third input publishes cumulative ACK")
	if packets.size() == 1:
		context.equal(_decoded(packets[0]).ack_frame, 2, "third input ACK advertises its frontier")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "receive_input", "disposition": "progress", "last_received_frame": 2, "last_acked_frame": 2, "pending_frames": 0 }],
		"third input records one progress transition",
	)

	context.equal(endpoint.submit(3, PackedByteArray([13]), _statuses(), 9), I.Code.OK, "local row awaits its piggyback ACK")
	endpoint.drain_outbox()
	endpoint.drain_transitions()
	context.equal(endpoint.status().pending.keys(), [3], "pre-gap fixture has one pending local row")
	context.equal(endpoint.status().last_acked_frame, 2, "pre-gap fixture ACK floor is two")
	var conflict_calls: int = sink.calls
	var conflict_rows: Dictionary = sink.frames.duplicate(true)
	var conflict_input: T.Message = _input(2, PackedByteArray([99]), 3)
	conflict_input.statuses[1].last_frame = 20
	context.equal(endpoint.receive(_encode(conflict_input), _id(2), 10), I.Code.CONFLICT, "conflicting retained row rejects the whole packet")
	context.equal(sink.frames, conflict_rows, "conflicting packet preserves every sink row")
	context.equal(sink.calls, conflict_calls, "conflicting packet never calls the retention sink")
	context.equal(endpoint.status().pending.keys(), [3], "conflicting packet preserves pending output")
	context.equal(endpoint.status().last_acked_frame, 2, "conflicting packet preserves the ACK floor")
	context.equal(endpoint.status().last_acked_input, PackedByteArray([12]), "conflicting packet preserves released input")
	context.equal(endpoint.status().last_received_frame, 2, "conflicting packet preserves the remote frontier")
	context.equal(endpoint.status().peer_statuses[1].last_frame, 10, "conflicting packet preserves connected gossip")
	context.equal(endpoint.drain_outbox(), [], "conflicting packet emits no cumulative ACK")
	context.equal(endpoint.drain_events(), [], "conflicting packet emits no input summary")
	context.equal(endpoint.drain_transitions(), [], "conflicting packet records no transition")
	var gapped: T.Message = _input(4, PackedByteArray([14]), 3)
	gapped.statuses[1].last_frame = 11
	context.equal(endpoint.receive(_encode(gapped), _id(2), 11), I.Code.OK, "gapped packet is admitted with a gap disposition")
	context.equal(sink.frames.has(4), false, "gapped packet never calls the retention sink")
	context.equal(endpoint.status().last_received_frame, 2, "gapped packet preserves remote frontier")
	context.equal(endpoint.status().pending.keys(), [3], "gapped packet skips its piggyback ACK")
	context.equal(endpoint.status().last_acked_frame, 2, "gapped packet preserves ACK floor")
	context.equal(endpoint.status().last_acked_input, PackedByteArray([12]), "gapped packet preserves released input")
	context.equal(endpoint.status().peer_statuses[1].last_frame, 11, "gapped packet still merges peer gossip")
	context.equal(endpoint.drain_events(), [], "gapped packet publishes no input summary")
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "gapped packet reACKs its retained frontier")
	if packets.size() == 1:
		context.equal(_decoded(packets[0]).ack_frame, 2, "gapped packet advertises the retained frontier")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "receive_input", "disposition": "gap", "last_received_frame": 2, "last_acked_frame": 2, "pending_frames": 1 }],
		"gapped packet records gap disposition",
	)

	var reference: T.Message = _input(1, PackedByteArray([8, 9, 16]), 3)
	reference.statuses[1].last_frame = 12
	var calls_before_reference: int = sink.calls
	context.equal(endpoint.receive(_encode(reference), _id(2), 12), I.Code.OK, "stale packet with a missing reference is admitted")
	context.equal(sink.calls, calls_before_reference, "missing decode reference stages no input row")
	context.equal(sink.frames.has(3), false, "missing decode reference never stages a frame past the gap")
	context.equal(endpoint.status().last_received_frame, 2, "missing decode reference preserves remote frontier")
	context.equal(endpoint.status().received.has(3), false, "missing decode reference does not retain an undecoded row")
	context.equal(endpoint.status().pending.keys(), [], "missing decode reference consumes its piggyback ACK")
	context.equal(endpoint.status().last_acked_frame, 3, "missing decode reference advances ACK floor")
	context.equal(endpoint.status().last_acked_input, PackedByteArray([13]), "missing decode reference stores the released row")
	context.equal(endpoint.status().peer_statuses[1].last_frame, 12, "missing decode reference merges fresh gossip")
	context.equal(endpoint.drain_events(), [], "missing decode reference publishes no input summary")
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "missing decode reference reACKs high-water")
	if packets.size() == 1:
		context.equal(_decoded(packets[0]).ack_frame, 2, "missing decode reference advertises retained high-water")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "receive_input", "disposition": "reference", "last_received_frame": 2, "last_acked_frame": 3, "pending_frames": 0 }],
		"missing decode reference records reference disposition",
	)

	sink = Sink.new()
	options = I.Options.new()
	options.max_input_frames = 1
	options.retry_interval_us = 0
	endpoint = _ready(sink, options)
	context.equal(endpoint.submit(0, PackedByteArray([1]), _statuses(), 2), I.Code.OK, "batch-capped endpoint retains frame zero")
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "frame zero emits one packet")
	if packets.size() == 1:
		context.equal(_decoded(packets[0]).frame_count, 1, "batch cap sends only the oldest row")
	endpoint.drain_transitions()
	context.equal(endpoint.submit(1, PackedByteArray([2]), _statuses(), 3), I.Code.OK, "batch-capped endpoint retains frame one")
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "second submit resends the oldest pending prefix")
	if packets.size() == 1:
		context.equal(_decoded(packets[0]).start_frame, 0, "unsent suffix never jumps ahead of the oldest row")
	endpoint.drain_transitions()
	context.equal(endpoint.receive(_ack_packet(1), _id(2), 4), I.Code.OK, "ACK of an unsent frame is admitted and ignored")
	context.equal(endpoint.status().pending.keys(), [0, 1], "unsent ACK cannot drain queued input")
	context.equal(endpoint.status().last_acked_frame, -1, "unsent ACK cannot set the ACK floor")
	context.equal(endpoint.status().last_acked_input, PackedByteArray(), "unsent ACK stores no released row")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "receive_ack", "disposition": "ignored", "last_received_frame": -1, "last_acked_frame": -1, "pending_frames": 2 }],
		"unsent ACK records ignored transition",
	)
	context.equal(endpoint.receive(_ack_packet(0), _id(2), 4), I.Code.OK, "ACK of a sent frame is admitted")
	context.equal(endpoint.status().pending.keys(), [1], "sent ACK releases only the oldest row")
	context.equal(endpoint.status().last_acked_frame, 0, "sent ACK sets the ACK floor")
	context.equal(endpoint.status().last_acked_input, PackedByteArray([1]), "sent ACK stores frame zero")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "receive_ack", "disposition": "applied", "last_received_frame": -1, "last_acked_frame": 0, "pending_frames": 1 }],
		"sent ACK records applied transition",
	)
	context.equal(endpoint.poll(4), I.Code.OK, "retry sends the next pending prefix")
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "retry emits the unsent suffix")
	if packets.size() == 1:
		context.equal(_decoded(packets[0]).start_frame, 1, "retry advances to the unsent frame")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "retry", "disposition": "sent", "last_received_frame": -1, "last_acked_frame": 0, "pending_frames": 1 }],
		"retry records sent transition",
	)
	context.equal(endpoint.receive(_ack_packet(1), _id(2), 5), I.Code.OK, "ACK after transmission is admitted")
	context.equal(endpoint.status().pending.keys(), [], "ACK after transmission empties pending input")
	context.equal(endpoint.status().last_acked_frame, 1, "ACK after transmission updates the floor")
	context.equal(endpoint.status().last_acked_input, PackedByteArray([2]), "ACK after transmission stores frame one")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "receive_ack", "disposition": "applied", "last_received_frame": -1, "last_acked_frame": 1, "pending_frames": 0 }],
		"transmitted ACK records applied transition",
	)

	sink = Sink.new()
	options = I.Options.new()
	options.max_outbox = 1
	endpoint = _ready(sink, options)
	context.equal(endpoint.submit(0, PackedByteArray([5]), _statuses(), 2), I.Code.OK, "capacity fixture retains one local frame")
	endpoint.drain_transitions()
	var capacity_before: Dictionary = endpoint.status()
	context.equal(endpoint.receive(_encode(_input(0, PackedByteArray([6]), 0)), _id(2), 3), I.Code.BACKPRESSURE, "input ACK publication obeys outbox capacity")
	context.equal(endpoint.status(), capacity_before, "capacity refusal preserves every field")
	context.equal(sink.frames, { }, "capacity refusal never calls the retention sink")
	context.equal(sink.calls, 0, "capacity refusal never invokes the retention callback")
	context.equal(endpoint.drain_outbox().size(), 1, "capacity refusal preserves the queued local packet")
	context.equal(endpoint.drain_events(), [], "capacity refusal emits no input summary")
	context.equal(endpoint.drain_transitions(), [], "capacity refusal records no transition")

	var failing_sink: Sink = Sink.new()
	failing_sink.fail_frame = 1
	endpoint = _ready(failing_sink)
	context.equal(endpoint.submit(0, PackedByteArray([5]), _statuses(), 2), I.Code.OK, "sink-failure fixture retains one local frame")
	endpoint.drain_outbox()
	endpoint.drain_transitions()
	context.equal(endpoint.receive(_encode(_input(0, PackedByteArray([7, 8]), 0)), _id(2), 3), I.Code.INPUT_FAILED, "sink refusal terminates input admission")
	context.equal(endpoint.status().state, "terminated", "sink refusal fails closed")
	context.equal(endpoint.status().last_received_frame, 0, "sink refusal retains the accepted prefix")
	context.equal(endpoint.status().received.keys(), [0], "sink refusal stores only the accepted row")
	context.equal(endpoint.status().pending.keys(), [0], "sink refusal preserves the pending local frame")
	context.equal(endpoint.status().last_acked_frame, -1, "sink refusal never consumes the piggyback ACK")
	context.equal(endpoint.status().last_acked_input, PackedByteArray(), "sink refusal releases no local row")
	context.equal(failing_sink.frames, { 0: PackedByteArray([7]) }, "sink refusal keeps the accepted prefix row")
	context.equal(failing_sink.calls, 2, "sink refusal invokes the callback for both rows")
	context.equal(endpoint.drain_outbox(), [], "sink refusal emits no cumulative ACK")
	context.equal(endpoint.drain_events(), [{ "kind": "input_failed", "frame": 1 }], "sink refusal reports the failing frame")
	var failure_transitions: Array[Dictionary] = endpoint.drain_transitions()
	context.equal(failure_transitions.size(), 1, "sink refusal records one transition")
	if failure_transitions.size() == 1:
		context.equal(failure_transitions[0].disposition, "input_failed", "sink refusal transition names input failure")

	sink = Sink.new()
	endpoint = _ready(sink)
	var max_start: T.Message = _input(2147483647, PackedByteArray([6]), -1)
	var max_result: T.Result = Codec.encode(max_start, _limits(2))
	context.equal(max_result.code, T.Code.OK, "maximum valid start frame encodes")
	if max_result.code == T.Code.OK:
		context.equal(_decoded(max_result.bytes).start_frame, 2147483647, "maximum valid start frame decodes")
		context.equal(endpoint.receive(max_result.bytes, _id(2), 2), I.Code.OK, "maximum valid start frame is admitted as a gap")
		context.equal(sink.calls, 0, "maximum valid start frame stages no out-of-range row")
		context.equal(endpoint.status().last_received_frame, -1, "maximum valid start frame preserves the remote frontier")

	sink = Sink.new()
	endpoint = _ready(sink)
	context.equal(endpoint.submit(0, PackedByteArray([5]), _statuses(), 2), I.Code.OK, "malformed-admission fixture retains local frame")
	endpoint.drain_outbox()
	endpoint.drain_events()
	endpoint.drain_transitions()
	before = endpoint.status()
	var invalid_packets: Array[Dictionary] = []
	var bad_status: T.Message = _input(0, PackedByteArray([6]), 0)
	bad_status.statuses[1].disconnected = true
	bad_status.statuses[1].last_frame = 7
	invalid_packets.append({ "packet": _encode(bad_status), "code": I.Code.UNSUPPORTED_KIND, "label": "disconnect gossip rejected atomically" })
	bad_status = _input(0, PackedByteArray([6]), 0)
	bad_status.statuses[0].epoch = 1
	bad_status.statuses[1].last_frame = 7
	invalid_packets.append({ "packet": _encode(bad_status), "code": I.Code.UNSUPPORTED_KIND, "label": "epoch gossip rejected atomically" })
	var patched: PackedByteArray = _encode(_input(0, PackedByteArray([6]), 0))
	context.equal(patched[SINGLE_PLAYER_STATUSES_COUNT_OFFSET], 2, "two-status packet count offset")
	context.equal(patched[SINGLE_PLAYER_FIRST_STATUS_LAST_FRAME_OFFSET], 255, "two-status packet first last-frame offset")
	patched[SINGLE_PLAYER_STATUSES_COUNT_OFFSET] = 1
	invalid_packets.append({ "packet": patched, "code": I.Code.INVALID_PACKET, "label": "wrong status count rejected atomically" })
	patched = _encode(_input(0, PackedByteArray([6]), 0))
	patched.encode_u32(INPUT_START_FRAME_OFFSET, 0xFFFFFFFF)
	invalid_packets.append({ "packet": patched, "code": I.Code.INVALID_PACKET, "label": "NULL start frame rejected atomically" })
	patched = _encode(_input(0, PackedByteArray([6]), 0))
	patched.encode_u32(INPUT_START_FRAME_OFFSET, 0xFFFFFFFE)
	invalid_packets.append({ "packet": patched, "code": I.Code.INVALID_PACKET, "label": "negative start frame rejected atomically" })
	patched = _encode(_input(0, PackedByteArray([1, 2]), 0))
	patched.encode_u32(INPUT_START_FRAME_OFFSET, 2147483647)
	invalid_packets.append({ "packet": patched, "code": I.Code.INVALID_PACKET, "label": "overflowing start frame rejected atomically" })
	patched = _encode(_input(0, PackedByteArray([6]), 0))
	patched.encode_u32(SINGLE_PLAYER_FIRST_STATUS_LAST_FRAME_OFFSET, 0xFFFFFFFE)
	invalid_packets.append({ "packet": patched, "code": I.Code.INVALID_PACKET, "label": "invalid status frame rejected atomically" })
	var offset: int = 0
	for row: Dictionary in invalid_packets:
		var now_us: int = 3 + offset
		offset += 1
		context.equal(endpoint.receive(row.packet, _id(2), now_us), row.code, row.label)
		context.equal(endpoint.status(), before, row.label + " preserves every field")
		context.equal(endpoint.drain_outbox(), [], row.label + " emits no packet")
		context.equal(endpoint.drain_events(), [], row.label + " emits no event")
		context.equal(endpoint.drain_transitions(), [], row.label + " records no transition")
	context.equal(sink.frames, { }, "rejected admissions never call the retention sink")
	context.equal(endpoint.status().pending.keys(), [0], "rejected admissions preserve pending input")
	context.equal(endpoint.status().last_acked_frame, -1, "rejected admissions consume no piggyback ACK")
	context.state(0, JSON.stringify(endpoint.status()).to_utf8_buffer())


# Value: protects=raw send batch geometry, send fields and retry pacer; fails_when=cap, prefix, status or clock drift; why_new=input_ack_admission skips sending; seam=none
func _input_send_retransmission(context: RefCounted) -> void:
	# Multi-slot batch geometry: local identity 1 owns slots 0..6, remote identity 2 owns slot 7.
	var roster: Array[PackedByteArray] = []
	for slot: int in range(7):
		roster.append(_id(1))
	roster.append(_id(2))
	var sync_sink: Sink = Sink.new()
	var local_sync: T.Message = _local(1, roster)
	for boundary: Array in [[174, I.Code.INVALID_ARGUMENT], [175, I.Code.OK]]:
		var handshake_options: H.Options = H.Options.new()
		handshake_options.roundtrips = 1
		handshake_options.max_packet_bytes = boundary[0]
		context.equal(E.new().configure(local_sync, _id(2), handshake_options, I.Options.new(), sync_sink.accept), boundary[1], "8-player packet cap boundary %d" % boundary[0])
	var endpoint: E = _ready(Sink.new(), null, roster, 0, 175, 65536)
	var empty_state: Dictionary = endpoint.status()
	var statuses: Array[T.Status] = _statuses(8)
	context.equal(endpoint.submit(0, PackedByteArray([1, 2, 3, 4, 5, 6]), statuses, 5), I.Code.INVALID_ARGUMENT, "short local row rejected")
	context.equal(endpoint.status(), empty_state, "short local row preserves state")
	context.equal(endpoint.submit(0, PackedByteArray([1, 2, 3, 4, 5, 6, 7, 8]), statuses, 5), I.Code.INVALID_ARGUMENT, "wide local row rejected")
	var bad_batch: Array[PackedByteArray] = [PackedByteArray([1, 2, 3, 4, 5, 6, 7]), PackedByteArray([1, 2, 3, 4, 5, 6])]
	context.equal(endpoint.submit_frames(0, bad_batch, statuses, 6, 1), I.Code.INVALID_ARGUMENT, "wrong-width batch row rejected")
	context.equal(endpoint.status(), empty_state, "wrong-width batch row preserves state")
	context.equal(endpoint.drain_outbox().size(), 0, "wrong-width rows emit no packet")
	context.equal(endpoint.drain_events().size(), 0, "wrong-width rows emit no event")
	context.equal(endpoint.drain_transitions().size(), 0, "wrong-width rows record no transition")

	var rows8: Array[PackedByteArray] = []
	for frame: int in range(8):
		var eight_row: PackedByteArray = PackedByteArray()
		for column: int in range(7):
			eight_row.append(10 + frame * 8 + column)
		rows8.append(eight_row)
	var first_seven: PackedByteArray = PackedByteArray()
	for frame: int in range(7):
		first_seven.append_array(rows8[frame])
	var options: I.Options = I.Options.new()
	options.retry_interval_us = 200
	endpoint = _ready(Sink.new(), options, roster, 0, 175, 65536)
	context.equal(endpoint.submit_frames(0, rows8, statuses, 10, 7), I.Code.OK, "cap-minimum batch accepted")
	var packets: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "cap-minimum batch emits one packet")
	if packets.size() != 1:
		return
	var decoded: T.Result = Codec.decode(packets[0], _limits(8))
	if decoded.code != T.Code.OK:
		context.equal(decoded.code, T.Code.OK, "cap-minimum batch decodes")
		return
	var sent: T.Message = decoded.message
	var four_phase: Array[Dictionary] = endpoint.drain_transitions()
	context.equal(packets[0].size(), 172, "cap-minimum packet length")
	context.equal(sent.start_frame, 0, "cap-minimum start frame")
	context.equal(sent.frame_count, 7, "cap-minimum truncates to seven frames")
	context.equal(sent.data.size(), 49, "cap-minimum data byte count")
	context.equal(sent.data, first_seven, "cap-minimum first seven row concatenation")
	context.equal(endpoint.status().pending.keys(), [0, 1, 2, 3, 4, 5, 6, 7], "cap-minimum pending retains all queued frames")
	context.equal(endpoint.status().last_sent_frame, 6, "cap-minimum transmitted frontier")
	context.equal(endpoint.status().last_input_send_us, 10, "submit refreshes input send clock")
	var ack_unsent_code: int = endpoint.receive(_ack_packet(7), _id(2), 11)
	context.equal(ack_unsent_code, I.Code.OK, "unsent-frame ACK admitted")
	four_phase.append_array(endpoint.drain_transitions())
	context.equal(endpoint.status().pending.keys(), [0, 1, 2, 3, 4, 5, 6, 7], "unsent-frame ACK preserves pending")
	context.equal(endpoint.status().last_acked_frame, -1, "unsent-frame ACK preserves floor")
	endpoint.receive(_ack_packet(6), _id(2), 12)
	four_phase.append_array(endpoint.drain_transitions())
	context.equal(endpoint.status().pending.keys(), [7], "inclusive ACK releases transmitted prefix")
	context.equal(endpoint.status().last_acked_input, rows8[6], "inclusive ACK stores released row")
	endpoint.poll(200)
	context.equal(endpoint.drain_outbox().size(), 0, "retry equality sends no packet")
	context.equal(endpoint.drain_transitions().size(), 0, "retry equality records no transition")
	endpoint.poll(201)
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "retry emits remaining frame")
	if packets.size() != 1:
		return
	decoded = Codec.decode(packets[0], _limits(8))
	if decoded.code != T.Code.OK:
		context.equal(decoded.code, T.Code.OK, "single-frame retry decodes")
		return
	four_phase.append_array(endpoint.drain_transitions())
	context.equal(
		four_phase,
		[
			{ "action": "submit", "disposition": "sent", "last_received_frame": -1, "last_acked_frame": -1, "pending_frames": 8 },
			{ "action": "receive_ack", "disposition": "ignored", "last_received_frame": -1, "last_acked_frame": -1, "pending_frames": 8 },
			{ "action": "receive_ack", "disposition": "applied", "last_received_frame": -1, "last_acked_frame": 6, "pending_frames": 1 },
			{ "action": "retry", "disposition": "sent", "last_received_frame": -1, "last_acked_frame": 6, "pending_frames": 1 },
		],
		"four-phase submit ACK retry transitions",
	)
	context.equal(packets[0].size(), 130, "single-frame retry packet length")
	context.equal(decoded.message.start_frame, 7, "retry starts at next frame")
	context.equal(decoded.message.data, rows8[7], "retry row data")
	context.equal(endpoint.status().last_sent_frame, 7, "retry advances transmitted frontier")
	context.equal(endpoint.status().last_input_send_us, 201, "retry refreshes input send clock")
	context.equal(endpoint.receive(_ack_packet(7), _id(2), 202), I.Code.OK, "retry-transmitted ACK admitted")
	context.equal(endpoint.status().pending.keys(), [], "retry-transmitted ACK empties pending")
	context.equal(endpoint.status().last_acked_frame, 7, "retry-transmitted ACK advances floor")

	var rows10: Array[PackedByteArray] = []
	for frame: int in range(10):
		var ten_row: PackedByteArray = PackedByteArray()
		for column: int in range(7):
			ten_row.append(1 + frame * 10 + column)
		rows10.append(ten_row)
	var first_eight: PackedByteArray = PackedByteArray()
	for frame: int in range(8):
		first_eight.append_array(rows10[frame])
	endpoint = _ready(Sink.new(), I.Options.new(), roster, 0, 200, 181)
	context.equal(endpoint.submit_frames(0, rows10, _statuses(8), 10, 9), I.Code.OK, "remote-cap batch accepted")
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "remote-cap batch emits one packet")
	if packets.size() != 1:
		return
	decoded = Codec.decode(packets[0], _limits(8))
	if decoded.code != T.Code.OK:
		context.equal(decoded.code, T.Code.OK, "remote-cap batch decodes")
		return
	context.equal(packets[0].size(), 179, "remote-cap packet length")
	context.equal(decoded.message.start_frame, 0, "remote-cap start frame")
	context.equal(decoded.message.frame_count, 8, "remote-advertised cap truncates to eight frames")
	context.equal(decoded.message.data.size(), 56, "remote-cap data byte count")
	context.equal(decoded.message.data, first_eight, "remote-cap first eight row concatenation")
	context.equal(endpoint.status().pending.keys(), [0, 1, 2, 3, 4, 5, 6, 7, 8, 9], "remote-cap pending retains unsent suffix")
	context.equal(endpoint.status().last_sent_frame, 7, "remote-cap transmitted frontier")

	var rows4: Array[PackedByteArray] = []
	for frame: int in range(4):
		var four_row: PackedByteArray = PackedByteArray()
		for column: int in range(7):
			four_row.append(50 + frame * 8 + column)
		rows4.append(four_row)
	var first_two: PackedByteArray = PackedByteArray()
	var last_two: PackedByteArray = PackedByteArray()
	for frame: int in range(2):
		first_two.append_array(rows4[frame])
		last_two.append_array(rows4[2 + frame])
	options = I.Options.new()
	options.retry_interval_us = 200
	options.max_input_frames = 2
	endpoint = _ready(Sink.new(), options, roster, 0, 200, 65536)
	context.equal(endpoint.submit_frames(0, rows4, _statuses(8), 10, 3), I.Code.OK, "frame-cap batch accepted")
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "frame-cap batch emits one packet")
	if packets.size() != 1:
		return
	decoded = Codec.decode(packets[0], _limits(8))
	if decoded.code != T.Code.OK:
		context.equal(decoded.code, T.Code.OK, "frame-cap batch decodes")
		return
	context.equal(packets[0].size(), 137, "frame-cap packet length")
	context.equal(decoded.message.start_frame, 0, "frame-cap start frame")
	context.equal(decoded.message.frame_count, 2, "max_input_frames truncates to two frames")
	context.equal(decoded.message.data, first_two, "frame-cap first two row concatenation")
	context.equal(endpoint.status().pending.keys(), [0, 1, 2, 3], "frame-cap pending retains unsent suffix")
	endpoint.receive(_ack_packet(2), _id(2), 11)
	context.equal(endpoint.status().pending.keys(), [0, 1, 2, 3], "frame-cap unsent ACK preserves pending")
	context.equal(endpoint.status().last_acked_frame, -1, "frame-cap unsent ACK preserves floor")
	endpoint.receive(_ack_packet(1), _id(2), 12)
	context.equal(endpoint.status().pending.keys(), [2, 3], "frame-cap sent ACK releases prefix")
	endpoint.poll(201)
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "frame-cap retry emits suffix")
	if packets.size() != 1:
		return
	decoded = Codec.decode(packets[0], _limits(8))
	if decoded.code != T.Code.OK:
		context.equal(decoded.code, T.Code.OK, "frame-cap retry decodes")
		return
	context.equal(packets[0].size(), 137, "frame-cap retry packet length")
	context.equal(decoded.message.start_frame, 2, "frame-cap retry starts at next frame")
	context.equal(decoded.message.data, last_two, "frame-cap retry suffix concatenation")

	# Packet fields and retry idempotence on a four-slot roster with two local and two remote slots.
	var roster4: Array[PackedByteArray] = [_id(1), _id(2), _id(1), _id(2)]
	var field_sink: Sink = Sink.new()
	options = I.Options.new()
	options.retry_interval_us = 200
	endpoint = _ready(field_sink, options, roster4)
	var remote_message: T.Message = _input(0, PackedByteArray([21, 22, 23, 24, 25, 26]), -1, PackedByteArray([1, 3]), 4)
	remote_message.statuses[1].last_frame = 33
	context.equal(endpoint.receive(_encode(remote_message, 4), _id(2), 20), I.Code.OK, "field fixture remote batch admitted")
	context.equal(endpoint.status().last_received_frame, 2, "field fixture remote frontier")
	endpoint.drain_outbox()
	endpoint.drain_events()
	endpoint.drain_transitions()
	var connect_statuses: Array[T.Status] = _statuses(4)
	var connect_frames: Array[int] = [4, 5, 6, 7]
	for slot: int in range(4):
		connect_statuses[slot].last_frame = connect_frames[slot]
	var local_data: PackedByteArray = PackedByteArray([31, 32])
	context.equal(endpoint.submit(0, local_data, connect_statuses, 30), I.Code.OK, "field fixture local batch sent")
	connect_statuses[0].last_frame = 99
	local_data[0] = 99
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "field fixture first packet queued")
	if packets.size() != 1:
		return
	decoded = Codec.decode(packets[0], _limits(4))
	if decoded.code != T.Code.OK:
		context.equal(decoded.code, T.Code.OK, "field fixture first packet decodes")
		return
	sent = decoded.message
	var first_packet: PackedByteArray = packets[0].duplicate()
	context.equal(sent.ack_frame, 2, "send packet carries actual remote frontier")
	context.equal(sent.players, PackedByteArray([0, 2]), "send packet carries exact local players")
	context.equal(sent.data, PackedByteArray([31, 32]), "send packet carries owned local data")
	context.equal(_status_frames(sent.statuses), connect_frames, "send packet carries full roster statuses")
	context.equal(endpoint.status().last_input_send_us, 30, "field fixture send clock")
	var stored_frames: Array[int] = []
	for entry: Dictionary in endpoint.status().connect_statuses:
		stored_frames.append(entry.last_frame)
	context.equal(stored_frames, connect_frames, "submitted status ownership survives caller mutation")
	var sink_calls_before: int = field_sink.calls
	var sink_rows_before: Dictionary = field_sink.frames.duplicate(true)
	var received_before: Dictionary = endpoint.status().received.duplicate(true)
	endpoint.drain_transitions()
	endpoint.poll(221)
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "unchanged retry emits one packet")
	if packets.size() != 1:
		return
	context.equal(packets[0], first_packet, "unchanged retry emits identical packet bytes")
	context.equal(field_sink.calls, sink_calls_before, "retry never re-calls retention sink")
	context.equal(field_sink.frames, sink_rows_before, "retry preserves retained sink rows")
	context.equal(endpoint.status().pending.keys(), [0], "retry preserves pending output")
	context.equal(endpoint.status().received, received_before, "retry preserves received history")
	context.equal(endpoint.status().last_received_frame, 2, "retry preserves remote frontier")
	context.equal(endpoint.status().last_acked_frame, -1, "retry preserves ACK floor")
	context.equal(endpoint.drain_events().size(), 0, "retry emits no input event")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "retry", "disposition": "sent", "last_received_frame": 2, "last_acked_frame": -1, "pending_frames": 1 }],
		"retry records sent transition with receive frontier",
	)
	var updated_statuses: Array[T.Status] = _statuses(4)
	var updated_frames: Array[int] = [14, 15, 16, 17]
	for slot: int in range(4):
		updated_statuses[slot].last_frame = updated_frames[slot]
	endpoint.poll(422, null, updated_statuses)
	updated_statuses[0].last_frame = 88
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "updated-status retry emits one packet")
	if packets.size() != 1:
		return
	decoded = Codec.decode(packets[0], _limits(4))
	if decoded.code != T.Code.OK:
		context.equal(decoded.code, T.Code.OK, "updated-status retry decodes")
		return
	context.equal(packets[0] == first_packet, false, "updated status changes retry bytes")
	context.equal(decoded.message.start_frame, 0, "updated retry preserves start frame")
	context.equal(decoded.message.ack_frame, 2, "updated retry preserves remote frontier")
	context.equal(decoded.message.data, PackedByteArray([31, 32]), "updated retry preserves local data")
	context.equal(_status_frames(decoded.message.statuses), updated_frames, "updated retry carries new full roster statuses")
	context.equal(endpoint.status().pending.keys(), [0], "updated retry preserves single pending row")
	context.equal(field_sink.calls, sink_calls_before, "updated retry never duplicates input")
	context.equal(endpoint.status().received.keys(), [0, 1, 2], "updated retry preserves received history")
	context.equal(endpoint.status().last_input_send_us, 422, "updated retry refreshes send clock")

	# Retry pacer, reset rules and atomic capacity refusals.
	var pacer_sink: Sink = Sink.new()
	options = I.Options.new()
	options.retry_interval_us = 200
	options.max_received_frames = 1
	endpoint = _ready(pacer_sink, options, [], 0, 65536, 65536, -1, 7)
	context.equal(endpoint.status().last_input_progress_us, 7, "begin initializes retry pacer clock")
	context.equal(endpoint.status().last_input_send_us, -1, "no send clock before input")
	context.equal(endpoint.receive(_encode(_input(0, PackedByteArray([1]))), _id(2), 10), I.Code.OK, "new frame admitted")
	context.equal(endpoint.status().last_input_progress_us, 10, "new staged frame resets pacer")
	endpoint.drain_outbox()
	endpoint.drain_transitions()
	endpoint.poll(210)
	context.equal(endpoint.drain_outbox().size(), 0, "pacer equality emits no packet")
	context.equal(endpoint.drain_transitions().size(), 0, "pacer equality records no transition")
	context.equal(endpoint.status().last_input_progress_us, 10, "pacer equality preserves progress")
	endpoint.poll(211)
	context.equal(endpoint.drain_outbox().size(), 0, "idle retry emits no packet")
	context.equal(endpoint.status().last_input_progress_us, 211, "idle retry advances progress clock")
	context.equal(endpoint.status().last_input_send_us, -1, "idle retry leaves send clock unchanged")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "retry", "disposition": "empty", "last_received_frame": 0, "last_acked_frame": -1, "pending_frames": 0 }],
		"idle retry records empty transition",
	)
	endpoint.receive(_encode(_input(0, PackedByteArray([1]))), _id(2), 230)
	context.equal(endpoint.status().last_input_progress_us, 211, "decodable duplicate preserves progress clock")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "receive_input", "disposition": "duplicate", "last_received_frame": 0, "last_acked_frame": -1, "pending_frames": 0 }],
		"decodable duplicate records duplicate disposition",
	)
	endpoint.drain_outbox()
	context.equal(endpoint.receive(_encode(_input(1, PackedByteArray([2]))), _id(2), 250), I.Code.OK, "new second frame admitted")
	context.equal(endpoint.status().last_input_progress_us, 250, "new staged second frame resets pacer")
	context.equal(endpoint.status().received.keys(), [1], "received history prunes old reference")
	endpoint.drain_outbox()
	endpoint.drain_transitions()
	context.equal(endpoint.submit(0, PackedByteArray([7]), _statuses(), 260), I.Code.OK, "fresh local send accepted")
	context.equal(endpoint.status().last_input_progress_us, 250, "fresh local send preserves progress clock")
	context.equal(endpoint.status().last_input_send_us, 260, "fresh local send refreshes send clock")
	endpoint.drain_outbox()
	endpoint.drain_transitions()
	endpoint.receive(_encode(_input(1, PackedByteArray([2]))), _id(2), 270)
	context.equal(endpoint.status().last_input_progress_us, 250, "missing-reference input preserves progress clock")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "receive_input", "disposition": "reference", "last_received_frame": 1, "last_acked_frame": -1, "pending_frames": 1 }],
		"missing-reference input records reference disposition",
	)
	endpoint.drain_outbox()
	endpoint.receive(_encode(_input(3, PackedByteArray([4]))), _id(2), 280)
	context.equal(endpoint.status().last_input_progress_us, 250, "gap input preserves progress clock")
	endpoint.drain_outbox()
	endpoint.drain_transitions()
	endpoint.receive(_ack_packet(-1), _id(2), 300)
	context.equal(endpoint.status().last_input_progress_us, 250, "standalone ACK preserves progress clock")
	endpoint.drain_outbox()
	endpoint.drain_transitions()
	endpoint.poll(450)
	context.equal(endpoint.status().last_input_progress_us, 250, "pending retry equality preserves progress")
	context.equal(endpoint.drain_outbox().size(), 0, "pending retry equality emits no packet")
	endpoint.poll(451)
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "pending retry emits one packet")
	if packets.size() != 1:
		return
	decoded = Codec.decode(packets[0], _limits(2))
	if decoded.code != T.Code.OK:
		context.equal(decoded.code, T.Code.OK, "pending retry decodes")
		return
	context.equal(decoded.message.start_frame, 0, "pending retry starts at oldest")
	context.equal(decoded.message.data, PackedByteArray([7]), "pending retry data")
	context.equal(decoded.message.ack_frame, 1, "pending retry acknowledges retained frontier")
	context.equal(endpoint.status().last_input_progress_us, 451, "pending retry advances progress clock")
	context.equal(endpoint.status().last_input_send_us, 451, "pending retry refreshes send clock")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "retry", "disposition": "sent", "last_received_frame": 1, "last_acked_frame": -1, "pending_frames": 1 }],
		"pending retry records sent transition",
	)
	context.equal(endpoint.receive(_ack_packet(0), _id(2), 460), I.Code.OK, "pending frame ACK admitted")
	context.equal(endpoint.status().pending.keys(), [], "standalone ACK releases pending input")
	context.equal(endpoint.status().last_acked_frame, 0, "standalone ACK advances floor")
	context.equal(endpoint.status().last_input_progress_us, 451, "applied standalone ACK preserves progress clock")
	context.equal(endpoint.status().last_input_send_us, 451, "applied standalone ACK preserves send clock")
	endpoint.drain_transitions()
	endpoint.poll(651)
	context.equal(endpoint.drain_outbox().size(), 0, "idle equality emits no packet")
	context.equal(endpoint.status().last_input_progress_us, 451, "idle equality preserves progress")
	endpoint.poll(652)
	context.equal(endpoint.drain_outbox().size(), 0, "idle retry with send clock emits no packet")
	context.equal(endpoint.status().last_input_progress_us, 652, "idle retry advances progress past earlier send")
	context.equal(endpoint.status().last_input_send_us, 451, "idle retry preserves earlier send clock")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "retry", "disposition": "empty", "last_received_frame": 1, "last_acked_frame": 0, "pending_frames": 0 }],
		"idle retry with send clock records empty transition",
	)

	var refusal_sink: Sink = Sink.new()
	options = I.Options.new()
	options.retry_interval_us = 200
	options.max_outbox = 1
	endpoint = _ready(refusal_sink, options)
	endpoint.submit(0, PackedByteArray([7]), _statuses(), 10)
	endpoint.drain_outbox()
	endpoint.drain_transitions()
	endpoint.receive(_encode(_input(0, PackedByteArray([3]))), _id(2), 20)
	endpoint.drain_events()
	endpoint.drain_transitions()
	var refusal_before: Dictionary = endpoint.status()
	var status_nudge_statuses: Array[T.Status] = _statuses(2)
	status_nudge_statuses[0].last_frame = 5
	status_nudge_statuses[1].last_frame = 6
	var expected_ack: T.Message = _local(1)
	expected_ack.kind = T.Kind.INPUT_ACK
	expected_ack.ack_frame = 0
	var expected_ack_bytes: PackedByteArray = _encode(expected_ack)
	context.equal(endpoint.poll(221, null, status_nudge_statuses), I.Code.BACKPRESSURE, "non-lifecycle pending retry refusal at outbox cap")
	context.equal(endpoint.status(), refusal_before, "non-lifecycle retry refusal preserves every status field and clock")
	context.equal(endpoint.drain_events(), [], "non-lifecycle retry refusal emits no event")
	context.equal(endpoint.drain_transitions(), [], "non-lifecycle retry refusal records no transition")
	var preserved: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(preserved.size(), 1, "non-lifecycle retry refusal preserves queued ACK")
	context.equal(preserved[0], expected_ack_bytes, "non-lifecycle retry refusal preserves exact ACK bytes")
	context.equal(endpoint.poll(221, null, status_nudge_statuses), I.Code.OK, "same-clock retry succeeds after drain")
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "drained retry emits one packet")
	if packets.size() != 1:
		return
	decoded = Codec.decode(packets[0], _limits(2))
	if decoded.code != T.Code.OK:
		context.equal(decoded.code, T.Code.OK, "drained retry packet decodes")
		return
	context.equal(_status_frames(decoded.message.statuses), [5, 6], "drained retry carries new statuses")
	context.equal(endpoint.status().last_input_progress_us, 221, "drained retry advances progress clock")
	context.equal(endpoint.status().last_input_send_us, 221, "drained retry refreshes send clock")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "retry", "disposition": "sent", "last_received_frame": 0, "last_acked_frame": -1, "pending_frames": 1 }],
		"drained retry records sent transition",
	)

	options = I.Options.new()
	options.retry_interval_us = 200
	options.max_transitions = 1
	var trace_sink: Sink = Sink.new()
	endpoint = _ready(trace_sink, options)
	endpoint.submit(0, PackedByteArray([7]), _statuses(), 10)
	endpoint.drain_outbox()
	endpoint.drain_transitions()
	context.equal(endpoint.receive(_encode(_input(0, PackedByteArray([3]))), _id(2), 20), I.Code.OK, "trace-cap fixture retains remote frame")
	endpoint.drain_outbox()
	endpoint.drain_events()
	var trace_before: Dictionary = endpoint.status()
	context.equal(endpoint.poll(221), I.Code.BACKPRESSURE, "non-lifecycle retry refusal at transition cap")
	context.equal(endpoint.status(), trace_before, "non-lifecycle transition refusal preserves every field and clock")
	context.equal(endpoint.drain_outbox(), [], "non-lifecycle transition refusal emits no packet")
	context.equal(endpoint.drain_events(), [], "non-lifecycle transition refusal emits no event")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "receive_input", "disposition": "progress", "last_received_frame": 0, "last_acked_frame": -1, "pending_frames": 1 }],
		"transition refusal preserves existing trace",
	)
	context.equal(endpoint.poll(221), I.Code.OK, "same-clock retry succeeds after trace drain")
	context.equal(endpoint.drain_outbox().size(), 1, "trace-drained retry emits one packet")
	context.equal(endpoint.status().last_input_progress_us, 221, "trace-drained retry advances progress clock")
	context.equal(
		endpoint.drain_transitions(),
		[{ "action": "retry", "disposition": "sent", "last_received_frame": 0, "last_acked_frame": -1, "pending_frames": 1 }],
		"trace-drained retry records sent transition",
	)

	# Raw rows versus the RLE decoded-byte budget and exact aggregate length check.
	var raw_sink: Sink = Sink.new()
	options = I.Options.new()
	options.max_pending_frames = 1
	options.max_received_frames = 2
	endpoint = _ready(raw_sink, options)
	context.equal(endpoint.receive(_encode(_input(0, PackedByteArray([1, 2, 3, 4]))), _id(2), 2), I.Code.OK, "four-frame raw batch accepted with one pending slot")
	context.equal(
		raw_sink.frames,
		{ 0: PackedByteArray([1]), 1: PackedByteArray([2]), 2: PackedByteArray([3]), 3: PackedByteArray([4]) },
		"four-frame raw batch retains literal rows",
	)
	context.equal(endpoint.status().received.keys(), [2, 3], "raw inbound batch retains last two rows")
	var raw_ack: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(raw_ack.size(), 1, "raw inbound batch queues one ACK")
	if raw_ack.size() == 1:
		context.equal(_decoded(raw_ack[0]).ack_frame, 3, "raw inbound batch ACK covers last frame")
	endpoint.drain_events()
	endpoint.drain_transitions()
	context.equal(endpoint.submit(0, PackedByteArray([9]), _statuses(), 3), I.Code.OK, "one pending slot accepts local frame")
	context.equal(endpoint.submit(1, PackedByteArray([8]), _statuses(), 4), I.Code.BACKPRESSURE, "one pending slot refuses next local frame")
	context.equal(endpoint.status().pending.keys(), [0], "local pending capacity preserves only first frame")
	endpoint.drain_outbox()
	endpoint.drain_transitions()
	context.equal(endpoint.receive(_encode(_input(4, PackedByteArray([5]))), _id(2), 5), I.Code.OK, "RLE header byte raw row admitted")
	context.equal(raw_sink.frames.get(4), PackedByteArray([5]), "RLE zero-run header byte retained literally")
	context.equal(raw_sink.frames.get(4) == PackedByteArray([0]), false, "RLE header byte not decoded to zero")
	endpoint.drain_outbox()
	endpoint.drain_events()
	endpoint.drain_transitions()
	var raw_before: Dictionary = endpoint.status()
	var raw_rows_before: Dictionary = raw_sink.frames.duplicate(true)
	var malformed: PackedByteArray = _encode(_input(0, PackedByteArray([9]), -1))
	context.equal(malformed.size(), 76, "single-row raw packet size")
	context.equal(malformed.decode_u32(INPUT_BODY_LENGTH_OFFSET), 32, "single-row raw body length")
	context.equal(malformed.decode_u32(SINGLE_PLAYER_BYTE_COUNT_OFFSET), 1, "single-row raw byte count offset")
	context.equal(malformed[SINGLE_PLAYER_DATA_OFFSET], 9, "single-row raw data offset")
	malformed.encode_u32(INPUT_BODY_LENGTH_OFFSET, 33)
	malformed.append(5)
	malformed.encode_u32(SINGLE_PLAYER_BYTE_COUNT_OFFSET, 2)
	context.equal(malformed.size(), 77, "structurally consistent RLE-shaped packet size")
	context.equal(malformed.decode_u32(INPUT_BODY_LENGTH_OFFSET), 33, "RLE-shaped packet body length matches remaining bytes")
	context.equal(malformed.decode_u32(SINGLE_PLAYER_BYTE_COUNT_OFFSET), 2, "RLE-shaped packet declares two compressed bytes for one raw frame")
	context.equal(endpoint.receive(malformed, _id(2), 6), I.Code.INVALID_PACKET, "raw endpoint rejects RLE-shaped two-byte body for one frame")
	context.equal(endpoint.status(), raw_before, "malformed raw packet preserves state")
	context.equal(raw_sink.frames, raw_rows_before, "malformed raw packet preserves sink rows")
	context.equal(raw_sink.calls, 5, "malformed raw packet never calls sink")
	context.equal(endpoint.drain_outbox(), [], "malformed raw packet emits no packet")
	context.equal(endpoint.drain_events(), [], "malformed raw packet emits no event")
	context.equal(endpoint.drain_transitions(), [], "malformed raw packet records no transition")
	context.state(0, JSON.stringify(endpoint.status()).to_utf8_buffer())


# Value: protects=status caches and atomic disconnect/epoch refusal; fails_when=merges cross caches or refusal mutates state; why_new=admission covers single-slot only; seam=none
func _connect_status_convergence(context: RefCounted) -> void:
	var sink: Sink = Sink.new()
	var endpoint: E = _ready(sink)
	var initial: Dictionary = endpoint.status()
	context.equal(initial.peer_statuses.size(), 2, "default peer cache has one entry per roster slot")
	context.equal(initial.connect_statuses.size(), 2, "default local cache has one entry per roster slot")
	for slot: int in range(2):
		context.equal(initial.peer_statuses[slot], { "disconnected": false, "last_frame": -1, "epoch": 0 }, "default peer slot %d status" % slot)
		context.equal(initial.connect_statuses[slot], { "disconnected": false, "last_frame": -1, "epoch": 0 }, "default local slot %d status" % slot)

	var first: Array[T.Status] = _statuses()
	first[0].last_frame = 3
	first[1].last_frame = 7
	context.equal(endpoint.submit(0, PackedByteArray([5]), first, 2), I.Code.OK, "submit merges caller statuses")
	context.equal(_cache_frames(endpoint.status().connect_statuses), [3, 7], "submit keeps slot-wise caller maxima")
	context.equal(_cache_frames(endpoint.status().peer_statuses), [-1, -1], "submit never writes peer observations")
	var packets: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "submit queues one packet")
	if packets.size() != 1:
		return
	var decoded: T.Result = Codec.decode(packets[0], _limits(2))
	context.equal(decoded.code, T.Code.OK, "submitted status packet decodes")
	if decoded.code != T.Code.OK:
		return
	context.equal(_status_frames(decoded.message.statuses), [3, 7], "outgoing statuses follow slot order")
	var disconnected_flags: Array[bool] = []
	var epoch_values: Array[int] = []
	for value: T.Status in decoded.message.statuses:
		disconnected_flags.append(value.disconnected)
		epoch_values.append(value.epoch)
	context.equal(
		{ "disconnected": disconnected_flags, "epoch": epoch_values },
		{ "disconnected": [false, false], "epoch": [0, 0] },
		"outgoing statuses stay connected at epoch zero",
	)

	var stale: Array[T.Status] = _statuses()
	stale[0].last_frame = 1
	stale[1].last_frame = 2
	context.equal(endpoint.submit(1, PackedByteArray([6]), stale, 3), I.Code.OK, "stale caller status submit admitted")
	context.equal(_cache_frames(endpoint.status().connect_statuses), [3, 7], "stale caller statuses cannot rewind")
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "stale status submit queues one packet")
	if packets.size() == 1:
		context.equal(_status_frames(_decoded(packets[0]).statuses), [3, 7], "stale status packet keeps cached maxima")

	var higher: Array[T.Status] = _statuses()
	higher[0].last_frame = 8
	higher[1].last_frame = 9
	context.equal(endpoint.submit(2, PackedByteArray([7]), higher, 4), I.Code.OK, "higher caller status submit admitted")
	context.equal(_cache_frames(endpoint.status().connect_statuses), [8, 9], "higher caller statuses advance both slots")
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "higher status submit queues one packet")
	if packets.size() == 1:
		context.equal(_status_frames(_decoded(packets[0]).statuses), [8, 9], "higher statuses ride the next packet")

	var batch_statuses: Array[T.Status] = _statuses()
	batch_statuses[0].last_frame = 11
	batch_statuses[1].last_frame = 12
	var batch: Array[PackedByteArray] = [PackedByteArray([8])]
	context.equal(endpoint.submit_frames(3, batch, batch_statuses, 5, 2), I.Code.OK, "submit_frames merges caller statuses")
	context.equal(_cache_frames(endpoint.status().connect_statuses), [11, 12], "submit_frames keeps caller maxima")
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "submit_frames queues one packet")
	if packets.size() == 1:
		context.equal(_status_frames(_decoded(packets[0]).statuses), [11, 12], "submit_frames packet uses merged statuses")

	var duplicate: Array[T.Status] = _statuses()
	duplicate[0].last_frame = 13
	duplicate[1].last_frame = 14
	context.equal(endpoint.submit(3, PackedByteArray([8]), duplicate, 6), I.Code.OK, "equal duplicate merges caller statuses")
	context.equal(_cache_frames(endpoint.status().connect_statuses), [13, 14], "equal duplicate keeps caller maxima")
	context.equal(endpoint.drain_outbox(), [], "equal duplicate queues no packet")

	var before_conflict: Dictionary = endpoint.status()
	var conflict: Array[T.Status] = _statuses()
	conflict[0].last_frame = 90
	conflict[1].last_frame = 91
	context.equal(endpoint.submit(3, PackedByteArray([99]), conflict, 7), I.Code.CONFLICT, "different duplicate data conflicts")
	context.equal(endpoint.status(), before_conflict, "conflict preserves every status field")
	context.equal(_cache_frames(endpoint.status().connect_statuses), [13, 14], "conflict does not merge caller statuses")

	var mutable: Array[T.Status] = _statuses()
	mutable[0].last_frame = 21
	mutable[1].last_frame = 22
	context.equal(endpoint.submit(4, PackedByteArray([9]), mutable, 8), I.Code.OK, "mutable caller status submit admitted")
	mutable[0].last_frame = 99
	mutable[0].disconnected = true
	mutable[0].epoch = 513
	context.equal(endpoint.status().connect_statuses[0], { "disconnected": false, "last_frame": 21, "epoch": 0 }, "caller mutation cannot change stored status")
	endpoint.drain_outbox()

	var polled: Array[T.Status] = _statuses()
	polled[0].last_frame = 25
	polled[1].last_frame = 26
	context.equal(endpoint.poll(9, null, polled), I.Code.OK, "poll merges caller statuses")
	context.equal(_cache_frames(endpoint.status().connect_statuses), [25, 26], "poll keeps caller maxima")
	polled[0].last_frame = 2
	polled[1].last_frame = 3
	context.equal(endpoint.submit(5, PackedByteArray([10]), polled, 10), I.Code.OK, "lower caller status submit admitted")
	context.equal(_cache_frames(endpoint.status().connect_statuses), [25, 26], "lower caller statuses after poll cannot rewind")
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "post-poll submit queues one packet")
	if packets.size() == 1:
		context.equal(_status_frames(_decoded(packets[0]).statuses), [25, 26], "post-poll packet carries polled maxima")
	context.equal(endpoint.poll(11), I.Code.OK, "poll without statuses admitted")
	context.equal(_cache_frames(endpoint.status().connect_statuses), [25, 26], "poll without statuses leaves local cache unchanged")
	context.equal(endpoint.poll(12, null, []), I.Code.OK, "poll empty status list admitted")
	context.equal(
		{ "connect": _cache_frames(endpoint.status().connect_statuses), "peer": _cache_frames(endpoint.status().peer_statuses) },
		{ "connect": [25, 26], "peer": [-1, -1] },
		"poll empty status list leaves both caches unchanged",
	)
	context.equal(endpoint.drain_outbox(), [], "poll empty status list emits no packet")

	var view: Dictionary = endpoint.status()
	view.connect_statuses[0].last_frame = 500
	view.peer_statuses[0].last_frame = 500
	var view_local: int = endpoint.status().connect_statuses[0].last_frame
	var view_peer: int = endpoint.status().peer_statuses[0].last_frame
	context.equal([view_local, view_peer], [25, -1], "status view mutation cannot change either cache")

	var sync_sink: Sink = Sink.new()
	var sync_endpoint: E = E.new()
	var sync_handshake: H.Options = H.Options.new()
	sync_handshake.roundtrips = 1
	context.equal(sync_endpoint.configure(_local(1), _id(2), sync_handshake, I.Options.new(), sync_sink.accept), I.Code.OK, "synchronizing fixture configures")
	context.equal(sync_endpoint.begin(0, _id(1, 16)), I.Code.OK, "synchronizing fixture begins")
	context.equal(sync_endpoint.status().state, "synchronizing", "synchronizing fixture state")
	sync_endpoint.drain_outbox()
	sync_endpoint.drain_events()
	sync_endpoint.drain_transitions()
	var sync_before: Dictionary = sync_endpoint.status()
	var sync_clean: Dictionary = { "status": sync_before, "outbox": [], "events": [], "transitions": [], "sink_calls": 0 }
	var sync_connected: Array[T.Status] = _statuses()
	sync_connected[0].last_frame = 5
	sync_connected[1].last_frame = 5
	context.equal(sync_endpoint.poll(0, null, sync_connected), I.Code.OK, "synchronizing poll accepts connected statuses")
	context.equal(
		{
			"connect": _cache_frames(sync_endpoint.status().connect_statuses),
			"peer": _cache_frames(sync_endpoint.status().peer_statuses),
			"status": sync_endpoint.status(),
			"outbox": sync_endpoint.drain_outbox(),
			"events": sync_endpoint.drain_events(),
			"transitions": sync_endpoint.drain_transitions(),
			"sink_calls": sync_sink.calls,
		},
		{ "connect": [-1, -1], "peer": [-1, -1], "status": sync_before, "outbox": [], "events": [], "transitions": [], "sink_calls": 0 },
		"synchronizing poll ignores valid connected statuses",
	)
	var sync_disconnected: Array[T.Status] = _statuses()
	sync_disconnected[0].disconnected = true
	var sync_epoch: Array[T.Status] = _statuses()
	sync_epoch[0].epoch = 1
	for sync_poll_row: Dictionary in [
		{ "label": "synchronizing disconnected poll", "statuses": sync_disconnected },
		{ "label": "synchronizing epoch poll", "statuses": sync_epoch },
	]:
		context.equal(sync_endpoint.poll(0, null, sync_poll_row.statuses), I.Code.UNSUPPORTED_KIND, sync_poll_row.label + " rejected")
		context.equal(
			{
				"status": sync_endpoint.status(),
				"outbox": sync_endpoint.drain_outbox(),
				"events": sync_endpoint.drain_events(),
				"transitions": sync_endpoint.drain_transitions(),
				"sink_calls": sync_sink.calls,
			},
			sync_clean,
			sync_poll_row.label + " preserves state, queues and sink",
		)
	var sync_wire_disconnected: T.Message = _input(0, PackedByteArray([7]), -1)
	sync_wire_disconnected.statuses[0].disconnected = true
	var sync_wire_epoch: T.Message = _input(0, PackedByteArray([7]), -1)
	sync_wire_epoch.statuses[0].epoch = 1
	for sync_wire_row: Dictionary in [
		{ "label": "synchronizing disconnected wire input", "packet": _encode(sync_wire_disconnected) },
		{ "label": "synchronizing epoch wire input", "packet": _encode(sync_wire_epoch) },
	]:
		context.equal(sync_endpoint.receive(sync_wire_row.packet, _id(2), 0), I.Code.UNSUPPORTED_KIND, sync_wire_row.label + " rejected")
		context.equal(
			{
				"status": sync_endpoint.status(),
				"outbox": sync_endpoint.drain_outbox(),
				"events": sync_endpoint.drain_events(),
				"transitions": sync_endpoint.drain_transitions(),
				"sink_calls": sync_sink.calls,
			},
			sync_clean,
			sync_wire_row.label + " preserves state, queues and sink",
		)
	var sync_follow: T.Message = _input(0, PackedByteArray([8]), -1)
	sync_follow.statuses[0].last_frame = 9
	sync_follow.statuses[1].last_frame = 10
	context.equal(sync_endpoint.receive(_encode(sync_follow), _id(2), 0), I.Code.OK, "synchronizing connected wire input accepted")
	context.equal(
		{
			"status": sync_endpoint.status(),
			"outbox": sync_endpoint.drain_outbox(),
			"events": sync_endpoint.drain_events(),
			"transitions": sync_endpoint.drain_transitions(),
			"sink_calls": sync_sink.calls,
		},
		sync_clean,
		"synchronizing connected wire input is discarded without state change",
	)

	var cache_sink: Sink = Sink.new()
	var cache_endpoint: E = _ready(cache_sink)
	var local_statuses: Array[T.Status] = _statuses()
	local_statuses[0].last_frame = 6
	local_statuses[1].last_frame = 8
	context.equal(cache_endpoint.submit(0, PackedByteArray([21]), local_statuses, 10), I.Code.OK, "cache fixture sends local statuses")
	context.equal(_cache_frames(cache_endpoint.status().connect_statuses), [6, 8], "cache fixture stores local statuses")
	cache_endpoint.drain_outbox()
	var incoming: T.Message = _input(0, PackedByteArray([22]), 0)
	incoming.statuses[0].last_frame = 20
	incoming.statuses[1].last_frame = 3
	context.equal(cache_endpoint.receive(_encode(incoming), _id(2), 20), I.Code.OK, "connected gossip admitted")
	context.equal(_cache_frames(cache_endpoint.status().peer_statuses), [20, 3], "receive merges peer statuses by slot")
	var stale_incoming: T.Message = _input(1, PackedByteArray([23]), 0)
	stale_incoming.statuses[0].last_frame = 5
	stale_incoming.statuses[1].last_frame = 4
	context.equal(cache_endpoint.receive(_encode(stale_incoming), _id(2), 21), I.Code.OK, "stale connected gossip admitted")
	context.equal(_cache_frames(cache_endpoint.status().peer_statuses), [20, 4], "stale gossip cannot rewind peer statuses")
	context.equal(_cache_frames(cache_endpoint.status().connect_statuses), [6, 8], "receive never writes local statuses")
	cache_endpoint.drain_outbox()
	context.equal(cache_endpoint.submit(1, PackedByteArray([24]), _statuses(), 22), I.Code.OK, "cache fixture sends second local frame")
	packets = cache_endpoint.drain_outbox()
	context.equal(packets.size(), 1, "cache fixture second packet queued")
	if packets.size() == 1:
		decoded = Codec.decode(packets[0], _limits(2))
		context.equal(decoded.code, T.Code.OK, "cache fixture second packet decodes")
		if decoded.code == T.Code.OK:
			context.equal(
				{ "frames": _status_frames(decoded.message.statuses), "disconnected": decoded.message.statuses[0].disconnected, "epoch": decoded.message.statuses[0].epoch },
				{ "frames": [6, 8], "disconnected": false, "epoch": 0 },
				"outgoing packet keeps connected local cache, not peer gossip",
			)

	var roster4: Array[PackedByteArray] = [_id(1), _id(2), _id(1), _id(2)]
	var multi_sink: Sink = Sink.new()
	var multi_endpoint: E = _ready(multi_sink, null, roster4)
	var multi_incoming: T.Message = _input(0, PackedByteArray([31, 32]), -1, PackedByteArray([1, 3]), 4)
	var first_frames: Array[int] = [1, 3, 5, 7]
	for slot: int in range(4):
		multi_incoming.statuses[slot].last_frame = first_frames[slot]
	context.equal(multi_endpoint.receive(_encode(multi_incoming, 4), _id(2), 20), I.Code.OK, "multi-slot gossip admitted")
	context.equal(_cache_frames(multi_endpoint.status().peer_statuses), [1, 3, 5, 7], "receive merges every slot")
	var stale_multi: T.Message = _input(1, PackedByteArray([33, 34]), -1, PackedByteArray([1, 3]), 4)
	var stale_frames: Array[int] = [2, 4, 6, 0]
	for slot: int in range(4):
		stale_multi.statuses[slot].last_frame = stale_frames[slot]
	context.equal(multi_endpoint.receive(_encode(stale_multi, 4), _id(2), 21), I.Code.OK, "stale multi-slot gossip admitted")
	context.equal(_cache_frames(multi_endpoint.status().peer_statuses), [2, 4, 6, 7], "multi-slot merge keeps per-slot maxima")
	context.equal(_cache_frames(multi_endpoint.status().connect_statuses), [-1, -1, -1, -1], "multi-slot receive never writes local cache")
	multi_endpoint.drain_transitions()
	for slot: int in [0, 3]:
		context.equal(multi_endpoint.status().peer_statuses[slot], { "disconnected": false, "last_frame": [2, 4, 6, 7][slot], "epoch": 0 }, "multi-slot peer slot %d status" % slot)

	var gap_incoming: T.Message = _input(4, PackedByteArray([35, 36]), -1, PackedByteArray([1, 3]), 4)
	var gap_frames: Array[int] = [10, 11, 12, 13]
	for slot: int in range(4):
		gap_incoming.statuses[slot].last_frame = gap_frames[slot]
	context.equal(multi_endpoint.receive(_encode(gap_incoming, 4), _id(2), 22), I.Code.OK, "multi-slot gap admitted")
	context.equal(_cache_frames(multi_endpoint.status().peer_statuses), [10, 11, 12, 13], "gap packet merges every slot")
	context.equal(_cache_frames(multi_endpoint.status().connect_statuses), [-1, -1, -1, -1], "gap packet leaves the local cache")
	context.equal(multi_endpoint.drain_transitions()[0].disposition, "gap", "gap packet records gap disposition")

	var ref_sink: Sink = Sink.new()
	var ref_options: I.Options = I.Options.new()
	ref_options.max_received_frames = 1
	var ref_endpoint: E = _ready(ref_sink, ref_options, roster4)
	for frame: int in range(3):
		var row: T.Message = _input(frame, PackedByteArray([40 + frame, 50 + frame]), -1, PackedByteArray([1, 3]), 4)
		ref_endpoint.receive(_encode(row, 4), _id(2), 20 + frame)
	context.equal(ref_endpoint.status().received.keys(), [2], "reference fixture prunes older rows")
	ref_endpoint.drain_transitions()
	var missing: T.Message = _input(2, PackedByteArray([42, 52]), -1, PackedByteArray([1, 3]), 4)
	var missing_frames: Array[int] = [14, 15, 16, 17]
	for slot: int in range(4):
		missing.statuses[slot].last_frame = missing_frames[slot]
	context.equal(ref_endpoint.receive(_encode(missing, 4), _id(2), 24), I.Code.OK, "missing-reference packet admitted")
	context.equal(ref_endpoint.drain_transitions()[0].disposition, "reference", "missing-reference packet records reference disposition")
	context.equal(_cache_frames(ref_endpoint.status().peer_statuses), [14, 15, 16, 17], "missing-reference packet merges every slot")
	context.equal(_cache_frames(ref_endpoint.status().connect_statuses), [-1, -1, -1, -1], "missing-reference packet leaves the local cache")
	context.equal(ref_endpoint.status().last_received_frame, 2, "missing-reference packet preserves the remote frontier")

	var reject_sink: Sink = Sink.new()
	var reject_endpoint: E = _ready(reject_sink)
	var reject_before: Dictionary = reject_endpoint.status()
	var expected_clean: Dictionary = { "status": reject_before, "outbox": [], "events": [], "transitions": [], "sink_calls": 0 }
	var short_list: Array[T.Status] = _statuses(1)
	var long_list: Array[T.Status] = _statuses(3)
	var missing_status_type: Array = [T.Status.new(), { "disconnected": false, "last_frame": -1, "epoch": 0 }]
	var bad_type: Array[T.Status] = _statuses()
	bad_type[0].last_frame = -2
	var huge_frame: Array[T.Status] = _statuses()
	huge_frame[0].last_frame = 2147483648
	var negative_epoch: Array[T.Status] = _statuses()
	negative_epoch[0].epoch = -1
	var huge_epoch: Array[T.Status] = _statuses()
	huge_epoch[0].epoch = 65536
	var disconnected_null: Array[T.Status] = _statuses()
	disconnected_null[0].disconnected = true
	disconnected_null[0].last_frame = -1
	var disconnected_zero: Array[T.Status] = _statuses()
	disconnected_zero[0].disconnected = true
	disconnected_zero[0].last_frame = 0
	var disconnected_positive: Array[T.Status] = _statuses()
	disconnected_positive[0].disconnected = true
	disconnected_positive[0].last_frame = 5
	var epoch_one: Array[T.Status] = _statuses()
	epoch_one[0].epoch = 1
	var epoch_513: Array[T.Status] = _statuses()
	epoch_513[0].epoch = 513
	var epoch_max: Array[T.Status] = _statuses()
	epoch_max[0].epoch = 65535
	var disconnected_epoch: Array[T.Status] = _statuses()
	disconnected_epoch[0].disconnected = true
	disconnected_epoch[0].epoch = 1
	var invalid_rows: Array[Dictionary] = [
		{ "label": "short status list", "statuses": short_list, "code": I.Code.INVALID_ARGUMENT },
		{ "label": "long status list", "statuses": long_list, "code": I.Code.INVALID_ARGUMENT },
		{ "label": "null status list", "statuses": null, "code": I.Code.INVALID_ARGUMENT },
		{ "label": "non-status element", "statuses": missing_status_type, "code": I.Code.INVALID_ARGUMENT },
		{ "label": "negative frame status", "statuses": bad_type, "code": I.Code.INVALID_ARGUMENT },
		{ "label": "overflow frame status", "statuses": huge_frame, "code": I.Code.INVALID_ARGUMENT },
		{ "label": "negative epoch status", "statuses": negative_epoch, "code": I.Code.INVALID_ARGUMENT },
		{ "label": "overflow epoch status", "statuses": huge_epoch, "code": I.Code.INVALID_ARGUMENT },
		{ "label": "disconnected null frame", "statuses": disconnected_null, "code": I.Code.UNSUPPORTED_KIND },
		{ "label": "disconnected zero frame", "statuses": disconnected_zero, "code": I.Code.UNSUPPORTED_KIND },
		{ "label": "disconnected positive frame", "statuses": disconnected_positive, "code": I.Code.UNSUPPORTED_KIND },
		{ "label": "epoch one status", "statuses": epoch_one, "code": I.Code.UNSUPPORTED_KIND },
		{ "label": "epoch 513 status", "statuses": epoch_513, "code": I.Code.UNSUPPORTED_KIND },
		{ "label": "epoch 65535 status", "statuses": epoch_max, "code": I.Code.UNSUPPORTED_KIND },
		{ "label": "disconnected epoch status", "statuses": disconnected_epoch, "code": I.Code.UNSUPPORTED_KIND },
	]
	for surface: String in ["submit", "submit_frames", "poll"]:
		for row: Dictionary in invalid_rows:
			var result_code: int
			match surface:
				"submit":
					result_code = reject_endpoint.submit(0, PackedByteArray([5]), row.statuses, 2)
				"submit_frames":
					result_code = reject_endpoint.submit_frames(0, [PackedByteArray([5])], row.statuses, 2, -1)
				_:
					result_code = reject_endpoint.poll(2, null, row.statuses)
			var label: String = "%s on %s" % [row.label, surface]
			context.equal(result_code, row.code, label + " returns expected code")
			context.equal(
				{
					"status": reject_endpoint.status(),
					"outbox": reject_endpoint.drain_outbox(),
					"events": reject_endpoint.drain_events(),
					"transitions": reject_endpoint.drain_transitions(),
					"sink_calls": reject_sink.calls,
				},
				expected_clean,
				label + " preserves state, queues and sink",
			)
	var out_of_range_epoch: Array[T.Status] = _statuses()
	out_of_range_epoch[0].disconnected = true
	out_of_range_epoch[0].epoch = 65536
	var out_of_range_frame: Array[T.Status] = _statuses()
	out_of_range_frame[0].disconnected = true
	out_of_range_frame[0].last_frame = -2
	var mixed_kind_first: Array[T.Status] = _statuses()
	mixed_kind_first[0].disconnected = true
	mixed_kind_first[1].epoch = 65536
	var mixed_range_first: Array[T.Status] = _statuses()
	mixed_range_first[0].epoch = 65536
	mixed_range_first[1].disconnected = true
	for precedence_row: Dictionary in [
		{ "label": "out-of-range epoch beats disconnected", "statuses": out_of_range_epoch, "code": I.Code.INVALID_ARGUMENT },
		{ "label": "out-of-range frame beats disconnected", "statuses": out_of_range_frame, "code": I.Code.INVALID_ARGUMENT },
		{ "label": "earlier slot kind beats later slot range", "statuses": mixed_kind_first, "code": I.Code.UNSUPPORTED_KIND },
		{ "label": "earlier slot range beats later slot kind", "statuses": mixed_range_first, "code": I.Code.INVALID_ARGUMENT },
	]:
		var precedence_code: int = reject_endpoint.submit(0, PackedByteArray([5]), precedence_row.statuses, 2)
		context.equal(precedence_code, precedence_row.code, precedence_row.label + " returns expected code")
		context.equal(
			{
				"status": reject_endpoint.status(),
				"outbox": reject_endpoint.drain_outbox(),
				"events": reject_endpoint.drain_events(),
				"transitions": reject_endpoint.drain_transitions(),
				"sink_calls": reject_sink.calls,
			},
			expected_clean,
			precedence_row.label + " preserves state, queues and sink",
		)
	context.equal(reject_endpoint.submit(0, PackedByteArray([5]), [], 2), I.Code.INVALID_ARGUMENT, "submit empty status list rejected")
	context.equal(
		{
			"status": reject_endpoint.status(),
			"outbox": reject_endpoint.drain_outbox(),
			"events": reject_endpoint.drain_events(),
			"transitions": reject_endpoint.drain_transitions(),
			"sink_calls": reject_sink.calls,
		},
		expected_clean,
		"submit empty status list preserves state, queues and sink",
	)
	context.equal(reject_endpoint.submit_frames(0, [PackedByteArray([5])], [], 2, -1), I.Code.INVALID_ARGUMENT, "submit_frames empty status list rejected")
	context.equal(
		{
			"status": reject_endpoint.status(),
			"outbox": reject_endpoint.drain_outbox(),
			"events": reject_endpoint.drain_events(),
			"transitions": reject_endpoint.drain_transitions(),
			"sink_calls": reject_sink.calls,
		},
		expected_clean,
		"submit_frames empty status list preserves state, queues and sink",
	)

	var wire_sink: Sink = Sink.new()
	var wire_endpoint: E = _ready(wire_sink)
	wire_endpoint.submit(0, PackedByteArray([5]), _statuses(), 10)
	wire_endpoint.submit(1, PackedByteArray([6]), _statuses(), 11)
	wire_endpoint.drain_outbox()
	wire_endpoint.receive(_ack_packet(0), _id(2), 12)
	wire_endpoint.drain_transitions()
	wire_endpoint.drain_events()
	var wire_before: Dictionary = wire_endpoint.status()
	var wire_rows: Array[Dictionary] = [
		{ "label": "disconnected slot with connected gossip", "epoch0": 0, "epoch1": 0, "disconnected0": false, "disconnected1": true, "frame0": 20, "frame1": 4 },
		{ "label": "epoch one slot with connected gossip", "epoch0": 1, "epoch1": 0, "disconnected0": false, "disconnected1": false, "frame0": 20, "frame1": 4 },
		{ "label": "epoch 513 slot with connected gossip", "epoch0": 513, "epoch1": 0, "disconnected0": false, "disconnected1": false, "frame0": 20, "frame1": 4 },
		{ "label": "epoch 65535 slot with connected gossip", "epoch0": 65535, "epoch1": 0, "disconnected0": false, "disconnected1": false, "frame0": 20, "frame1": 4 },
		{ "label": "disconnected epoch slot with connected gossip", "epoch0": 0, "epoch1": 1, "disconnected0": false, "disconnected1": true, "frame0": 20, "frame1": 4 },
	]
	var wire_index: int = 0
	for wire_row: Dictionary in wire_rows:
		var message: T.Message = _input(0, PackedByteArray([7]), -1)
		message.statuses[0].last_frame = wire_row.frame0
		message.statuses[1].last_frame = wire_row.frame1
		message.statuses[0].epoch = wire_row.epoch0
		message.statuses[1].epoch = wire_row.epoch1
		message.statuses[0].disconnected = wire_row.disconnected0
		message.statuses[1].disconnected = wire_row.disconnected1
		var encoded: T.Result = Codec.encode(message, _limits(2))
		context.equal(encoded.code, T.Code.OK, wire_row.label + " encodes")
		if encoded.code != T.Code.OK:
			return
		var wire_decoded: T.Result = Codec.decode(encoded.bytes, _limits(2))
		var wire_epochs: Array[int] = []
		var wire_disconnected: Array[bool] = []
		for status_value: T.Status in wire_decoded.message.statuses:
			wire_epochs.append(status_value.epoch)
			wire_disconnected.append(status_value.disconnected)
		context.equal(
			{ "code": wire_decoded.code, "frames": _status_frames(wire_decoded.message.statuses), "epochs": wire_epochs, "disconnected": wire_disconnected },
			{
				"code": T.Code.OK,
				"frames": [wire_row.frame0, wire_row.frame1],
				"epochs": [wire_row.epoch0, wire_row.epoch1],
				"disconnected": [wire_row.disconnected0, wire_row.disconnected1],
			},
			wire_row.label + " round-trips",
		)
		if wire_row.epoch0 == 513:
			var epoch_offset: int = SINGLE_PLAYER_FIRST_STATUS_LAST_FRAME_OFFSET + 4
			context.equal(encoded.bytes[epoch_offset], 1, "epoch 513 low byte on the wire")
			context.equal(encoded.bytes[epoch_offset + 1], 2, "epoch 513 high byte on the wire")
		context.equal(wire_endpoint.receive(encoded.bytes, _id(2), 20 + wire_index), I.Code.UNSUPPORTED_KIND, wire_row.label + " rejected")
		context.equal(wire_endpoint.status(), wire_before, wire_row.label + " preserves every status field")
		context.equal(
			{ "outbox": wire_endpoint.drain_outbox(), "events": wire_endpoint.drain_events(), "transitions": wire_endpoint.drain_transitions(), "sink_calls": wire_sink.calls },
			{ "outbox": [], "events": [], "transitions": [], "sink_calls": 0 },
			wire_row.label + " publishes nothing",
		)
		wire_index += 1
	context.equal(
		{
			"peer": _cache_frames(wire_endpoint.status().peer_statuses),
			"connect": _cache_frames(wire_endpoint.status().connect_statuses),
			"pending": wire_endpoint.status().pending.keys(),
			"acked": wire_endpoint.status().last_acked_frame,
			"received": wire_endpoint.status().received,
			"last_received": wire_endpoint.status().last_received_frame,
			"sink_calls": wire_sink.calls,
		},
		{ "peer": [-1, -1], "connect": [-1, -1], "pending": [1], "acked": 0, "received": { }, "last_received": -1, "sink_calls": 0 },
		"rejected packets leave every cache, queue, frontier and sink untouched",
	)
	var follow: T.Message = _input(0, PackedByteArray([8]), -1)
	follow.statuses[0].last_frame = 7
	follow.statuses[1].last_frame = 8
	context.equal(wire_endpoint.receive(_encode(follow), _id(2), 30), I.Code.OK, "connected follow-up admitted")
	context.equal(_cache_frames(wire_endpoint.status().peer_statuses), [7, 8], "connected follow-up merges gossip")
	context.equal(wire_endpoint.status().pending.keys(), [1], "connected follow-up preserves pending output")
	context.equal(wire_sink.frames, { 0: PackedByteArray([8]) }, "connected follow-up reaches the sink")
	packets = wire_endpoint.drain_outbox()
	context.equal(packets.size(), 1, "connected follow-up queues one ACK")
	if packets.size() == 1:
		context.equal(_decoded(packets[0]).ack_frame, 0, "connected follow-up ACK advertises the frontier")
	context.equal(wire_endpoint.drain_events(), [{ "kind": "inputs_received", "start_frame": 0, "frame_count": 1 }], "connected follow-up publishes one input summary")
	context.state(0, JSON.stringify(wire_endpoint.status()).to_utf8_buffer())


# Value: protects=floor wire codec and refusal; fails_when=floor packets mutate state or codec bounds drift; why_new=admission skips floor kinds; seam=none
func _floor_round_admission(context: RefCounted) -> void:
	var request_limits: T.Limits = _limits(2)
	for sequence: int in [0, 1, 4294967295]:
		var request: T.Message = _floor_request(sequence)
		var encoded_request: T.Result = Codec.encode(request, request_limits)
		context.equal(encoded_request.code, T.Code.OK, "floor request %d encodes" % sequence)
		if encoded_request.code != T.Code.OK:
			continue
		context.equal(
			{ "size": encoded_request.bytes.size(), "body_length": encoded_request.bytes.decode_u32(FLOOR_BODY_LENGTH_OFFSET), "kind": encoded_request.bytes[FLOOR_KIND_OFFSET] },
			{ "size": 48, "body_length": 4, "kind": T.Kind.FLOOR_REQUEST },
			"floor request %d local wire shape" % sequence,
		)
		var decoded_request: T.Result = Codec.decode(encoded_request.bytes, request_limits)
		context.equal(decoded_request.code, T.Code.OK, "floor request %d decodes" % sequence)
		if decoded_request.code != T.Code.OK:
			continue
		context.equal(
			{ "kind": decoded_request.message.kind, "round_seq": decoded_request.message.round_seq },
			{ "kind": T.Kind.FLOOR_REQUEST, "round_seq": sequence },
			"floor request %d round-trips fields" % sequence,
		)
	var le_request: T.Result = Codec.encode(_floor_request(305419896), request_limits)
	context.equal(le_request.code, T.Code.OK, "little-endian floor request encodes")
	if le_request.code == T.Code.OK:
		context.equal(le_request.bytes.slice(FLOOR_BODY_OFFSET, FLOOR_BODY_OFFSET + 4), PackedByteArray([120, 86, 52, 18]), "floor request sequence is little-endian u32")
		var le_decoded: T.Result = Codec.decode(le_request.bytes, request_limits)
		context.equal(le_decoded.code == T.Code.OK and le_decoded.message.round_seq == 305419896, true, "little-endian floor request decodes exact sequence")
	context.equal(Codec.encode(_floor_request(-1), request_limits).code, T.Code.INVALID_MESSAGE, "negative floor request sequence rejected")
	context.equal(Codec.encode(_floor_request(4294967296), request_limits).code, T.Code.INVALID_MESSAGE, "overflow floor request sequence rejected")
	var request_bytes: PackedByteArray = Codec.encode(_floor_request(1), request_limits).bytes
	context.equal(request_bytes.size(), 48, "floor request reference size")
	for size: int in [0, 43, 44, 47]:
		context.equal(Codec.decode(request_bytes.slice(0, size), request_limits).code, T.Code.INVALID_PACKET, "floor request truncation %d rejected" % size)
	var trailing_request: PackedByteArray = request_bytes.duplicate()
	trailing_request.append(0)
	context.equal(Codec.decode(trailing_request, request_limits).code, T.Code.INVALID_PACKET, "floor request trailing byte rejected")

	var reply_limits: T.Limits = _limits(2)
	var reply_two: T.Result = Codec.encode(_floor_reply(305419896, PackedInt32Array([-1, 2147483647])), reply_limits)
	context.equal(reply_two.code, T.Code.OK, "two-slot floor reply encodes")
	if reply_two.code == T.Code.OK:
		context.equal(
			{
				"size": reply_two.bytes.size(),
				"body_length": reply_two.bytes.decode_u32(FLOOR_BODY_LENGTH_OFFSET),
				"kind": reply_two.bytes[FLOOR_KIND_OFFSET],
				"count": reply_two.bytes[FLOOR_COUNT_OFFSET],
			},
			{ "size": 57, "body_length": 13, "kind": T.Kind.FLOOR_REPLY, "count": 2 },
			"two-slot floor reply local wire shape",
		)
		context.equal(reply_two.bytes.slice(FLOOR_BODY_OFFSET, FLOOR_BODY_OFFSET + 4), PackedByteArray([120, 86, 52, 18]), "floor reply sequence is little-endian u32")
		context.equal(
			reply_two.bytes.slice(FLOOR_FLOORS_OFFSET, FLOOR_FLOORS_OFFSET + 8),
			PackedByteArray([255, 255, 255, 255, 255, 255, 255, 127]),
			"floor reply nullable floor bytes are little-endian i32",
		)
		var decoded_two: T.Result = Codec.decode(reply_two.bytes, reply_limits)
		context.equal(decoded_two.code, T.Code.OK, "two-slot floor reply decodes")
		if decoded_two.code == T.Code.OK:
			context.equal(
				{ "kind": decoded_two.message.kind, "round_seq": decoded_two.message.round_seq, "floors": _floor_values(decoded_two.message) },
				{ "kind": T.Kind.FLOOR_REPLY, "round_seq": 305419896, "floors": [-1, 2147483647] },
				"two-slot floor reply round-trips fields",
			)
	var reply_limits4: T.Limits = _limits(4)
	var reply_four: T.Result = Codec.encode(_floor_reply(4294967295, PackedInt32Array([-1, 0, 17, 2147483647])), reply_limits4)
	context.equal(reply_four.code, T.Code.OK, "four-slot floor reply encodes")
	if reply_four.code == T.Code.OK:
		context.equal(
			{
				"size": reply_four.bytes.size(),
				"body_length": reply_four.bytes.decode_u32(FLOOR_BODY_LENGTH_OFFSET),
				"kind": reply_four.bytes[FLOOR_KIND_OFFSET],
				"count": reply_four.bytes[FLOOR_COUNT_OFFSET],
			},
			{ "size": 65, "body_length": 21, "kind": T.Kind.FLOOR_REPLY, "count": 4 },
			"four-slot floor reply local wire shape",
		)
		context.equal(
			reply_four.bytes.slice(FLOOR_FLOORS_OFFSET, FLOOR_FLOORS_OFFSET + 16),
			PackedByteArray([255, 255, 255, 255, 0, 0, 0, 0, 17, 0, 0, 0, 255, 255, 255, 127]),
			"four-slot floor reply floor bytes preserve domains",
		)
		var decoded_four: T.Result = Codec.decode(reply_four.bytes, reply_limits4)
		context.equal(decoded_four.code, T.Code.OK, "four-slot floor reply decodes")
		if decoded_four.code == T.Code.OK:
			context.equal(
				{ "kind": decoded_four.message.kind, "round_seq": decoded_four.message.round_seq, "floors": _floor_values(decoded_four.message) },
				{ "kind": T.Kind.FLOOR_REPLY, "round_seq": 4294967295, "floors": [-1, 0, 17, 2147483647] },
				"four-slot floor reply round-trips fields",
			)
	# Both PackedInt32Array and the signed wire i32 bound floor values to i32; the i32 minimum is below the nullable -1 floor.
	for invalid_reply: Dictionary in [
		{ "label": "negative floor frame below null", "floors": PackedInt32Array([-2, 0]) },
		{ "label": "second-slot negative floor frame", "floors": PackedInt32Array([0, -2]) },
		{ "label": "minimum i32 floor frame", "floors": PackedInt32Array([-2147483648, 0]) },
		{ "label": "second-slot minimum i32 floor frame", "floors": PackedInt32Array([0, -2147483648]) },
	]:
		var invalid_floors: PackedInt32Array = invalid_reply.floors
		context.equal(Codec.encode(_floor_reply(1, invalid_floors), reply_limits).code, T.Code.INVALID_MESSAGE, invalid_reply.label + " rejected at encode")
	for vector_row: Dictionary in [
		{ "label": "empty floor reply vector", "floors": PackedInt32Array() },
		{ "label": "short floor reply vector", "floors": PackedInt32Array([3]) },
		{ "label": "excess floor reply vector", "floors": PackedInt32Array([1, 2, 3]) },
	]:
		var vector_floors: PackedInt32Array = vector_row.floors
		context.equal(Codec.encode(_floor_reply(1, vector_floors), reply_limits).code, T.Code.INVALID_MESSAGE, vector_row.label + " rejected at encode")
	if reply_two.code == T.Code.OK:
		var valid_reply_bytes: PackedByteArray = reply_two.bytes
		for count_value: int in [0, 1, 3, 255]:
			var bad_count: PackedByteArray = valid_reply_bytes.duplicate()
			bad_count[FLOOR_COUNT_OFFSET] = count_value
			context.equal(Codec.decode(bad_count, reply_limits).code, T.Code.INVALID_PACKET, "floor reply raw count %d rejected" % count_value)
		var short_packet: PackedByteArray = valid_reply_bytes.slice(0, 53)
		short_packet.encode_u32(FLOOR_BODY_LENGTH_OFFSET, 9)
		context.equal(Codec.decode(short_packet, reply_limits).code, T.Code.INVALID_PACKET, "floor reply raw short floor vector rejected")
		var excess_packet: PackedByteArray = valid_reply_bytes.duplicate()
		excess_packet.append_array(PackedByteArray([1, 0, 0, 0]))
		excess_packet.encode_u32(FLOOR_BODY_LENGTH_OFFSET, 17)
		context.equal(Codec.decode(excess_packet, reply_limits).code, T.Code.INVALID_PACKET, "floor reply raw excess floor entry rejected")
		for wrong_count: int in [0, 1, 3]:
			var body: PackedByteArray = PackedByteArray()
			body.resize(5 + 4 * wrong_count)
			body.encode_u32(0, 7)
			body[4] = wrong_count
			for slot: int in range(wrong_count):
				body.encode_u32(5 + 4 * slot, slot + 1)
			var packet: PackedByteArray = valid_reply_bytes.slice(0, FLOOR_BODY_OFFSET)
			packet.encode_u32(FLOOR_BODY_LENGTH_OFFSET, body.size())
			packet.append_array(body)
			context.equal(Codec.decode(packet, reply_limits).code, T.Code.INVALID_PACKET, "well-formed %d-entry floor reply rejected by exact roster count" % wrong_count)
		var negative_frame_packet: PackedByteArray = valid_reply_bytes.duplicate()
		negative_frame_packet.encode_u32(FLOOR_FLOORS_OFFSET, 4294967294)
		context.equal(Codec.decode(negative_frame_packet, reply_limits).code, T.Code.INVALID_PACKET, "floor reply raw negative frame rejected")
		var min_frame_packet: PackedByteArray = valid_reply_bytes.duplicate()
		min_frame_packet.encode_u32(FLOOR_FLOORS_OFFSET + 4, 2147483648)
		context.equal(Codec.decode(min_frame_packet, reply_limits).code, T.Code.INVALID_PACKET, "floor reply raw minimum i32 frame rejected")
		context.equal(Codec.decode(valid_reply_bytes.slice(0, valid_reply_bytes.size() - 1), reply_limits).code, T.Code.INVALID_PACKET, "floor reply missing last byte rejected")
		var trailing_reply: PackedByteArray = valid_reply_bytes.duplicate()
		trailing_reply.append(0)
		context.equal(Codec.decode(trailing_reply, reply_limits).code, T.Code.INVALID_PACKET, "floor reply trailing byte rejected")

	var response_sink: Sink = Sink.new()
	var response_endpoint: E = _ready(response_sink)
	var response_before: Dictionary = response_endpoint.status()
	var floor_request_bytes: PackedByteArray = Codec.encode(_floor_request(7), request_limits).bytes
	var floor_reply_bytes: PackedByteArray = Codec.encode(_floor_reply(7, PackedInt32Array([-1, 2147483647])), reply_limits).bytes
	context.equal(floor_reply_bytes.size(), 57, "floor reply refusal fixture encodes")
	context.equal(response_endpoint.receive(floor_request_bytes, _id(2), 0), I.Code.INVALID_ARGUMENT, "floor request earlier clock rejected before kind refusal")
	context.equal(response_endpoint.receive(floor_request_bytes, _id(2), 1), I.Code.UNSUPPORTED_KIND, "floor request same clock allowed and refused")
	var now_index: int = 2
	for packet_row: Dictionary in [{ "label": "floor request", "packet": floor_request_bytes }, { "label": "floor reply", "packet": floor_reply_bytes }]:
		var packet_bytes: PackedByteArray = packet_row.packet
		var refused_label: String = packet_row.label + " refused as unsupported in running disabled endpoint"
		context.equal(response_endpoint.receive(packet_bytes, _id(2), now_index), I.Code.UNSUPPORTED_KIND, refused_label)
		_assert_preserved(context, response_endpoint, response_sink, response_before, packet_row.label + " refusal preserves status, queues and sink")
		now_index += 1
	var dispatch_rows: Array[Dictionary] = [
		{ "label": "floor request", "message": _floor_request(3) },
		{ "label": "floor reply", "message": _floor_reply(3, PackedInt32Array([-1, 2147483647])) },
	]
	for base_row: Dictionary in dispatch_rows:
		var base_label: String = base_row.label
		var base_message: T.Message = base_row.message
		context.equal(response_endpoint.receive(_encode(base_message), _id(3), now_index), I.Code.WRONG_SOURCE, base_label + " wrong attributed sender beats kind refusal")
		now_index += 1
		var foreign_sender: T.Message = _floor_message(base_message.kind, 3, base_message.floors)
		foreign_sender.sender_id = _id(3)
		context.equal(response_endpoint.receive(_encode(foreign_sender), _id(2), now_index), I.Code.WRONG_SOURCE, base_label + " foreign header sender beats kind refusal")
		now_index += 1
		var foreign_session: T.Message = _floor_message(base_message.kind, 3, base_message.floors)
		foreign_session.session_id = _id(8, 16)
		context.equal(response_endpoint.receive(_encode(foreign_session), _id(2), now_index), I.Code.WRONG_SOURCE, base_label + " foreign session beats kind refusal")
		now_index += 1
		var zero_connection: T.Message = _floor_message(base_message.kind, 3, base_message.floors)
		zero_connection.connection_id = _id(0)
		context.equal(response_endpoint.receive(_encode(zero_connection), _id(2), now_index), I.Code.WRONG_CONNECTION, base_label + " zero connection beats kind refusal")
		now_index += 1
		var bound_connection: T.Message = _floor_message(base_message.kind, 3, base_message.floors)
		bound_connection.connection_id = _id(21)
		context.equal(
			response_endpoint.receive(_encode(bound_connection), _id(2), now_index),
			I.Code.WRONG_CONNECTION,
			base_label + " bound connection mismatch beats kind refusal",
		)
		now_index += 1
	_assert_preserved(context, response_endpoint, response_sink, response_before, "floor precedence refusals preserve running disabled state")
	var trailing_floor_request: PackedByteArray = floor_request_bytes.duplicate()
	trailing_floor_request.append(0)
	var bad_count_reply: PackedByteArray = PackedByteArray()
	var negative_reply: PackedByteArray = PackedByteArray()
	if floor_reply_bytes.size() == 57:
		bad_count_reply = floor_reply_bytes.duplicate()
		bad_count_reply[FLOOR_COUNT_OFFSET] = 1
		negative_reply = floor_reply_bytes.duplicate()
		negative_reply.encode_u32(FLOOR_FLOORS_OFFSET, 4294967294)
	for malformed_row: Dictionary in [
		{ "label": "truncated floor request", "packet": floor_request_bytes.slice(0, 47) },
		{ "label": "trailing floor request byte", "packet": trailing_floor_request },
		{ "label": "floor reply wrong roster count", "packet": bad_count_reply },
		{ "label": "floor reply negative frame", "packet": negative_reply },
	]:
		var malformed_packet: PackedByteArray = malformed_row.packet
		context.equal(response_endpoint.receive(malformed_packet, _id(2), now_index), I.Code.INVALID_PACKET, malformed_row.label + " rejected before kind refusal")
		now_index += 1
	_assert_preserved(context, response_endpoint, response_sink, response_before, "malformed floor packets preserve running disabled state")
	context.equal(response_endpoint.submit(0, PackedByteArray([9]), _statuses(), now_index), I.Code.OK, "follow-up input queued before ACK")
	now_index += 1
	context.equal(response_endpoint.drain_outbox().size(), 1, "follow-up input sends one packet")
	context.equal(response_endpoint.drain_transitions().size(), 1, "follow-up input records one transition")
	context.equal(response_endpoint.receive(_ack_packet(0), _id(2), now_index), I.Code.OK, "connected INPUT_ACK remains admissible after floor refusals")
	context.equal(response_endpoint.status().last_acked_frame, 0, "connected follow-up ACK releases the sent frame")
	context.equal(response_endpoint.status().pending_frames, 0, "connected follow-up ACK drains pending input")
	context.equal(response_endpoint.status().state, "running", "connected follow-up keeps running state")
	context.equal(response_endpoint.drain_outbox(), [], "connected follow-up emits no packet without pending output")

	var init_sink: Sink = Sink.new()
	var init_endpoint: E = E.new()
	var init_handshake: H.Options = H.Options.new()
	init_handshake.roundtrips = 1
	context.equal(init_endpoint.configure(_local(1), _id(2), init_handshake, I.Options.new(), init_sink.accept), I.Code.OK, "initializing disabled fixture configures")
	context.equal(init_endpoint.status().state, "initializing", "initializing disabled fixture state")
	var init_before: Dictionary = init_endpoint.status()
	context.equal(init_endpoint.receive(floor_request_bytes, _id(2), 1), I.Code.UNSUPPORTED_KIND, "initializing disabled floor request refused before state branch")
	context.equal(init_endpoint.receive(floor_reply_bytes, _id(2), 1), I.Code.UNSUPPORTED_KIND, "initializing disabled floor reply refused before state branch")
	_assert_preserved(context, init_endpoint, init_sink, init_before, "initializing disabled floor refusals preserve state")
	var init_zero: T.Message = _floor_request(1)
	init_zero.connection_id = _id(0)
	context.equal(init_endpoint.receive(_encode(init_zero), _id(2), 1), I.Code.WRONG_CONNECTION, "initializing disabled zero connection beats kind refusal")
	_assert_preserved(context, init_endpoint, init_sink, init_before, "initializing disabled zero connection preserves state")

	var disabled_sync_sink: Sink = Sink.new()
	var disabled_sync: E = E.new()
	disabled_sync.configure(_local(1), _id(2), init_handshake, I.Options.new(), disabled_sync_sink.accept)
	context.equal(disabled_sync.begin(0, _id(1, 16)), I.Code.OK, "synchronizing disabled fixture begins")
	context.equal(disabled_sync.status().state, "synchronizing", "synchronizing disabled fixture state")
	disabled_sync.drain_outbox()
	disabled_sync.drain_events()
	disabled_sync.drain_transitions()
	var disabled_sync_before: Dictionary = disabled_sync.status()
	context.equal(disabled_sync.receive(floor_request_bytes, _id(2), 1), I.Code.UNSUPPORTED_KIND, "synchronizing disabled floor request refused before discard")
	context.equal(disabled_sync.receive(floor_reply_bytes, _id(2), 1), I.Code.UNSUPPORTED_KIND, "synchronizing disabled floor reply refused before discard")
	_assert_preserved(context, disabled_sync, disabled_sync_sink, disabled_sync_before, "synchronizing disabled floor refusals preserve state")

	var term_sink: Sink = Sink.new()
	term_sink.fail_frame = 0
	var term_endpoint: E = _ready(term_sink)
	context.equal(term_endpoint.receive(_encode(_input(0, PackedByteArray([1]), -1)), _id(2), 2), I.Code.INPUT_FAILED, "terminated disabled fixture fails input")
	term_endpoint.drain_outbox()
	term_endpoint.drain_events()
	term_endpoint.drain_transitions()
	context.equal(term_endpoint.status().state, "terminated", "terminated disabled fixture state")
	var term_before: Dictionary = term_endpoint.status()
	context.equal(term_endpoint.receive(floor_request_bytes, _id(2), 3), I.Code.TERMINATED, "terminated disabled floor request gate")
	context.equal(term_endpoint.receive(floor_reply_bytes, _id(2), 4), I.Code.TERMINATED, "terminated disabled floor reply gate")
	_assert_preserved(context, term_endpoint, term_sink, term_before, "terminated disabled floor gate preserves state", 1)

	var lifecycle_init_sink: Sink = Sink.new()
	var lifecycle_init: E = E.new()
	context.equal(
		lifecycle_init.configure(_local(1), _id(2), init_handshake, I.Options.new(), lifecycle_init_sink.accept, L.Options.new()),
		I.Code.OK,
		"lifecycle initializing fixture configures",
	)
	context.equal(lifecycle_init.status().state, "initializing", "lifecycle initializing fixture state")
	var life_init_before: Dictionary = lifecycle_init.status()
	context.equal(lifecycle_init.receive(floor_request_bytes, _id(2), 1), I.Code.WRONG_STATE, "lifecycle initializing floor request rejected wrong state")
	context.equal(lifecycle_init.receive(floor_reply_bytes, _id(2), 1), I.Code.WRONG_STATE, "lifecycle initializing floor reply rejected wrong state")
	_assert_preserved(context, lifecycle_init, lifecycle_init_sink, life_init_before, "lifecycle initializing floor refusals preserve state")

	var lifecycle_sync_sink: Sink = Sink.new()
	var lifecycle_sync: E = E.new()
	lifecycle_sync.configure(_local(1), _id(2), init_handshake, I.Options.new(), lifecycle_sync_sink.accept, L.Options.new())
	context.equal(lifecycle_sync.begin(0, _id(1, 16)), I.Code.OK, "lifecycle synchronizing fixture begins")
	context.equal(lifecycle_sync.status().state, "synchronizing", "lifecycle synchronizing fixture state")
	lifecycle_sync.drain_outbox()
	lifecycle_sync.drain_events()
	lifecycle_sync.drain_transitions()
	var life_sync_before: Dictionary = lifecycle_sync.status()
	context.equal(lifecycle_sync.receive(floor_request_bytes, _id(2), 1), I.Code.OK, "lifecycle synchronizing floor request discarded OK")
	context.equal(lifecycle_sync.receive(floor_reply_bytes, _id(2), 1), I.Code.OK, "lifecycle synchronizing floor reply discarded OK")
	_assert_preserved(context, lifecycle_sync, lifecycle_sync_sink, life_sync_before, "lifecycle synchronizing floor discard preserves state")
	context.equal(lifecycle_sync.receive(bad_count_reply, _id(2), 1), I.Code.INVALID_PACKET, "lifecycle synchronizing malformed floor reply rejected")
	_assert_preserved(context, lifecycle_sync, lifecycle_sync_sink, life_sync_before, "lifecycle synchronizing malformed floor preserves state")

	var lifecycle_mismatch_sink: Sink = Sink.new()
	var lifecycle_mismatch: E = E.new()
	lifecycle_mismatch.configure(_local(1), _id(2), init_handshake, I.Options.new(), lifecycle_mismatch_sink.accept, L.Options.new())
	context.equal(lifecycle_mismatch.begin(0, _id(1, 16)), I.Code.OK, "lifecycle mismatch fixture begins")
	var mismatch_reply: T.Message = _local(2)
	mismatch_reply.kind = T.Kind.SYNC_REPLY
	mismatch_reply.token = _id(1, 16)
	mismatch_reply.config.fps = 30
	context.equal(lifecycle_mismatch.receive(_encode(mismatch_reply, 2), _id(2), 1), I.Code.OK, "incompatible reply admitted")
	context.equal(lifecycle_mismatch.status().handshake.mismatch.get("field", ""), "fps", "sticky mismatch field recorded")
	context.equal(lifecycle_mismatch.status().state, "synchronizing", "mismatched handshake remains synchronizing")
	lifecycle_mismatch.drain_outbox()
	lifecycle_mismatch.drain_events()
	lifecycle_mismatch.drain_transitions()
	var life_mismatch_before: Dictionary = lifecycle_mismatch.status()
	context.equal(lifecycle_mismatch.receive(floor_request_bytes, _id(2), 2), I.Code.WRONG_STATE, "lifecycle mismatched synchronizing floor request rejected")
	context.equal(lifecycle_mismatch.receive(floor_reply_bytes, _id(2), 2), I.Code.WRONG_STATE, "lifecycle mismatched synchronizing floor reply rejected")
	_assert_preserved(context, lifecycle_mismatch, lifecycle_mismatch_sink, life_mismatch_before, "lifecycle mismatched synchronizing floor refusal preserves state")

	var interrupted_options: L.Options = L.Options.new()
	interrupted_options.quality_report_interval_us = 1000000
	interrupted_options.keepalive_interval_us = 200000
	var interrupted_sink: Sink = Sink.new()
	var interrupted: E = _ready(interrupted_sink, null, [], 0, 65536, 65536, -1, 0, interrupted_options)
	context.equal(interrupted.poll(500002), I.Code.OK, "interrupted fixture poll crosses notify threshold")
	interrupted.drain_outbox()
	interrupted.drain_events()
	interrupted.drain_transitions()
	context.equal(interrupted.status().interrupted, true, "interrupted fixture marks liveness interrupted")
	context.equal(interrupted.status().state, "running", "interrupted fixture remains running")
	var interrupted_before: Dictionary = interrupted.status()
	context.equal(interrupted.receive(floor_request_bytes, _id(2), 600000), I.Code.UNSUPPORTED_KIND, "running lifecycle floor request refused")
	_assert_preserved(context, interrupted, interrupted_sink, interrupted_before, "floor request refusal preserves every status field, clock, queue and sink")
	context.equal(interrupted.receive(floor_reply_bytes, _id(2), 600001), I.Code.UNSUPPORTED_KIND, "running lifecycle floor reply refused")
	_assert_preserved(context, interrupted, interrupted_sink, interrupted_before, "floor reply refusal preserves liveness, interruption, clock, queue and sink")
	var keepalive: T.Message = _local(2)
	keepalive.kind = T.Kind.KEEP_ALIVE
	var keepalive_bytes: PackedByteArray = _encode(keepalive, 2)
	context.equal(interrupted.receive(keepalive_bytes, _id(2), 600002), I.Code.OK, "keepalive after floor refusal accepted")
	context.equal(interrupted.status().last_recv_us, 600002, "keepalive refreshes liveness clock")
	context.equal(interrupted.status().interrupted, false, "keepalive clears interrupted state")
	context.equal(interrupted.drain_events(), [{ "kind": "network_resumed" }], "keepalive emits one network_resumed")
	context.equal(interrupted.receive(keepalive_bytes, _id(2), 600003), I.Code.OK, "second keepalive accepted")
	context.equal(interrupted.drain_events(), [], "second keepalive emits no extra resume")

	var lifecycle_term_sink: Sink = Sink.new()
	var lifecycle_term: E = _ready(lifecycle_term_sink, null, [], 0, 65536, 65536, -1, 0, L.Options.new())
	context.equal(lifecycle_term.close(2, 0), I.Code.OK, "lifecycle terminated fixture closes")
	context.equal(lifecycle_term.status().state, "terminated", "lifecycle terminated fixture state")
	lifecycle_term.drain_outbox()
	lifecycle_term.drain_events()
	lifecycle_term.drain_transitions()
	var life_term_before: Dictionary = lifecycle_term.status()
	context.equal(lifecycle_term.receive(floor_request_bytes, _id(2), 3), I.Code.TERMINATED, "terminated lifecycle floor request rejected")
	context.equal(lifecycle_term.receive(floor_reply_bytes, _id(2), 4), I.Code.TERMINATED, "terminated lifecycle floor reply rejected")
	_assert_preserved(context, lifecycle_term, lifecycle_term_sink, life_term_before, "terminated lifecycle floor gate preserves state")

	var cadence_options: L.Options = L.Options.new()
	cadence_options.quality_report_interval_us = 1000000
	cadence_options.keepalive_interval_us = 200000
	cadence_options.disconnect_notify_us = 10000000
	cadence_options.disconnect_timeout_us = 10000000
	var cadence_sink: Sink = Sink.new()
	var cadence: E = _ready(cadence_sink, null, [], 0, 65536, 65536, -1, 0, cadence_options)
	var emitted_kinds: Array[int] = []
	for poll_time: int in [200001, 400002, 1000001]:
		context.equal(cadence.poll(poll_time), I.Code.OK, "floor-free cadence poll %d succeeds" % poll_time)
		for packet: PackedByteArray in cadence.drain_outbox():
			var decoded_packet: T.Result = Codec.decode(packet, _limits(2))
			context.equal(decoded_packet.code, T.Code.OK, "floor-free cadence packet at %d decodes" % poll_time)
			if decoded_packet.code == T.Code.OK:
				emitted_kinds.append(decoded_packet.message.kind)
				context.equal(
					decoded_packet.message.kind == T.Kind.FLOOR_REQUEST or decoded_packet.message.kind == T.Kind.FLOOR_REPLY,
					false,
					"floor-free cadence packet at %d is never a floor kind" % poll_time,
				)
	context.equal(emitted_kinds, [T.Kind.KEEP_ALIVE, T.Kind.KEEP_ALIVE, T.Kind.QUALITY_REPORT], "repeated polls emit only keepalive and quality kinds")
	context.equal(cadence_sink.calls, 0, "floor-free cadence never calls retention sink")
	var cadence_status: Dictionary = cadence.status()
	for floor_key: String in [
		"round_floor",
		"floor_request_seq",
		"floor_reply_seq",
		"floor_prune_seq",
		"floor_request_needed",
		"last_floor_request_time",
		"pending_floor_request",
		"floor_round_was_running",
	]:
		context.equal(cadence_status.has(floor_key), false, "status lacks pinned floor-round key " + floor_key)
	for method_name: String in [
		"set_floor_request_needed",
		"detect_prune_transition",
		"send_floor_request",
		"on_floor_request",
		"has_pending_floor_request",
		"take_pending_floor_request",
		"send_floor_reply",
		"on_floor_reply",
		"round_floor",
		"floor_round_is_fresh",
		"floor_round_diagnostic",
		"reset_floor_freshness",
		"check_floor_round_invariants",
		"set_round_floor_for_tests",
	]:
		context.equal(cadence.has_method(method_name), false, "endpoint lacks pinned floor-round method " + method_name)
	context.state(0, JSON.stringify(cadence.status()).to_utf8_buffer())


# Value: protects=checksum wire, endpoint admission and tracker retention; fails_when=those checks drift; why_new=first checksum audit; seam=none
func _checksum_report_retention(context: RefCounted) -> void:
	var checksum: PackedByteArray = PackedByteArray([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15])
	var checksum_b: PackedByteArray = checksum.duplicate()
	checksum_b[0] = 255
	var short_checksum: PackedByteArray = checksum.slice(0, 15)
	_checksum_wire_checks(context, checksum)
	_checksum_endpoint_checks(context, checksum, checksum_b, short_checksum)
	_checksum_tracker_checks(context, checksum, checksum_b, short_checksum)


func _checksum_wire_checks(context: RefCounted, checksum: PackedByteArray) -> void:
	var limits: T.Limits = _limits(2)

	var expected_frames: Array[Dictionary] = [
		{ "frame": 0, "bytes": PackedByteArray([0, 0, 0, 0]) },
		{ "frame": 1, "bytes": PackedByteArray([1, 0, 0, 0]) },
		{ "frame": 305419896, "bytes": PackedByteArray([120, 86, 52, 18]) },
		{ "frame": 2147483647, "bytes": PackedByteArray([255, 255, 255, 127]) },
	]
	for row: Dictionary in expected_frames:
		var frame: int = row.frame
		var expected_frame_bytes: PackedByteArray = row.bytes
		var encoded: T.Result = Codec.encode(_checksum_message(frame, checksum), limits)
		context.equal(encoded.code, T.Code.OK, "checksum frame %d encodes" % frame)
		if encoded.code != T.Code.OK:
			continue
		context.equal(
			{ "size": encoded.bytes.size(), "body_length": encoded.bytes.decode_u32(CHECKSUM_BODY_LENGTH_OFFSET), "kind": encoded.bytes[CHECKSUM_KIND_OFFSET] },
			{ "size": 64, "body_length": 20, "kind": T.Kind.CHECKSUM_REPORT },
			"checksum frame %d local wire shape" % frame,
		)
		context.equal(encoded.bytes.slice(CHECKSUM_FRAME_OFFSET, CHECKSUM_BYTES_OFFSET), expected_frame_bytes, "checksum frame %d little-endian i32" % frame)
		context.equal(encoded.bytes.slice(CHECKSUM_BYTES_OFFSET), checksum, "checksum frame %d checksum bytes at 48..64" % frame)
		var decoded: T.Result = Codec.decode(encoded.bytes, limits)
		context.equal(decoded.code, T.Code.OK, "checksum frame %d decodes" % frame)
		if decoded.code == T.Code.OK:
			context.equal(
				{ "kind": decoded.message.kind, "frame": decoded.message.frame, "checksum": decoded.message.checksum },
				{ "kind": T.Kind.CHECKSUM_REPORT, "frame": frame, "checksum": checksum },
				"checksum frame %d round-trips fields" % frame,
			)
	var message_properties: Array[String] = []
	for property: Dictionary in _checksum_message(1, checksum).get_property_list():
		message_properties.append(property.name)
	context.equal("basis_token" in message_properties, false, "local checksum message has no basis token member")
	for bad_frame: int in [-1, -2, 2147483648, 4294967295]:
		context.equal(Codec.encode(_checksum_message(bad_frame, checksum), limits).code, T.Code.INVALID_MESSAGE, "checksum frame %d rejected at encode" % bad_frame)
	for width: int in [0, 15, 17]:
		var wrong_checksum: PackedByteArray = checksum.duplicate()
		wrong_checksum.resize(width)
		context.equal(Codec.encode(_checksum_message(1, wrong_checksum), limits).code, T.Code.INVALID_MESSAGE, "checksum width %d rejected at encode" % width)
	var canonical: PackedByteArray = Codec.encode(_checksum_message(305419896, checksum), limits).bytes
	for raw_frame: int in [4294967295, 4294967294, 2147483648]:
		var mutated_frame: PackedByteArray = canonical.duplicate()
		mutated_frame.encode_u32(CHECKSUM_FRAME_OFFSET, raw_frame)
		context.equal(Codec.decode(mutated_frame, limits).code, T.Code.INVALID_PACKET, "checksum raw frame %d rejected" % raw_frame)
	for size: int in [63, 48, 44, 43]:
		context.equal(Codec.decode(canonical.slice(0, size), limits).code, T.Code.INVALID_PACKET, "checksum truncation to %d bytes rejected" % size)
	var trailing: PackedByteArray = canonical.duplicate()
	trailing.append(0)
	context.equal(Codec.decode(trailing, limits).code, T.Code.INVALID_PACKET, "checksum trailing byte rejected")
	var short_envelope: PackedByteArray = canonical.slice(0, 63)
	short_envelope.encode_u32(CHECKSUM_BODY_LENGTH_OFFSET, 19)
	context.equal(Codec.decode(short_envelope, limits).code, T.Code.INVALID_PACKET, "checksum 63-byte packet declaring 19-byte body rejected")
	var long_envelope: PackedByteArray = canonical.duplicate()
	long_envelope.append(0)
	long_envelope.encode_u32(CHECKSUM_BODY_LENGTH_OFFSET, 21)
	context.equal(Codec.decode(long_envelope, limits).code, T.Code.INVALID_PACKET, "checksum 65-byte packet declaring 21-byte body rejected")
	var cap_limits: T.Limits = _limits(2)
	cap_limits.max_packet_bytes = 63
	context.equal(Codec.encode(_checksum_message(1, checksum), cap_limits).code, T.Code.LIMIT_EXCEEDED, "checksum encode at 63-byte cap rejected")
	context.equal(Codec.decode(canonical, cap_limits).code, T.Code.LIMIT_EXCEEDED, "checksum decode at 63-byte cap rejected")
	cap_limits.max_packet_bytes = 64
	context.equal(Codec.encode(_checksum_message(1, checksum), cap_limits).code, T.Code.OK, "checksum encode at 64-byte cap accepted")
	context.equal(Codec.decode(canonical, cap_limits).code, T.Code.OK, "checksum decode at 64-byte cap accepted")
	for pattern_value: int in [0, 255]:
		var pattern: PackedByteArray = _checksum_pattern(pattern_value)
		var pattern_message: T.Message = _checksum_message(305419896, pattern)
		var pattern_encoded: T.Result = Codec.encode(pattern_message, limits)
		context.equal(pattern_encoded.code, T.Code.OK, "checksum pattern %d encodes" % pattern_value)
		pattern_message.checksum.fill(7)
		context.equal(pattern_encoded.bytes.slice(CHECKSUM_BYTES_OFFSET), pattern, "checksum pattern %d owned after input mutation" % pattern_value)
		var pattern_decoded: T.Result = Codec.decode(pattern_encoded.bytes, limits)
		context.equal(pattern_decoded.code, T.Code.OK, "checksum pattern %d decodes" % pattern_value)
		if pattern_decoded.code == T.Code.OK:
			var second_decoded: T.Result = Codec.decode(pattern_encoded.bytes, limits)
			pattern_encoded.bytes.fill(7)
			context.equal(pattern_decoded.message.checksum, pattern, "checksum pattern %d owns decoded packet" % pattern_value)
			pattern_decoded.message.checksum.fill(9)
			context.equal(second_decoded.message.checksum, pattern, "checksum pattern %d decodes share no buffer" % pattern_value)


func _checksum_endpoint_checks(context: RefCounted, checksum: PackedByteArray, checksum_b: PackedByteArray, short_checksum: PackedByteArray) -> void:
	var limits: T.Limits = _limits(2)
	var unconfigured: E = E.new()
	context.equal(unconfigured.send_checksum(0, checksum, 0), I.Code.WRONG_STATE, "unconfigured endpoint refuses checksum send")
	context.equal(unconfigured.status(), { }, "unconfigured endpoint status stays empty")
	var disabled_send_sink: Sink = Sink.new()
	var disabled_send: E = _ready(disabled_send_sink)
	var disabled_send_before: Dictionary = disabled_send.status()
	context.equal(disabled_send.send_checksum(0, checksum, 2), I.Code.WRONG_STATE, "lifecycle-disabled running checksum send refused")
	_assert_preserved(context, disabled_send, disabled_send_sink, disabled_send_before, "lifecycle-disabled checksum send refusal preserves state")
	var init_handshake: H.Options = H.Options.new()
	init_handshake.roundtrips = 1
	var send_init_sink: Sink = Sink.new()
	var send_init: E = E.new()
	context.equal(
		send_init.configure(_local(1), _id(2), init_handshake, I.Options.new(), send_init_sink.accept, L.Options.new()),
		I.Code.OK,
		"lifecycle checksum initializing fixture configures",
	)
	var send_init_before: Dictionary = send_init.status()
	context.equal(send_init.send_checksum(0, checksum, 0), I.Code.WRONG_STATE, "lifecycle initializing checksum send refused")
	_assert_preserved(context, send_init, send_init_sink, send_init_before, "lifecycle initializing checksum send refusal preserves state")
	var send_sync_sink: Sink = Sink.new()
	var send_sync: E = E.new()
	send_sync.configure(_local(1), _id(2), init_handshake, I.Options.new(), send_sync_sink.accept, L.Options.new())
	context.equal(send_sync.begin(0, _id(1, 16)), I.Code.OK, "lifecycle checksum synchronizing send fixture begins")
	context.equal(send_sync.status().state, "synchronizing", "lifecycle checksum synchronizing send fixture state")
	send_sync.drain_outbox()
	send_sync.drain_events()
	send_sync.drain_transitions()
	var send_sync_before: Dictionary = send_sync.status()
	context.equal(send_sync.send_checksum(0, checksum, 1), I.Code.WRONG_STATE, "lifecycle synchronizing checksum send refused")
	_assert_preserved(context, send_sync, send_sync_sink, send_sync_before, "lifecycle synchronizing checksum send refusal preserves state")
	var send_term_sink: Sink = Sink.new()
	var send_term: E = _ready(send_term_sink, null, [], 0, 65536, 65536, -1, 0, L.Options.new())
	context.equal(send_term.close(2, 0), I.Code.OK, "lifecycle checksum terminated send fixture closes")
	send_term.drain_outbox()
	send_term.drain_events()
	send_term.drain_transitions()
	context.equal(send_term.status().state, "terminated", "lifecycle checksum terminated send fixture state")
	var send_term_before: Dictionary = send_term.status()
	context.equal(send_term.send_checksum(0, checksum, 3), I.Code.TERMINATED, "terminated lifecycle checksum send rejected")
	_assert_preserved(context, send_term, send_term_sink, send_term_before, "terminated lifecycle checksum send preserves state")

	var reject_sink: Sink = Sink.new()
	var reject: E = _ready(reject_sink, null, [], 0, 65536, 65536, -1, 0, L.Options.new())
	var reject_before: Dictionary = reject.status()
	context.equal(reject.send_checksum(0, checksum, 1.5), I.Code.INVALID_ARGUMENT, "checksum send rejects float clock")
	context.equal(reject.send_checksum(0, checksum, 0), I.Code.INVALID_ARGUMENT, "checksum send rejects rewound clock")
	var invalid_frames: Array = [true, 1.0, "0", -1, -2, 2147483648]
	for index: int in range(invalid_frames.size()):
		var bad_frame: Variant = invalid_frames[index]
		context.equal(reject.send_checksum(bad_frame, checksum, 2 + index), I.Code.INVALID_ARGUMENT, "checksum send rejects invalid frame %d" % index)
	var wide_checksum: PackedByteArray = checksum.duplicate()
	wide_checksum.append(0)
	var invalid_checksums: Array = ["checksum", [0], null, PackedByteArray(), short_checksum, wide_checksum]
	for index: int in range(invalid_checksums.size()):
		var bad_checksum: Variant = invalid_checksums[index]
		context.equal(reject.send_checksum(0, bad_checksum, 8 + index), I.Code.INVALID_ARGUMENT, "checksum send rejects invalid checksum %d" % index)
	_assert_preserved(context, reject, reject_sink, reject_before, "checksum send argument refusals preserve state, queues and sink")

	var run_sink: Sink = Sink.new()
	var run_endpoint: E = _ready(run_sink, null, [], 0, 65536, 65536, -1, 0, L.Options.new())
	for row: Dictionary in [{ "frame": 0, "now": 2 }, { "frame": 3, "now": 3 }, { "frame": 2147483647, "now": 4 }]:
		var send_frame: int = row.frame
		var send_now: int = row.now
		var local_checksum: PackedByteArray = checksum.duplicate()
		var send_code: int = run_endpoint.send_checksum(send_frame, local_checksum, send_now)
		local_checksum.fill(7)
		var packets: Array[PackedByteArray] = run_endpoint.drain_outbox()
		var status_after: Dictionary = run_endpoint.status()
		var decoded_fields: Dictionary = { }
		if packets.size() == 1:
			var decoded_result: T.Result = Codec.decode(packets[0], limits)
			if decoded_result.code == T.Code.OK:
				decoded_fields = { "kind": decoded_result.message.kind, "frame": decoded_result.message.frame, "checksum": decoded_result.message.checksum }
		context.equal(
			{
				"code": send_code,
				"packets": packets,
				"message": decoded_fields,
				"now_us": status_after.now_us,
				"last_send_us": status_after.last_send_us,
				"last_recv_us": status_after.last_recv_us,
				"events": run_endpoint.drain_events(),
				"transitions": run_endpoint.drain_transitions(),
			},
			{
				"code": I.Code.OK,
				"packets": [_checksum_bytes(send_frame, checksum, 1)],
				"message": { "kind": T.Kind.CHECKSUM_REPORT, "frame": send_frame, "checksum": checksum },
				"now_us": send_now,
				"last_send_us": send_now,
				"last_recv_us": 1,
				"events": [],
				"transitions": [],
			},
			"checksum send frame %d refreshes send clock and queues one packet" % send_frame,
		)
	context.equal(run_sink.calls, 0, "checksum reports never invoke retention sink")

	var cap_sink: Sink = Sink.new()
	var cap_options: I.Options = I.Options.new()
	cap_options.max_outbox = 1
	var cap_endpoint: E = _ready(cap_sink, cap_options, [], 0, 65536, 65536, -1, 0, L.Options.new())
	var first_code: int = cap_endpoint.send_checksum(0, checksum, 2)
	var filled_status: Dictionary = cap_endpoint.status()
	context.equal(first_code, I.Code.OK, "outbox cap fixture queues first checksum report")
	var blocked_code: int = cap_endpoint.send_checksum(3, checksum, 3)
	var pending_packets: Array[PackedByteArray] = cap_endpoint.drain_outbox()
	var blocked_events: Array[Dictionary] = cap_endpoint.drain_events()
	var blocked_transitions: Array[Dictionary] = cap_endpoint.drain_transitions()
	var blocked_status: Dictionary = cap_endpoint.status()
	context.equal(
		{ "code": blocked_code, "status_preserved": blocked_status == filled_status, "pending": pending_packets, "events": blocked_events, "transitions": blocked_transitions },
		{ "code": I.Code.BACKPRESSURE, "status_preserved": true, "pending": [_checksum_bytes(0, checksum, 1)], "events": [], "transitions": [] },
		"outbox cap refusal preserves status and pending checksum packet",
	)
	var same_clock_code: int = cap_endpoint.send_checksum(3, checksum, 2)
	var same_clock_packets: Array[PackedByteArray] = cap_endpoint.drain_outbox()
	context.equal(
		{ "code": same_clock_code, "packets": same_clock_packets, "now_us": cap_endpoint.status().now_us },
		{ "code": I.Code.OK, "packets": [_checksum_bytes(3, checksum, 1)], "now_us": 2 },
		"drained outbox accepts same-clock checksum retry with new frame",
	)
	var next_clock_code: int = cap_endpoint.send_checksum(6, checksum, 4)
	var next_clock_packets: Array[PackedByteArray] = cap_endpoint.drain_outbox()
	var next_clock_status: Dictionary = cap_endpoint.status()
	context.equal(
		{ "code": next_clock_code, "packets": next_clock_packets, "now_us": next_clock_status.now_us, "last_send_us": next_clock_status.last_send_us },
		{ "code": I.Code.OK, "packets": [_checksum_bytes(6, checksum, 1)], "now_us": 4, "last_send_us": 4 },
		"drained outbox accepts next-clock checksum report",
	)
	context.equal(cap_sink.calls, 0, "checksum send cap fixture never invokes sink")

	var receive_sink: Sink = Sink.new()
	var receive_endpoint: E = _ready(receive_sink, null, [], 0, 65536, 65536, -1, 0, L.Options.new())
	var report_rows: Array[Dictionary] = [
		{ "frame": 0, "checksum": checksum, "label": "frame 0" },
		{ "frame": 17, "checksum": checksum, "label": "off-grid frame" },
		{ "frame": 2147483647, "checksum": checksum, "label": "high frame" },
		{ "frame": 17, "checksum": checksum, "label": "repeated frame" },
		{ "frame": 17, "checksum": checksum_b, "label": "conflicting same-frame" },
	]
	var receive_now: int = 2
	for row: Dictionary in report_rows:
		var report_frame: int = row.frame
		var report_checksum: PackedByteArray = row.checksum
		var report_packet: PackedByteArray = _checksum_bytes(report_frame, report_checksum)
		var before_status: Dictionary = receive_endpoint.status()
		var report_code: int = receive_endpoint.receive(report_packet, _id(2), receive_now)
		report_packet.fill(0)
		var after_status: Dictionary = receive_endpoint.status()
		context.equal(
			{
				"code": report_code,
				"now_us": after_status.now_us,
				"last_recv_us": after_status.last_recv_us,
				"last_send_us": after_status.last_send_us,
				"interrupted": after_status.interrupted,
				"events": receive_endpoint.drain_events(),
				"outbox": receive_endpoint.drain_outbox(),
				"transitions": receive_endpoint.drain_transitions(),
			},
			{
				"code": I.Code.OK,
				"now_us": receive_now,
				"last_recv_us": receive_now,
				"last_send_us": before_status.last_send_us,
				"interrupted": false,
				"events": [{ "kind": "checksum_received", "frame": report_frame, "checksum": report_checksum }],
				"outbox": [],
				"transitions": [],
			},
			"checksum receive %s emits one owned event" % row.label,
		)
		receive_now += 1
	var retention_status: Dictionary = receive_endpoint.status()
	for pinned_key: String in ["pending_checksums", "pending_checksum_basis_tokens", "pending_checksums_len"]:
		context.equal(retention_status.has(pinned_key), false, "endpoint status lacks pinned checksum retention key " + pinned_key)
	for pinned_method: String in ["pending_checksum_basis_token", "send_checksum_report"]:
		context.equal(receive_endpoint.has_method(pinned_method), false, "endpoint lacks pinned checksum method " + pinned_method)
	context.equal(receive_endpoint.has_method("send_checksum"), true, "endpoint exposes local send_checksum")
	context.equal(receive_sink.calls, 0, "checksum receives never invoke retention sink")

	var interrupted_options: L.Options = L.Options.new()
	interrupted_options.quality_report_interval_us = 1000000
	interrupted_options.keepalive_interval_us = 200000
	var interrupted_sink: Sink = Sink.new()
	var interrupted_endpoint: E = _ready(interrupted_sink, null, [], 0, 65536, 65536, -1, 0, interrupted_options)
	context.equal(interrupted_endpoint.poll(500002), I.Code.OK, "checksum interrupted fixture poll crosses notify threshold")
	interrupted_endpoint.drain_outbox()
	interrupted_endpoint.drain_events()
	interrupted_endpoint.drain_transitions()
	context.equal(interrupted_endpoint.status().interrupted, true, "checksum interrupted fixture marks interrupted")
	var interrupted_before: Dictionary = interrupted_endpoint.status()
	var resumed_code: int = interrupted_endpoint.receive(_checksum_bytes(7, checksum), _id(2), 600000)
	var resumed_status: Dictionary = interrupted_endpoint.status()
	context.equal(
		{
			"code": resumed_code,
			"interrupted": resumed_status.interrupted,
			"last_recv_us": resumed_status.last_recv_us,
			"last_send_us": resumed_status.last_send_us,
			"events": interrupted_endpoint.drain_events(),
			"outbox": interrupted_endpoint.drain_outbox(),
			"transitions": interrupted_endpoint.drain_transitions(),
		},
		{
			"code": I.Code.OK,
			"interrupted": false,
			"last_recv_us": 600000,
			"last_send_us": interrupted_before.last_send_us,
			"events": [{ "kind": "network_resumed" }, { "kind": "checksum_received", "frame": 7, "checksum": checksum }],
			"outbox": [],
			"transitions": [],
		},
		"checksum receive resumes interrupted link before emitting checksum event",
	)

	var overflow_options: I.Options = I.Options.new()
	overflow_options.max_events = 1
	var overflow_sink: Sink = Sink.new()
	var overflow_endpoint: E = _ready(overflow_sink, overflow_options, [], 0, 65536, 65536, -1, 0, L.Options.new())
	var prior_code: int = overflow_endpoint.receive(_checksum_bytes(12, checksum), _id(2), 2)
	var overflow_code: int = overflow_endpoint.receive(_checksum_bytes(24, checksum_b), _id(2), 3)
	var overflow_status: Dictionary = overflow_endpoint.status()
	context.equal(
		{
			"prior_code": prior_code,
			"code": overflow_code,
			"state": overflow_status.state,
			"events": overflow_endpoint.drain_events(),
			"outbox": overflow_endpoint.drain_outbox(),
			"transitions": overflow_endpoint.drain_transitions(),
			"sink_calls": overflow_sink.calls,
		},
		{
			"prior_code": I.Code.OK,
			"code": I.Code.BACKPRESSURE,
			"state": "terminated",
			"events": [
				{ "kind": "checksum_received", "frame": 12, "checksum": checksum },
				{ "kind": "event_capacity_exceeded", "terminal_cause": [{ "kind": "checksum_received", "frame": 24, "checksum": checksum_b }] },
			],
			"outbox": [],
			"transitions": [],
			"sink_calls": 0,
		},
		"checksum event cap overflow terminates with reserved fatal event and preserves prior event",
	)

	var precedence_sink: Sink = Sink.new()
	var precedence_endpoint: E = _ready(precedence_sink)
	var precedence_before: Dictionary = precedence_endpoint.status()
	var valid_packet: PackedByteArray = _checksum_bytes(305419896, checksum)
	context.equal(precedence_endpoint.receive(valid_packet, _id(2), 0), I.Code.INVALID_ARGUMENT, "checksum receive earlier clock rejected before kind")
	context.equal(precedence_endpoint.receive(valid_packet, "remote", 1), I.Code.INVALID_ARGUMENT, "checksum wrong attributed sender type rejected")
	context.equal(precedence_endpoint.receive(valid_packet, _id(3), 2), I.Code.WRONG_SOURCE, "checksum wrong attributed sender bytes rejected")
	context.equal(precedence_endpoint.receive(PackedByteArray([1]), _id(2), 3), I.Code.INVALID_PACKET, "malformed checksum packet rejected")
	var foreign_sender: T.Message = _checksum_message(305419896, checksum)
	foreign_sender.sender_id = _id(3)
	context.equal(precedence_endpoint.receive(_encode(foreign_sender), _id(2), 4), I.Code.WRONG_SOURCE, "checksum foreign header sender rejected")
	var foreign_session: T.Message = _checksum_message(305419896, checksum)
	foreign_session.session_id = _id(8, 16)
	context.equal(precedence_endpoint.receive(_encode(foreign_session), _id(2), 5), I.Code.WRONG_SOURCE, "checksum foreign session rejected")
	var zero_connection: T.Message = _checksum_message(305419896, checksum)
	zero_connection.connection_id = _id(0)
	context.equal(precedence_endpoint.receive(_encode(zero_connection), _id(2), 6), I.Code.WRONG_CONNECTION, "checksum zero connection rejected")
	var bound_connection: T.Message = _checksum_message(305419896, checksum)
	bound_connection.connection_id = _id(21)
	context.equal(precedence_endpoint.receive(_encode(bound_connection), _id(2), 7), I.Code.WRONG_CONNECTION, "checksum bound connection mismatch rejected")
	_assert_preserved(context, precedence_endpoint, precedence_sink, precedence_before, "checksum precedence refusals preserve state, queues and sink")
	context.equal(precedence_endpoint.receive(valid_packet, _id(2), 8), I.Code.UNSUPPORTED_KIND, "lifecycle-disabled running checksum receive refused")
	_assert_preserved(context, precedence_endpoint, precedence_sink, precedence_before, "lifecycle-disabled running checksum receive preserves state, queues and sink")

	var disabled_init_sink: Sink = Sink.new()
	var disabled_init: E = E.new()
	context.equal(
		disabled_init.configure(_local(1), _id(2), init_handshake, I.Options.new(), disabled_init_sink.accept),
		I.Code.OK,
		"disabled checksum initializing fixture configures",
	)
	context.equal(disabled_init.status().state, "initializing", "disabled checksum initializing fixture state")
	var disabled_init_before: Dictionary = disabled_init.status()
	context.equal(disabled_init.receive(valid_packet, _id(2), 1), I.Code.UNSUPPORTED_KIND, "initializing disabled checksum receive refused")
	context.equal(disabled_init.receive(_encode(zero_connection), _id(2), 1), I.Code.WRONG_CONNECTION, "initializing disabled checksum zero connection beats kind refusal")
	_assert_preserved(context, disabled_init, disabled_init_sink, disabled_init_before, "initializing disabled checksum refusals preserve state")

	var disabled_sync_sink: Sink = Sink.new()
	var disabled_sync: E = E.new()
	disabled_sync.configure(_local(1), _id(2), init_handshake, I.Options.new(), disabled_sync_sink.accept)
	context.equal(disabled_sync.begin(0, _id(1, 16)), I.Code.OK, "disabled checksum synchronizing fixture begins")
	context.equal(disabled_sync.status().state, "synchronizing", "disabled checksum synchronizing fixture state")
	disabled_sync.drain_outbox()
	disabled_sync.drain_events()
	disabled_sync.drain_transitions()
	var disabled_sync_before: Dictionary = disabled_sync.status()
	context.equal(disabled_sync.receive(valid_packet, _id(2), 1), I.Code.UNSUPPORTED_KIND, "synchronizing disabled checksum receive refused")
	context.equal(disabled_sync.receive(valid_packet.slice(0, 63), _id(2), 1), I.Code.INVALID_PACKET, "synchronizing disabled truncated checksum rejected before kind")
	_assert_preserved(context, disabled_sync, disabled_sync_sink, disabled_sync_before, "synchronizing disabled checksum refusals preserve state")

	var disabled_term_sink: Sink = Sink.new()
	disabled_term_sink.fail_frame = 0
	var disabled_term: E = _ready(disabled_term_sink)
	context.equal(disabled_term.receive(_encode(_input(0, PackedByteArray([1]))), _id(2), 2), I.Code.INPUT_FAILED, "disabled terminated checksum fixture fails input")
	disabled_term.drain_outbox()
	disabled_term.drain_events()
	disabled_term.drain_transitions()
	context.equal(disabled_term.status().state, "terminated", "disabled terminated checksum fixture state")
	var disabled_term_before: Dictionary = disabled_term.status()
	context.equal(disabled_term.receive(valid_packet, _id(2), 3), I.Code.TERMINATED, "terminated disabled checksum receive rejected")
	_assert_preserved(context, disabled_term, disabled_term_sink, disabled_term_before, "terminated disabled checksum receive preserves state", 1)

	var life_init_sink: Sink = Sink.new()
	var life_init: E = E.new()
	life_init.configure(_local(1), _id(2), init_handshake, I.Options.new(), life_init_sink.accept, L.Options.new())
	context.equal(life_init.status().state, "initializing", "lifecycle checksum initializing fixture state")
	var life_init_before: Dictionary = life_init.status()
	context.equal(life_init.receive(valid_packet, _id(2), 1), I.Code.WRONG_STATE, "lifecycle initializing checksum receive rejected")
	_assert_preserved(context, life_init, life_init_sink, life_init_before, "lifecycle initializing checksum receive preserves state")

	var life_sync_sink: Sink = Sink.new()
	var life_sync: E = E.new()
	life_sync.configure(_local(1), _id(2), init_handshake, I.Options.new(), life_sync_sink.accept, L.Options.new())
	context.equal(life_sync.begin(0, _id(1, 16)), I.Code.OK, "lifecycle checksum synchronizing fixture begins")
	life_sync.drain_outbox()
	life_sync.drain_events()
	life_sync.drain_transitions()
	var life_sync_before: Dictionary = life_sync.status()
	context.equal(life_sync.receive(valid_packet, _id(2), 1), I.Code.OK, "lifecycle synchronizing checksum receive discarded OK")
	_assert_preserved(context, life_sync, life_sync_sink, life_sync_before, "lifecycle synchronizing checksum discard preserves liveness, clock and queues")
	context.equal(life_sync.receive(valid_packet.slice(0, 63), _id(2), 2), I.Code.INVALID_PACKET, "lifecycle synchronizing truncated checksum rejected")
	_assert_preserved(context, life_sync, life_sync_sink, life_sync_before, "lifecycle synchronizing malformed checksum preserves state")

	var mismatch_sink: Sink = Sink.new()
	var mismatch: E = E.new()
	mismatch.configure(_local(1), _id(2), init_handshake, I.Options.new(), mismatch_sink.accept, L.Options.new())
	context.equal(mismatch.begin(0, _id(1, 16)), I.Code.OK, "lifecycle checksum mismatch fixture begins")
	var mismatch_reply: T.Message = _local(2)
	mismatch_reply.kind = T.Kind.SYNC_REPLY
	mismatch_reply.token = _id(1, 16)
	mismatch_reply.config.fps = 30
	context.equal(mismatch.receive(_encode(mismatch_reply, 2), _id(2), 1), I.Code.OK, "checksum lifecycle mismatch reply admitted")
	context.equal(mismatch.status().handshake.mismatch.get("field", ""), "fps", "checksum lifecycle sticky mismatch recorded")
	mismatch.drain_outbox()
	mismatch.drain_events()
	mismatch.drain_transitions()
	context.equal(mismatch.status().state, "synchronizing", "checksum lifecycle mismatch remains synchronizing")
	var mismatch_before: Dictionary = mismatch.status()
	context.equal(mismatch.receive(valid_packet, _id(2), 2), I.Code.WRONG_STATE, "lifecycle mismatched synchronizing checksum rejected")
	_assert_preserved(context, mismatch, mismatch_sink, mismatch_before, "lifecycle mismatched synchronizing checksum refusal preserves state")

	var life_term_sink: Sink = Sink.new()
	var life_term: E = _ready(life_term_sink, null, [], 0, 65536, 65536, -1, 0, L.Options.new())
	context.equal(life_term.close(2, 0), I.Code.OK, "lifecycle terminated checksum fixture closes")
	context.equal(life_term.status().state, "terminated", "lifecycle terminated checksum fixture state")
	life_term.drain_outbox()
	life_term.drain_events()
	life_term.drain_transitions()
	var life_term_before: Dictionary = life_term.status()
	context.equal(life_term.receive(valid_packet, _id(2), 3), I.Code.TERMINATED, "terminated lifecycle checksum receive rejected")
	_assert_preserved(context, life_term, life_term_sink, life_term_before, "terminated lifecycle checksum receive preserves state")


func _checksum_tracker_checks(context: RefCounted, checksum: PackedByteArray, checksum_b: PackedByteArray, short_checksum: PackedByteArray) -> void:
	var peer_a: PackedByteArray = _id(1)
	var peer_b: PackedByteArray = _id(2)
	var peer_ids: Array[PackedByteArray] = [peer_a, peer_b]
	var peer_a_key: String = peer_a.hex_encode()
	var peer_b_key: String = peer_b.hex_encode()
	var tracker: Checksums = Checksums.new()
	tracker.configure(peer_ids, 10, 2, 20)
	context.equal(
		tracker.status(),
		{ "next_frame": 10, "local_frames": 0, "remote_frames": { peer_a_key: 0, peer_b_key: 0 }, "verified_reports": { peer_a_key: 0, peer_b_key: 0 } },
		"checksum tracker initial status shape",
	)
	var disabled_tracker: Checksums = Checksums.new()
	disabled_tracker.configure(peer_ids, 0, 2, 20)
	var disabled_rows: Array[Dictionary] = [
		{ "label": "negative frame", "frame": -1, "checksum": checksum },
		{ "label": "frame zero", "frame": 0, "checksum": checksum },
		{ "label": "off-grid frame", "frame": 7, "checksum": checksum },
		{ "label": "wrong checksum width", "frame": 10, "checksum": PackedByteArray([1, 2]) },
	]
	for row: Dictionary in disabled_rows:
		var disabled_frame: int = row.frame
		var disabled_checksum: PackedByteArray = row.checksum
		context.equal(disabled_tracker.receive(peer_a, disabled_frame, disabled_checksum, 100), SessionTypes.Code.OK, "interval-zero tracker accepts " + row.label)
	context.equal(
		disabled_tracker.status(),
		{ "next_frame": 0, "local_frames": 0, "remote_frames": { peer_a_key: 0, peer_b_key: 0 }, "verified_reports": { peer_a_key: 0, peer_b_key: 0 } },
		"interval-zero tracker stores no reports",
	)
	var invalid_tracker: Checksums = Checksums.new()
	invalid_tracker.configure(peer_ids, 10, 2, 20)
	var long_checksum: PackedByteArray = checksum.duplicate()
	long_checksum.append(0)
	var invalid_tracker_rows: Array[Dictionary] = [
		{ "label": "negative frame", "frame": -1, "checksum": checksum },
		{ "label": "overflow frame", "frame": 2147483648, "checksum": checksum },
		{ "label": "frame zero", "frame": 0, "checksum": checksum },
		{ "label": "off-grid frame", "frame": 15, "checksum": checksum },
		{ "label": "short checksum", "frame": 10, "checksum": short_checksum },
		{ "label": "long checksum", "frame": 10, "checksum": long_checksum },
	]
	for row: Dictionary in invalid_tracker_rows:
		var invalid_frame: int = row.frame
		var invalid_checksum: PackedByteArray = row.checksum
		var mutable_peer: PackedByteArray = peer_a.duplicate()
		var invalid_code: int = invalid_tracker.receive(mutable_peer, invalid_frame, invalid_checksum, 120)
		mutable_peer.fill(9)
		context.equal(
			{ "code": invalid_code, "failure": invalid_tracker.failure },
			{ "code": SessionTypes.Code.PROTOCOL_FAILED, "failure": { "kind": "invalid_checksum_report", "peer": peer_a, "frame": invalid_frame } },
			"tracker invalid report rejects " + row.label + " with owned failure",
		)
	var future_tracker: Checksums = Checksums.new()
	future_tracker.configure(peer_ids, 10, 2, 20)
	var future_equality_code: int = future_tracker.receive(peer_a, 120, checksum, 100)
	context.equal(
		{ "code": future_equality_code, "remote": future_tracker.status().remote_frames[peer_a_key] },
		{ "code": SessionTypes.Code.OK, "remote": 1 },
		"tracker future bound accepts frame at current plus max_ahead",
	)
	var future_peer: PackedByteArray = peer_a.duplicate()
	var future_code: int = future_tracker.receive(future_peer, 130, checksum, 100)
	future_peer.fill(9)
	context.equal(
		{ "code": future_code, "failure": future_tracker.failure, "remote": future_tracker.status().remote_frames[peer_a_key] },
		{ "code": SessionTypes.Code.PROTOCOL_FAILED, "failure": { "kind": "future_checksum_report", "peer": peer_a, "frame": 130 }, "remote": 1 },
		"tracker future report beyond max_ahead rejects without storage",
	)
	var duplicate_tracker: Checksums = Checksums.new()
	duplicate_tracker.configure(peer_ids, 10, 2, 20)
	var stored_source: PackedByteArray = checksum.duplicate()
	context.equal(
		{ "code": duplicate_tracker.receive(peer_a, 10, stored_source, 0), "remote": duplicate_tracker.status().remote_frames[peer_a_key] },
		{ "code": SessionTypes.Code.OK, "remote": 1 },
		"tracker stores first report",
	)
	stored_source.fill(255)
	context.equal(
		{ "code": duplicate_tracker.receive(peer_a, 10, checksum, 0), "remote": duplicate_tracker.status().remote_frames[peer_a_key] },
		{ "code": SessionTypes.Code.OK, "remote": 1 },
		"tracker duplicate report is idempotent and owns stored checksum",
	)
	var conflict_peer: PackedByteArray = peer_a.duplicate()
	var conflict_code: int = duplicate_tracker.receive(conflict_peer, 10, checksum_b, 0)
	conflict_peer.fill(9)
	context.equal(
		{ "code": conflict_code, "failure": duplicate_tracker.failure, "remote": duplicate_tracker.status().remote_frames[peer_a_key] },
		{ "code": SessionTypes.Code.PROTOCOL_FAILED, "failure": { "kind": "conflicting_checksum_report", "peer": peer_a, "frame": 10 }, "remote": 1 },
		"tracker same-frame changed checksum conflicts",
	)
	var capacity_tracker: Checksums = Checksums.new()
	capacity_tracker.configure(peer_ids, 10, 2, 20)
	context.equal(capacity_tracker.receive(peer_a, 10, checksum, 100), SessionTypes.Code.OK, "tracker accepts first capacity report")
	context.equal(capacity_tracker.receive(peer_a, 20, checksum, 100), SessionTypes.Code.OK, "tracker accepts second capacity report")
	var capacity_peer: PackedByteArray = peer_a.duplicate()
	var capacity_code: int = capacity_tracker.receive(capacity_peer, 30, checksum, 100)
	capacity_peer.fill(9)
	context.equal(
		{ "code": capacity_code, "failure": capacity_tracker.failure, "remote": capacity_tracker.status().remote_frames[peer_a_key] },
		{ "code": SessionTypes.Code.PROTOCOL_FAILED, "failure": { "kind": "checksum_capacity_exceeded", "peer": peer_a, "frame": 30 }, "remote": 2 },
		"tracker third distinct report exceeds capacity",
	)
	var floor_tracker: Checksums = Checksums.new()
	floor_tracker.configure(peer_ids, 10, 2, 20)
	context.equal(
		{ "a0": floor_tracker.needs_send(peer_a, 0), "am1": floor_tracker.needs_send(peer_a, -1), "a10": floor_tracker.needs_send(peer_a, 10) },
		{ "a0": true, "am1": false, "a10": true },
		"tracker needs_send starts below frame zero",
	)
	context.equal(floor_tracker.receive(peer_a, 10, checksum, 100), SessionTypes.Code.OK, "tracker floor fixture stores frame 10")
	context.equal(floor_tracker.receive(peer_a, 20, checksum, 100), SessionTypes.Code.OK, "tracker floor fixture stores frame 20")
	floor_tracker.sent(peer_a, 10)
	context.equal(
		{
			"next": floor_tracker.status().next_frame,
			"a_need_10": floor_tracker.needs_send(peer_a, 10),
			"b_need_10": floor_tracker.needs_send(peer_b, 10),
			"a_need_11": floor_tracker.needs_send(peer_a, 11),
		},
		{ "next": 10, "a_need_10": false, "b_need_10": true, "a_need_11": true },
		"tracker one peer sent does not advance next frame",
	)
	floor_tracker.sent(peer_b, 10)
	context.equal(
		{ "next": floor_tracker.status().next_frame, "a_remote": floor_tracker.status().remote_frames[peer_a_key] },
		{ "next": 20, "a_remote": 2 },
		"tracker all peers sent advances next frame and keeps reports at floor",
	)
	floor_tracker.sent(peer_a, 30)
	context.equal(floor_tracker.status().next_frame, 20, "tracker one peer sent at 30 keeps next frame")
	floor_tracker.sent(peer_b, 30)
	context.equal(
		{ "next": floor_tracker.status().next_frame, "a_remote": floor_tracker.status().remote_frames[peer_a_key] },
		{ "next": 40, "a_remote": 1 },
		"tracker sent prunes remote reports below the floor",
	)
	context.equal(
		{ "code": floor_tracker.receive(peer_b, 10, checksum, 100), "remote": floor_tracker.status().remote_frames[peer_b_key] },
		{ "code": SessionTypes.Code.OK, "remote": 0 },
		"tracker ignores report below floor without storage",
	)
	context.equal(
		{ "code": floor_tracker.receive(peer_b, 20, checksum, 100), "remote": floor_tracker.status().remote_frames[peer_b_key] },
		{ "code": SessionTypes.Code.OK, "remote": 1 },
		"tracker accepts report at the floor boundary",
	)
	var abandoned_tracker: Checksums = Checksums.new()
	abandoned_tracker.configure(peer_ids, 10, 2, 20)
	context.equal(abandoned_tracker.receive(peer_a, 10, checksum, 100), SessionTypes.Code.OK, "abandon fixture first report stored")
	context.equal(abandoned_tracker.receive(peer_a, 20, checksum_b, 100), SessionTypes.Code.OK, "abandon fixture second report stored")
	abandoned_tracker.abandon(peer_a)
	var abandoned_status: Dictionary = abandoned_tracker.status()
	var abandoned_needs: bool = abandoned_tracker.needs_send(peer_a, 2147483647)
	context.equal(
		{ "remote": abandoned_status.remote_frames[peer_a_key], "next": abandoned_status.next_frame, "needs": abandoned_needs },
		{ "remote": 0, "next": 10, "needs": false },
		"tracker abandon clears reports and pins sent",
	)
	context.equal(
		{ "code": abandoned_tracker.receive(peer_a, -1, PackedByteArray([1]), 0), "failure": abandoned_tracker.failure },
		{ "code": SessionTypes.Code.OK, "failure": { } },
		"tracker abandoned peer report accepted without validation or failure",
	)
	abandoned_tracker.sent(peer_b, 10)
	context.equal(
		{ "next": abandoned_tracker.status().next_frame, "a_remote": abandoned_tracker.status().remote_frames[peer_a_key] },
		{ "next": 20, "a_remote": 0 },
		"tracker pinned abandoned sent lets surviving peer advance next frame",
	)

	var stale_precedence_tracker: Checksums = Checksums.new()
	stale_precedence_tracker.configure(peer_ids, 10, 2, 20)
	stale_precedence_tracker.sent(peer_a, 90)
	stale_precedence_tracker.sent(peer_b, 90)
	var stale_invalid_peer: PackedByteArray = peer_a.duplicate()
	var stale_invalid_code: int = stale_precedence_tracker.receive(stale_invalid_peer, 75, checksum, 100)
	stale_invalid_peer.fill(9)
	context.equal(
		{
			"code": stale_invalid_code,
			"failure": stale_precedence_tracker.failure,
			"remote": stale_precedence_tracker.status().remote_frames[peer_a_key],
			"next": stale_precedence_tracker.status().next_frame,
		},
		{ "code": SessionTypes.Code.PROTOCOL_FAILED, "failure": { "kind": "invalid_checksum_report", "peer": peer_a, "frame": 75 }, "remote": 0, "next": 100 },
		"tracker invalid grid check precedes stale floor at raised floor",
	)
	var stale_future_peer: PackedByteArray = peer_a.duplicate()
	var stale_future_code: int = stale_precedence_tracker.receive(stale_future_peer, 70, checksum, 40)
	stale_future_peer.fill(9)
	context.equal(
		{ "code": stale_future_code, "failure": stale_precedence_tracker.failure, "remote": stale_precedence_tracker.status().remote_frames[peer_a_key] },
		{ "code": SessionTypes.Code.PROTOCOL_FAILED, "failure": { "kind": "future_checksum_report", "peer": peer_a, "frame": 70 }, "remote": 0 },
		"tracker future check precedes stale floor at raised floor",
	)

	var combined_options: I.Options = I.Options.new()
	combined_options.max_events = 1
	var combined_sink: Sink = Sink.new()
	var combined_endpoint: E = _ready(combined_sink, combined_options, [], 0, 65536, 65536, -1, 0, L.Options.new())
	context.equal(combined_endpoint.poll(500002), I.Code.OK, "combined interruption fixture crosses notify threshold")
	combined_endpoint.drain_outbox()
	combined_endpoint.drain_transitions()
	context.equal(combined_endpoint.status().interrupted, true, "combined interruption fixture leaves pending event and interruption")
	var combined_code: int = combined_endpoint.receive(_checksum_bytes(7, checksum), _id(2), 600000)
	var combined_status: Dictionary = combined_endpoint.status()
	context.equal(
		{
			"code": combined_code,
			"state": combined_status.state,
			"now_us": combined_status.now_us,
			"last_recv_us": combined_status.last_recv_us,
			"last_send_us": combined_status.last_send_us,
			"interrupted": combined_status.interrupted,
		},
		{ "code": I.Code.BACKPRESSURE, "state": "terminated", "now_us": 600000, "last_recv_us": 1, "last_send_us": 500002, "interrupted": true },
		"combined interruption overflow keeps committed liveness and clock",
	)
	context.equal(
		{
			"events": combined_endpoint.drain_events(),
			"outbox": combined_endpoint.drain_outbox(),
			"transitions": combined_endpoint.drain_transitions(),
			"sink_calls": combined_sink.calls,
		},
		{
			"events": [
				{ "kind": "network_interrupted", "disconnect_timeout_ms": 1500 },
				{ "kind": "event_capacity_exceeded", "terminal_cause": [{ "kind": "network_resumed" }, { "kind": "checksum_received", "frame": 7, "checksum": checksum }] },
			],
			"outbox": [],
			"transitions": [],
			"sink_calls": 0,
		},
		"combined interruption overflow preserves prior event and atomic fatal cause",
	)

	var drained_options: I.Options = I.Options.new()
	drained_options.max_events = 1
	var drained_sink: Sink = Sink.new()
	var drained_endpoint: E = _ready(drained_sink, drained_options, [], 0, 65536, 65536, -1, 0, L.Options.new())
	context.equal(drained_endpoint.poll(500002), I.Code.OK, "drained combined fixture crosses notify threshold")
	drained_endpoint.drain_outbox()
	drained_endpoint.drain_transitions()
	context.equal(drained_endpoint.drain_events(), [{ "kind": "network_interrupted", "disconnect_timeout_ms": 1500 }], "drained combined fixture drains queued interruption event")
	var drained_before: Dictionary = drained_endpoint.status()
	context.equal(drained_before.interrupted, true, "drained combined fixture stays interrupted")
	var drained_code: int = drained_endpoint.receive(_checksum_bytes(7, checksum), _id(2), 600000)
	var drained_status: Dictionary = drained_endpoint.status()
	context.equal(
		{
			"code": drained_code,
			"state": drained_status.state,
			"now_us": drained_status.now_us,
			"last_recv_us": drained_status.last_recv_us,
			"last_send_us": drained_status.last_send_us,
			"interrupted": drained_status.interrupted,
		},
		{
			"code": I.Code.BACKPRESSURE,
			"state": "terminated",
			"now_us": 600000,
			"last_recv_us": drained_before.last_recv_us,
			"last_send_us": drained_before.last_send_us,
			"interrupted": true,
		},
		"drained combined interruption overflow keeps committed liveness and clock",
	)
	context.equal(
		{
			"events": drained_endpoint.drain_events(),
			"outbox": drained_endpoint.drain_outbox(),
			"transitions": drained_endpoint.drain_transitions(),
			"sink_calls": drained_sink.calls,
		},
		{
			"events": [{ "kind": "event_capacity_exceeded", "terminal_cause": [{ "kind": "network_resumed" }, { "kind": "checksum_received", "frame": 7, "checksum": checksum }] }],
			"outbox": [],
			"transitions": [],
			"sink_calls": 0,
		},
		"drained combined overflow publishes only fatal diagnostic with both planned events",
	)

	var schedule_source: ChecksumSource = ChecksumSource.new()
	var schedule_tracker: Checksums = Checksums.new()
	schedule_tracker.configure(peer_ids, 10, 2, 20)
	schedule_source.current_frame = 10
	schedule_source.confirmed_frame = 10
	schedule_source.add_save(10, checksum)
	var scheduled_owned: Dictionary = schedule_tracker.scheduled(schedule_source, 10)
	context.equal(scheduled_owned, { "frame": 10, "checksum": checksum }, "tracker scheduled equality at confirmed and ceiling accepted")
	if not scheduled_owned.is_empty():
		scheduled_owned.checksum.fill(7)
	schedule_source.saves[0].checksum.fill(7)
	var scheduled_stored: Dictionary = schedule_tracker.scheduled(schedule_source, 10)
	context.equal(scheduled_stored, { "frame": 10, "checksum": checksum }, "tracker scheduled local checksum owns bytes against source mutation")
	var strict_source: ChecksumSource = ChecksumSource.new()
	strict_source.add_save(10, checksum)
	var strict_tracker: Checksums = Checksums.new()
	strict_tracker.configure(peer_ids, 10, 2, 20)
	for row: Dictionary in [{ "confirmed": 9, "ceiling": 10, "current": 10 }, { "confirmed": 10, "ceiling": 9, "current": 10 }, { "confirmed": 10, "ceiling": 10, "current": 9 }]:
		strict_source.confirmed_frame = row.confirmed
		strict_source.current_frame = row.current
		var strict_result: Dictionary = strict_tracker.scheduled(strict_source, row.ceiling)
		context.equal(
			{ "result": strict_result, "local": strict_tracker.status().local_frames },
			{ "result": { }, "local": 0 },
			"tracker scheduled rejects strict bound below %d/%d/%d" % [row.confirmed, row.ceiling, row.current],
		)
	var eviction_source: ChecksumSource = ChecksumSource.new()
	var eviction_tracker: Checksums = Checksums.new()
	eviction_tracker.configure(peer_ids, 10, 2, 20)
	eviction_source.current_frame = 10
	eviction_source.confirmed_frame = 10
	eviction_source.add_save(10, checksum)
	var eviction_first: Dictionary = eviction_tracker.scheduled(eviction_source, 10)
	eviction_tracker.sent(peer_a, 10)
	eviction_tracker.sent(peer_b, 10)
	eviction_source.current_frame = 20
	eviction_source.confirmed_frame = 20
	eviction_source.add_save(20, checksum_b)
	var eviction_second: Dictionary = eviction_tracker.scheduled(eviction_source, 20)
	eviction_tracker.sent(peer_a, 20)
	eviction_tracker.sent(peer_b, 20)
	eviction_source.current_frame = 30
	eviction_source.confirmed_frame = 30
	eviction_source.add_save(30, checksum)
	var eviction_third: Dictionary = eviction_tracker.scheduled(eviction_source, 30)
	context.equal(
		{ "results": [eviction_first, eviction_second, eviction_third], "local": eviction_tracker.status().local_frames, "next": eviction_tracker.status().next_frame },
		{ "results": [{ "frame": 10, "checksum": checksum }, { "frame": 20, "checksum": checksum_b }, { "frame": 30, "checksum": checksum }], "local": 2, "next": 30 },
		"tracker scheduled stores owned reports within bounded capacity",
	)
	context.equal(eviction_tracker.receive(peer_a, 10, checksum, 100), SessionTypes.Code.OK, "eviction fixture stores stale-grid remote report")
	context.equal(eviction_tracker.receive(peer_b, 20, checksum_b, 100), SessionTypes.Code.OK, "eviction fixture stores retained frame twenty report")
	context.equal(eviction_tracker.receive(peer_b, 30, checksum, 100), SessionTypes.Code.OK, "eviction fixture stores retained frame thirty report")
	eviction_source.confirmed_frame = 100
	var eviction_compare: int = eviction_tracker.compare(eviction_source, peer_ids, 100)
	var eviction_status: Dictionary = eviction_tracker.status()
	context.equal(
		{ "code": eviction_compare, "remote": eviction_status.remote_frames, "verified": eviction_status.verified_reports },
		{ "code": SessionTypes.Code.OK, "remote": { peer_a_key: 1, peer_b_key: 0 }, "verified": { peer_a_key: 0, peer_b_key: 2 } },
		"tracker scheduled eviction drops lowest local frame before compare",
	)
	var late_source: ChecksumSource = ChecksumSource.new()
	late_source.current_frame = 20
	late_source.confirmed_frame = 20
	var late_tracker: Checksums = Checksums.new()
	late_tracker.configure(peer_ids, 10, 2, 20)
	var late_result: Dictionary = late_tracker.scheduled(late_source, 20)
	context.equal(
		{ "result": late_result, "failure": late_tracker.failure },
		{ "result": { }, "failure": { "kind": "checksum_history_unavailable", "peer": PackedByteArray(), "frame": 10 } },
		"tracker scheduled late missing boundary reports history unavailable",
	)
	var rollback_source: ChecksumSource = ChecksumSource.new()
	rollback_source.current_frame = 20
	rollback_source.confirmed_frame = 20
	rollback_source.pending_rollback_frame = 5
	var rollback_tracker: Checksums = Checksums.new()
	rollback_tracker.configure(peer_ids, 10, 2, 20)
	var rollback_result: Dictionary = rollback_tracker.scheduled(rollback_source, 20)
	context.equal(
		{ "result": rollback_result, "failure": rollback_tracker.failure },
		{ "result": { }, "failure": { } },
		"tracker scheduled late boundary with pending rollback avoids history failure",
	)
	var compare_source: ChecksumSource = ChecksumSource.new()
	compare_source.current_frame = 10
	compare_source.confirmed_frame = 10
	compare_source.add_save(10, checksum)
	var compare_tracker: Checksums = Checksums.new()
	compare_tracker.configure(peer_ids, 10, 2, 20)
	context.equal(compare_tracker.scheduled(compare_source, 10), { "frame": 10, "checksum": checksum }, "tracker compare fixture schedules local boundary")
	context.equal(compare_tracker.receive(peer_a, 10, checksum, 100), SessionTypes.Code.OK, "tracker compare fixture stores matching remote report")
	context.equal(
		{
			"code": compare_tracker.compare(compare_source, peer_ids, 100),
			"remote": compare_tracker.status().remote_frames[peer_a_key],
			"verified": compare_tracker.status().verified_reports[peer_a_key],
		},
		{ "code": SessionTypes.Code.OK, "remote": 1, "verified": 0 },
		"tracker compare excludes matching report at confirmed boundary",
	)
	compare_source.confirmed_frame = 100
	context.equal(
		{
			"code": compare_tracker.compare(compare_source, peer_ids, 10),
			"remote": compare_tracker.status().remote_frames[peer_a_key],
			"verified": compare_tracker.status().verified_reports[peer_a_key],
		},
		{ "code": SessionTypes.Code.OK, "remote": 1, "verified": 0 },
		"tracker compare excludes matching report at ceiling boundary",
	)
	compare_source.confirmed_frame = 11
	compare_source.current_frame = 11
	context.equal(
		{
			"code": compare_tracker.compare(compare_source, peer_ids, 100),
			"remote": compare_tracker.status().remote_frames[peer_a_key],
			"verified": compare_tracker.status().verified_reports[peer_a_key],
		},
		{ "code": SessionTypes.Code.OK, "remote": 0, "verified": 1 },
		"tracker compare advances matching report below bound and increments verified",
	)
	context.equal(compare_tracker.status().verified_reports[peer_b_key], 0, "tracker compare leaves uncontacted peer counter unchanged")
	var desync_source: ChecksumSource = ChecksumSource.new()
	desync_source.current_frame = 10
	desync_source.confirmed_frame = 11
	desync_source.add_save(10, checksum)
	var desync_tracker: Checksums = Checksums.new()
	desync_tracker.configure(peer_ids, 10, 2, 20)
	context.equal(desync_tracker.scheduled(desync_source, 11), { "frame": 10, "checksum": checksum }, "tracker desync fixture schedules local boundary")
	context.equal(desync_tracker.receive(peer_a, 10, checksum_b, 100), SessionTypes.Code.OK, "tracker desync fixture stores differing remote report")
	var mutable_peer: PackedByteArray = peer_a.duplicate()
	var mutable_ids: Array[PackedByteArray] = [mutable_peer]
	var desync_code: int = desync_tracker.compare(desync_source, mutable_ids, 100)
	mutable_peer.fill(9)
	desync_source.saves[0].checksum.fill(9)
	var first_failure: Dictionary = desync_tracker.failure.duplicate(true)
	desync_tracker.failure.local_checksum.fill(9)
	desync_tracker.failure.remote_checksum.fill(9)
	var second_desync_code: int = desync_tracker.compare(desync_source, peer_ids, 100)
	context.equal(
		{
			"code": desync_code,
			"failure": first_failure,
			"second_code": second_desync_code,
			"second_failure": desync_tracker.failure,
			"remote": desync_tracker.status().remote_frames[peer_a_key],
			"verified": desync_tracker.status().verified_reports[peer_a_key],
		},
		{
			"code": SessionTypes.Code.DESYNC,
			"failure": { "kind": "desync_detected", "peer": peer_a, "frame": 10, "local_checksum": checksum, "remote_checksum": checksum_b },
			"second_code": SessionTypes.Code.DESYNC,
			"second_failure": { "kind": "desync_detected", "peer": peer_a, "frame": 10, "local_checksum": checksum, "remote_checksum": checksum_b },
			"remote": 1,
			"verified": 0,
		},
		"tracker compare mismatch returns owned desync diagnostic and retains report",
	)


const PEER_METRIC_FIELDS: Array[String] = [
	"bytes_sent",
	"bytes_received",
	"packets_sent",
	"packets_received",
	"messages_sent_by_kind",
	"messages_received_by_kind",
	"input_bytes_pre_compression",
	"input_bytes_post_compression",
	"portability_risk_messages_sent",
	"fragmentation_risk_messages_sent",
	"pending_output_len",
	"pending_checksums_len",
	"ping_ms",
	"remote_frame_advantage",
	"average_frame_advantage",
]


# Value: protects=packet cap, exact 1199/1200/1471/1472 packets and no peer metrics; fails_when=cap, negotiation or status drifts; why_new=send tests use small caps; seam=none
func _datagram_budget_accounting(context: RefCounted) -> void:
	_datagram_status_checks(context)
	_datagram_packet_checks(context)
	_datagram_bounds_checks(context)


func _datagram_message(sender: int, width: int, roster: Array[PackedByteArray]) -> T.Message:
	var message: T.Message = _local(sender, roster)
	message.config.input_width = width
	var neutral: PackedByteArray = PackedByteArray()
	neutral.resize(width)
	neutral.fill(0)
	message.config.neutral_input = neutral
	return message


func _datagram_limits(width: int, max_packet: int = 65536, player_count: int = 2) -> T.Limits:
	var limits: T.Limits = T.Limits.new()
	limits.player_count = player_count
	limits.input_width = width
	limits.max_input_frames = 128
	limits.max_packet_bytes = max_packet
	return limits


func _datagram_endpoint(sink: Sink, width: int, local_cap: int, remote_cap: int, roster: Array[PackedByteArray] = [], lifecycle_options: L.Options = null) -> E:
	var endpoint: E = E.new()
	var active_roster: Array[PackedByteArray] = roster.duplicate()
	if active_roster.is_empty():
		active_roster.append(_id(1))
		active_roster.append(_id(2))
	var handshake_options: H.Options = H.Options.new()
	handshake_options.roundtrips = 1
	handshake_options.max_packet_bytes = local_cap
	endpoint.configure(_datagram_message(1, width, active_roster), _id(2), handshake_options, I.Options.new(), sink.accept, lifecycle_options)
	endpoint.begin(0, _id(1, 16))
	endpoint.drain_outbox()
	var reply: T.Message = _datagram_message(2, width, active_roster)
	reply.kind = T.Kind.SYNC_REPLY
	reply.token = _id(1, 16)
	reply.max_packet_bytes = remote_cap
	var encoded_reply: T.Result = Codec.encode(reply, _datagram_limits(width, 65536, active_roster.size()))
	endpoint.receive(encoded_reply.bytes, _id(2), 1)
	endpoint.drain_events()
	endpoint.drain_transitions()
	return endpoint


func _datagram_rows(count: int, width: int, seed: int) -> Array[PackedByteArray]:
	var rows: Array[PackedByteArray] = []
	for index: int in range(count):
		var row: PackedByteArray = PackedByteArray()
		row.resize(width)
		for column: int in range(width):
			row[column] = (seed + index * 7 + column * 3) & 255
		rows.append(row)
	return rows


func _datagram_join(rows: Array[PackedByteArray]) -> PackedByteArray:
	var result: PackedByteArray = PackedByteArray()
	for row: PackedByteArray in rows:
		result.append_array(row)
	return result


func _datagram_inbound(width: int, count: int, rows: Array[PackedByteArray]) -> T.Message:
	var roster: Array[PackedByteArray] = [_id(1), _id(2)]
	var message: T.Message = _datagram_message(2, width, roster)
	message.kind = T.Kind.INPUT
	message.start_frame = 0
	message.ack_frame = -1
	message.frame_count = count
	message.players = PackedByteArray([1])
	message.statuses = _statuses(2)
	for row: PackedByteArray in rows:
		message.data.append_array(row)
	return message


func _datagram_status_shape(status: Dictionary) -> Dictionary:
	var keys: Array[String] = []
	var types: Dictionary = { }
	for raw_key: Variant in status.keys():
		var key: String = str(raw_key)
		keys.append(key)
		types[key] = typeof(status.get(raw_key))
	keys.sort()
	return { "keys": keys, "types": types }


func _datagram_expected_status_shape() -> Dictionary:
	var types: Dictionary = {
		"connect_statuses": TYPE_ARRAY,
		"handshake": TYPE_DICTIONARY,
		"last_acked_frame": TYPE_INT,
		"last_acked_input": TYPE_PACKED_BYTE_ARRAY,
		"last_input_progress_us": TYPE_INT,
		"last_input_send_us": TYPE_INT,
		"last_nudge_us": TYPE_INT,
		"last_received_frame": TYPE_INT,
		"last_sent_frame": TYPE_INT,
		"last_submitted_frame": TYPE_INT,
		"local_players": TYPE_PACKED_BYTE_ARRAY,
		"now_us": TYPE_INT,
		"peer_statuses": TYPE_ARRAY,
		"pending": TYPE_DICTIONARY,
		"pending_frames": TYPE_INT,
		"received": TYPE_DICTIONARY,
		"remote_connection": TYPE_STRING,
		"remote_players": TYPE_PACKED_BYTE_ARRAY,
		"state": TYPE_STRING,
		"terminated": TYPE_BOOL,
	}
	var keys: Array[String] = []
	for raw_key: Variant in types.keys():
		keys.append(str(raw_key))
	keys.sort()
	return { "keys": keys, "types": types }


func _datagram_expected_handshake_shape() -> Dictionary:
	var types: Dictionary = {
		"consumed": TYPE_DICTIONARY,
		"last_send_us": TYPE_INT,
		"mismatch": TYPE_DICTIONARY,
		"now_us": TYPE_INT,
		"pending": TYPE_DICTIONARY,
		"remaining": TYPE_INT,
		"remote_connection": TYPE_STRING,
		"remote_input_delay": TYPE_INT,
		"remote_packet_bytes": TYPE_INT,
		"requests_sent": TYPE_INT,
		"start_us": TYPE_INT,
		"state": TYPE_STRING,
		"timeout_sent": TYPE_BOOL,
	}
	var keys: Array[String] = []
	for raw_key: Variant in types.keys():
		keys.append(str(raw_key))
	keys.sort()
	return { "keys": keys, "types": types }


func _datagram_present_fields(container: Dictionary) -> Array[String]:
	var present: Array[String] = []
	for field: String in PEER_METRIC_FIELDS:
		if container.has(field):
			present.append(field)
	return present


func _datagram_present_properties(instance: Object) -> Array[String]:
	var names: Array[String] = []
	for property: Dictionary in instance.get_property_list():
		if int(property.usage) & PROPERTY_USAGE_SCRIPT_VARIABLE != 0:
			names.append(str(property.name))
	var present: Array[String] = []
	for field: String in PEER_METRIC_FIELDS:
		if field in names:
			present.append(field)
	return present


func _datagram_status_checks(context: RefCounted) -> void:
	var endpoint: E = _datagram_endpoint(Sink.new(), 45, 1200, 2000)
	var session: PeerSession = PeerSession.new()
	var status: Dictionary = endpoint.status()
	var handshake_status: Dictionary = status.get("handshake", { }) if status.get("handshake", null) is Dictionary else { }
	context.equal(_datagram_status_shape(status), _datagram_expected_status_shape(), "standalone endpoint status has exact keys and types")
	context.equal(_datagram_status_shape(handshake_status), _datagram_expected_handshake_shape(), "handshake status has exact keys and types")
	context.equal(_datagram_present_fields(status), [], "endpoint status omits every pinned PeerMetrics field")
	context.equal(_datagram_present_fields(handshake_status), [], "handshake status omits every pinned accounting field")
	context.equal(_datagram_present_properties(endpoint), [], "endpoint script exposes no pinned metric property")
	context.equal(_datagram_present_properties(session), [], "session script exposes no pinned metric property")
	var absent_methods: Array[String] = ["peer_metrics", "metrics", "network_stats", "socket_metrics", "push_violation_observer", "violations"]
	for method_name: String in absent_methods:
		context.equal(endpoint.has_method(method_name), false, "endpoint lacks pinned telemetry method " + method_name)
		context.equal(session.has_method(method_name), false, "session lacks pinned telemetry method " + method_name)
	context.equal(
		{
			"state": status.get("state", ""),
			"handshake_state": handshake_status.get("state", ""),
			"remote_packet_bytes": handshake_status.get("remote_packet_bytes", -1),
			"local_players": status.get("local_players", PackedByteArray()),
			"remote_players": status.get("remote_players", PackedByteArray()),
			"pending_frames": status.get("pending_frames", -1),
			"pending": status.get("pending", { }),
			"received": status.get("received", { }),
		},
		{
			"state": "running",
			"handshake_state": "running",
			"remote_packet_bytes": 1200,
			"local_players": PackedByteArray([0]),
			"remote_players": PackedByteArray([1]),
			"pending_frames": 0,
			"pending": { },
			"received": { },
		},
		"standalone endpoint status values after packet negotiation",
	)
	var live_endpoint: E = _datagram_endpoint(Sink.new(), 45, 1200, 2000, [], L.Options.new())
	var live_status: Dictionary = live_endpoint.status()
	var live_shape: Dictionary = _datagram_status_shape(live_status)
	context.equal(live_shape.get("keys", []).size(), 33, "lifecycle-enabled endpoint status adds 13 lifecycle keys")
	context.equal(
		_datagram_present_fields(live_status),
		["remote_frame_advantage", "average_frame_advantage"],
		"lifecycle-enabled status overlaps pinned fields only on frame-advantage gauges",
	)


func _datagram_packet_checks(context: RefCounted) -> void:
	var cases: Array[Dictionary] = [
		{ "bytes": 1199, "width": 281, "count": 4, "local_cap": 2000, "remote_cap": 1199 },
		{ "bytes": 1200, "width": 45, "count": 25, "local_cap": 1200, "remote_cap": 2000 },
		{ "bytes": 1471, "width": 349, "count": 4, "local_cap": 2000, "remote_cap": 1471 },
		{ "bytes": 1472, "width": 127, "count": 11, "local_cap": 1472, "remote_cap": 2000 },
	]
	var expected_status_shape: Dictionary = _datagram_expected_status_shape()
	for row: Dictionary in cases:
		var target_size: int = int(row["bytes"])
		var width: int = int(row["width"])
		var count: int = int(row["count"])
		var local_cap: int = int(row["local_cap"])
		var remote_cap: int = int(row["remote_cap"])
		var label: String = "%d-byte" % target_size
		var send_sink: Sink = Sink.new()
		var endpoint: E = _datagram_endpoint(send_sink, width, local_cap, remote_cap)
		var ready_status: Dictionary = endpoint.status()
		var ready_handshake: Dictionary = ready_status.get("handshake", { }) if ready_status.get("handshake", null) is Dictionary else { }
		context.equal(
			{
				"state": ready_status.get("state", ""),
				"handshake_state": ready_handshake.get("state", ""),
				"remote_packet_bytes": ready_handshake.get("remote_packet_bytes", -1),
				"shape": _datagram_status_shape(ready_status),
			},
			{ "state": "running", "handshake_state": "running", "remote_packet_bytes": target_size, "shape": expected_status_shape },
			"%s negotiated endpoint keeps exact status shape" % label,
		)
		var rows: Array[PackedByteArray] = _datagram_rows(count, width, 1)
		var expected_data: PackedByteArray = _datagram_join(rows)
		rows.append(_datagram_rows(1, width, 3)[0])
		var queued_count: int = count + 1
		var submit_code: int = endpoint.submit_frames(0, rows, _statuses(2), 10, count - 1)
		context.equal(submit_code, I.Code.OK, "%s submit accepted" % label)
		if submit_code != I.Code.OK:
			continue
		var packets: Array[PackedByteArray] = endpoint.drain_outbox()
		context.equal(packets.size(), 1, "%s send emits one packet" % label)
		if packets.size() != 1:
			continue
		var packet: PackedByteArray = packets[0]
		context.equal(packet.size(), target_size, "%s packet size" % label)
		if packet.size() != target_size or packet.size() < SINGLE_PLAYER_DATA_OFFSET:
			continue
		context.equal(
			{
				"kind": packet[CHECKSUM_KIND_OFFSET],
				"body_length": packet.decode_u32(INPUT_BODY_LENGTH_OFFSET),
				"data_length": packet.decode_u32(SINGLE_PLAYER_BYTE_COUNT_OFFSET),
				"data": packet.slice(SINGLE_PLAYER_DATA_OFFSET),
			},
			{ "kind": T.Kind.INPUT, "body_length": target_size - 44, "data_length": count * width, "data": expected_data },
			"%s packet envelope and data offsets" % label,
		)
		var decoded_result: T.Result = Codec.decode(packet, _datagram_limits(width))
		context.equal(decoded_result.code, T.Code.OK, "%s packet decodes" % label)
		if decoded_result.code != T.Code.OK:
			continue
		var message: T.Message = decoded_result.message
		context.equal(
			{
				"kind": message.kind,
				"start_frame": message.start_frame,
				"ack_frame": message.ack_frame,
				"frame_count": message.frame_count,
				"players": message.players,
				"status_frames": _status_frames(message.statuses),
				"data": message.data,
			},
			{ "kind": T.Kind.INPUT, "start_frame": 0, "ack_frame": -1, "frame_count": count, "players": PackedByteArray([0]), "status_frames": [-1, -1], "data": expected_data },
			"%s decoded input fields" % label,
		)
		var after_send: Dictionary = endpoint.status()
		var pending_keys: Array = after_send.pending.keys()
		pending_keys.sort()
		var expected_pending: Array[int] = []
		for index: int in range(queued_count):
			expected_pending.append(index)
		context.equal(
			{
				"pending_frames": after_send.pending_frames,
				"pending_keys": pending_keys,
				"last_sent_frame": after_send.last_sent_frame,
				"last_submitted_frame": after_send.last_submitted_frame,
				"last_input_send_us": after_send.last_input_send_us,
				"now_us": after_send.now_us,
				"shape": _datagram_status_shape(after_send),
			},
			{
				"pending_frames": queued_count,
				"pending_keys": expected_pending,
				"last_sent_frame": count - 1,
				"last_submitted_frame": count,
				"last_input_send_us": 10,
				"now_us": 10,
				"shape": expected_status_shape,
			},
			"%s send updates pending frontier and clocks" % label,
		)
		context.equal(endpoint.drain_events(), [], "%s send emits no warning event" % label)
		context.equal(
			endpoint.drain_transitions(),
			[{ "action": "submit", "disposition": "sent", "last_received_frame": -1, "last_acked_frame": -1, "pending_frames": queued_count }],
			"%s send records one submit transition" % label,
		)
		var cap_limits: T.Limits = _datagram_limits(width)
		cap_limits.max_packet_bytes = target_size
		var exact_encode: T.Result = Codec.encode(message, cap_limits)
		context.equal({ "code": exact_encode.code, "size": exact_encode.bytes.size() }, { "code": T.Code.OK, "size": target_size }, "%s encode accepts exact cap" % label)
		cap_limits.max_packet_bytes = target_size - 1
		context.equal(Codec.encode(message, cap_limits).code, T.Code.LIMIT_EXCEEDED, "%s encode rejects cap below packet" % label)
		cap_limits.max_packet_bytes = target_size
		context.equal(Codec.decode(packet, cap_limits).code, T.Code.OK, "%s decode accepts exact cap" % label)
		cap_limits.max_packet_bytes = target_size - 1
		context.equal(Codec.decode(packet, cap_limits).code, T.Code.LIMIT_EXCEEDED, "%s decode rejects cap below packet" % label)
		cap_limits.max_packet_bytes = target_size
		var oversized: PackedByteArray = packet.duplicate()
		oversized.append(0)
		context.equal(Codec.decode(oversized, cap_limits).code, T.Code.LIMIT_EXCEEDED, "%s decode rejects one byte over cap" % label)
		var remote_rows: Array[PackedByteArray] = _datagram_rows(count, width, 2)
		var remote_data: PackedByteArray = _datagram_join(remote_rows)
		var inbound: T.Message = _datagram_inbound(width, count, remote_rows)
		var receive_limits: T.Limits = _datagram_limits(width)
		receive_limits.max_packet_bytes = target_size
		var encoded_inbound: T.Result = Codec.encode(inbound, receive_limits)
		context.equal(encoded_inbound.code, T.Code.OK, "%s inbound packet encodes" % label)
		if encoded_inbound.code != T.Code.OK:
			continue
		context.equal(encoded_inbound.bytes.size(), target_size, "%s inbound packet size" % label)
		var receive_code: int = endpoint.receive(encoded_inbound.bytes, _id(2), 20)
		context.equal(receive_code, I.Code.OK, "%s inbound packet accepted" % label)
		if receive_code != I.Code.OK:
			continue
		var expected_frames: Dictionary = { }
		for index: int in range(count):
			expected_frames[index] = remote_rows[index]
		context.equal({ "calls": send_sink.calls, "frames": send_sink.frames }, { "calls": count, "frames": expected_frames }, "%s inbound packet retains every row" % label)
		var acknowledgements: Array[PackedByteArray] = endpoint.drain_outbox()
		context.equal(acknowledgements.size(), 1, "%s inbound packet emits one ACK" % label)
		if acknowledgements.size() == 1:
			var ack_result: T.Result = Codec.decode(acknowledgements[0], _datagram_limits(width))
			var ack_fields: Dictionary = { "code": ack_result.code }
			if ack_result.code == T.Code.OK:
				ack_fields["size"] = acknowledgements[0].size()
				ack_fields["kind"] = ack_result.message.kind
				ack_fields["ack_frame"] = ack_result.message.ack_frame
			context.equal(ack_fields, { "code": T.Code.OK, "size": 48, "kind": T.Kind.INPUT_ACK, "ack_frame": count - 1 }, "%s ACK shape" % label)
		var after_receive: Dictionary = endpoint.status()
		context.equal(
			{
				"last_received_frame": after_receive.last_received_frame,
				"received_count": after_receive.received.size(),
				"pending_frames": after_receive.pending_frames,
				"last_acked_frame": after_receive.last_acked_frame,
				"shape": _datagram_status_shape(after_receive),
				"events": endpoint.drain_events(),
				"transitions": endpoint.drain_transitions(),
				"data_last": after_receive.received.get(count - 1, PackedByteArray()),
			},
			{
				"last_received_frame": count - 1,
				"received_count": count,
				"pending_frames": queued_count,
				"last_acked_frame": -1,
				"shape": expected_status_shape,
				"events": [{ "kind": "inputs_received", "start_frame": 0, "frame_count": count }],
				"transitions": [{ "action": "receive_input", "disposition": "progress", "last_received_frame": count - 1, "last_acked_frame": -1, "pending_frames": queued_count }],
				"data_last": remote_data.slice(remote_data.size() - width),
			},
			"%s receive updates frontier without metrics or warnings" % label,
		)
		var reject_sink: Sink = Sink.new()
		var rejected: E = _datagram_endpoint(reject_sink, width, target_size - 1, 2000)
		var reject_status: Dictionary = rejected.status()
		var reject_handshake: Dictionary = reject_status.get("handshake", { }) if reject_status.get("handshake", null) is Dictionary else { }
		context.equal(
			{ "state": reject_status.get("state", ""), "remote_packet_bytes": reject_handshake.get("remote_packet_bytes", -1) },
			{ "state": "running", "remote_packet_bytes": target_size - 1 },
			"%s local cap negotiation keeps exact minimum" % label,
		)
		var reduced_code: int = rejected.submit_frames(0, rows, _statuses(2), 10, count - 1)
		context.equal(reduced_code, I.Code.OK, "%s reduced-cap submit accepted" % label)
		if reduced_code != I.Code.OK:
			continue
		var reduced_packets: Array[PackedByteArray] = rejected.drain_outbox()
		context.equal(reduced_packets.size(), 1, "%s reduced-cap send emits one packet" % label)
		if reduced_packets.size() != 1:
			continue
		var reduced: PackedByteArray = reduced_packets[0]
		var reduced_result: T.Result = Codec.decode(reduced, _datagram_limits(width))
		if reduced_result.code != T.Code.OK:
			context.equal(reduced_result.code, T.Code.OK, "%s reduced-cap packet decodes" % label)
			continue
		context.equal(
			{
				"size": reduced.size(),
				"frame_count": reduced_result.message.frame_count,
				"pending_frames": rejected.status().pending_frames,
				"last_sent_frame": rejected.status().last_sent_frame,
			},
			{ "size": target_size - width, "frame_count": count - 1, "pending_frames": queued_count, "last_sent_frame": count - 2 },
			"%s cap truncates batch one frame below boundary" % label,
		)
		rejected.drain_transitions()
		var rejected_before: Dictionary = rejected.status()
		var rejected_receive: int = rejected.receive(encoded_inbound.bytes, _id(2), 20)
		context.equal(
			{
				"code": rejected_receive,
				"status": rejected.status(),
				"sink_calls": reject_sink.calls,
				"outbox": rejected.drain_outbox(),
				"events": rejected.drain_events(),
				"transitions": rejected.drain_transitions(),
			},
			{ "code": I.Code.INVALID_PACKET, "status": rejected_before, "sink_calls": 0, "outbox": [], "events": [], "transitions": [] },
			"%s packet over local cap rejected atomically" % label,
		)


func _datagram_bounds_checks(context: RefCounted) -> void:
	var roster_local: Array[PackedByteArray] = []
	for slot: int in range(7):
		roster_local.append(_id(1))
	roster_local.append(_id(2))
	var roster_remote: Array[PackedByteArray] = [_id(1)]
	for slot: int in range(7):
		roster_remote.append(_id(2))
	var local8: T.Message = _datagram_message(1, 9, roster_local)
	var remote8: T.Message = _datagram_message(1, 9, roster_remote)
	var sink8: Sink = Sink.new()
	var configure_cases: Array = [
		[local8, "local-dominant", 185, I.Code.INVALID_ARGUMENT],
		[local8, "local-dominant", 186, I.Code.OK],
		[remote8, "remote-dominant", 185, I.Code.INVALID_ARGUMENT],
		[remote8, "remote-dominant", 186, I.Code.OK],
	]
	for row: Array in configure_cases:
		var options: H.Options = H.Options.new()
		options.roundtrips = 1
		options.max_packet_bytes = row[2]
		context.equal(E.new().configure(row[0], _id(2), options, I.Options.new(), sink8.accept), row[3], "8-player %s width-9 cap %d boundary" % [row[1], row[2]])
	var remote_sink: Sink = Sink.new()
	var remote_endpoint: E = _datagram_endpoint(remote_sink, 9, 190, 2000, roster_remote)
	var remote_rows: Array[PackedByteArray] = _datagram_rows(9, 9, 4)
	var remote_expected: PackedByteArray = PackedByteArray()
	for index: int in range(8):
		remote_expected.append_array(remote_rows[index])
	var remote_submit: int = remote_endpoint.submit_frames(0, remote_rows, _statuses(8), 10, 8)
	context.equal(remote_submit, I.Code.OK, "remote-dominant tight-cap submit accepted")
	if remote_submit == I.Code.OK:
		var remote_packets: Array[PackedByteArray] = remote_endpoint.drain_outbox()
		context.equal(remote_packets.size(), 1, "remote-dominant tight-cap emits one packet")
		if remote_packets.size() == 1:
			var remote_result: T.Result = Codec.decode(remote_packets[0], _datagram_limits(9, 65536, 8))
			var remote_fields: Dictionary = { "code": remote_result.code }
			if remote_result.code == T.Code.OK:
				remote_fields["size"] = remote_packets[0].size()
				remote_fields["frame_count"] = remote_result.message.frame_count
				remote_fields["status_count"] = remote_result.message.statuses.size()
				remote_fields["data"] = remote_result.message.data
			context.equal(
				remote_fields,
				{ "code": T.Code.OK, "size": 189, "frame_count": 8, "status_count": 8, "data": remote_expected },
				"remote-dominant tight-cap packet uses local-slot overhead",
			)
			var remote_status: Dictionary = remote_endpoint.status()
			var remote_pending: Dictionary = remote_status.get("pending", { }) if remote_status.get("pending", null) is Dictionary else { }
			var remote_pending_keys: Array = remote_pending.keys()
			remote_pending_keys.sort()
			var remote_expected_pending: Array[int] = []
			for index: int in range(9):
				remote_expected_pending.append(index)
			context.equal(
				{
					"pending_frames": remote_status.get("pending_frames", -1),
					"pending_keys": remote_pending_keys,
					"last_sent_frame": remote_status.get("last_sent_frame", -1),
					"last_submitted_frame": remote_status.get("last_submitted_frame", -1),
				},
				{ "pending_frames": 9, "pending_keys": remote_expected_pending, "last_sent_frame": 7, "last_submitted_frame": 8 },
				"remote-dominant tight-cap frontier distinguishes eight-frame batch",
			)
	var option_cases: Array = [[43, false], [44, true], [1048576, true], [1048577, false]]
	for row: Array in option_cases:
		var options: H.Options = H.Options.new()
		options.max_packet_bytes = row[0]
		context.equal(H.valid_options(options), row[1], "handshake max packet %d validity" % row[0])
	var direct: E = E.new()
	var handshake_options: H.Options = H.Options.new()
	handshake_options.roundtrips = 1
	handshake_options.max_packet_bytes = 1200
	var roster: Array[PackedByteArray] = [_id(1), _id(2)]
	var direct_configure: int = direct.configure(_datagram_message(1, 1, roster), _id(2), handshake_options, I.Options.new(), Sink.new().accept)
	context.equal(direct_configure, I.Code.OK, "handshake fixture configures")
	if direct_configure != I.Code.OK:
		return
	var direct_status: Dictionary = direct.status()
	var direct_handshake: Dictionary = direct_status.get("handshake", { }) if direct_status.get("handshake", null) is Dictionary else { }
	context.equal(direct_handshake.get("remote_packet_bytes", -1), 1200, "local packet limit initializes negotiation")
	context.equal(direct.begin(0, _id(1, 16)), I.Code.OK, "handshake fixture begins")
	var sync_packets: Array[PackedByteArray] = direct.drain_outbox()
	context.equal(sync_packets.size(), 1, "handshake fixture emits sync request")
	if sync_packets.size() == 1:
		var sync_result: T.Result = Codec.decode(sync_packets[0], _limits(2))
		var sync_fields: Dictionary = { "code": sync_result.code }
		if sync_result.code == T.Code.OK:
			sync_fields["size"] = sync_packets[0].size()
			sync_fields["kind"] = sync_result.message.kind
			sync_fields["max_packet_bytes"] = sync_result.message.max_packet_bytes
		context.equal(sync_fields, { "code": T.Code.OK, "size": 127, "kind": T.Kind.SYNC_REQUEST, "max_packet_bytes": 1200 }, "sync request advertises local packet cap")
	var keepalive: T.Message = T.Message.new()
	keepalive.kind = T.Kind.KEEP_ALIVE
	var keepalive_44: T.Result = Codec.encode(keepalive, _limits(2))
	context.equal(keepalive_44.code, T.Code.OK, "keepalive fixture encodes")
	context.equal(keepalive_44.bytes.size(), 44, "keepalive fixture is 44 bytes")
	var bounds_limits: T.Limits = _limits(2)
	var bounds_cases: Array = [
		[43, T.Code.INVALID_LIMITS, T.Code.INVALID_LIMITS],
		[44, T.Code.OK, T.Code.OK],
		[1048576, T.Code.OK, T.Code.OK],
		[1048577, T.Code.INVALID_LIMITS, T.Code.INVALID_LIMITS],
	]
	for row: Array in bounds_cases:
		bounds_limits.max_packet_bytes = row[0]
		context.equal(
			{ "encode": Codec.encode(keepalive, bounds_limits).code, "decode": Codec.decode(keepalive_44.bytes, bounds_limits).code },
			{ "encode": row[1], "decode": row[2] },
			"codec max packet %d bounds" % row[0],
		)
	var advertised: T.Message = _datagram_message(1, 1, roster)
	var advertised_cases: Array = [[43, T.Code.INVALID_MESSAGE], [44, T.Code.OK], [1048576, T.Code.OK], [1048577, T.Code.INVALID_MESSAGE]]
	for row: Array in advertised_cases:
		advertised.max_packet_bytes = row[0]
		context.equal(Codec.encode(advertised, _limits(2)).code, row[1], "advertised sync cap %d boundary" % row[0])


func _byte_pattern(width: int, index: int, value: int = 1) -> PackedByteArray:
	var bytes: PackedByteArray = PackedByteArray()
	bytes.resize(width)
	if index >= 0 and index < width:
		bytes[index] = value
	return bytes


func _geometry_roster(local_slots: int, remote_slots: int) -> Array[PackedByteArray]:
	var roster: Array[PackedByteArray] = []
	for slot: int in range(local_slots):
		roster.append(_id(1))
	for slot: int in range(remote_slots):
		roster.append(_id(2))
	return roster


func _geometry_local(roster: Array[PackedByteArray], width: int = 1, sender: int = 1) -> T.Message:
	var local: T.Message = _local(sender, roster)
	local.config.input_width = width
	var neutral: PackedByteArray = PackedByteArray()
	neutral.resize(width)
	local.config.neutral_input = neutral
	return local


func _geometry_width(width: int) -> T.Message:
	return _geometry_local(_geometry_roster(1, 1), width)


func _geometry_config(changes: Dictionary) -> T.Message:
	var local: T.Message = _geometry_local(_geometry_roster(1, 1))
	for field: String in changes:
		local.config.set(field, changes[field])
	return local


func _geometry_handshake(cap: int = 65536) -> H.Options:
	var options: H.Options = H.Options.new()
	options.max_packet_bytes = cap
	return options


func _geometry_options(pending: int = 128, received: int = 128, buffer: int = 16777216) -> I.Options:
	var options: I.Options = I.Options.new()
	options.max_pending_frames = pending
	options.max_received_frames = received
	options.max_buffer_bytes = buffer
	return options


func _geometry_option(field: String, value: int) -> I.Options:
	var options: I.Options = I.Options.new()
	options.set(field, value)
	return options


func _assert_geometry_refused(
	context: RefCounted,
	local: T.Message,
	handshake_options: H.Options,
	options: I.Options,
	label: String,
	remote: PackedByteArray = PackedByteArray([2, 0, 0, 0, 0, 0, 0, 0]),
) -> void:
	var sink: Sink = Sink.new()
	var endpoint: E = E.new()
	var code: int = endpoint.configure(local, remote, handshake_options, options, sink.accept)
	context.equal(code, I.Code.INVALID_ARGUMENT, label)
	if code != I.Code.INVALID_ARGUMENT:
		return
	context.equal(endpoint.status(), { }, label + " leaves no state")
	context.equal(endpoint.configure(_local(), _id(2), H.Options.new(), I.Options.new(), sink.accept), I.Code.OK, label + " does not latch")


func _assert_geometry_accepted(context: RefCounted, local: T.Message, handshake_options: H.Options, options: I.Options, label: String) -> void:
	var sink: Sink = Sink.new()
	var endpoint: E = E.new()
	context.equal(endpoint.configure(local, _id(2), handshake_options, options, sink.accept), I.Code.OK, label)
	context.equal(endpoint.status().get("state", "missing"), "initializing", label + " publishes initialization")


# Value: protects=endpoint construction domains, option validator edges and retained geometry;
# fails_when=out-of-domain config, a bad option edge, a too-small retained budget, or a handshake-identity
# refusal publishes an endpoint, or accepted max fields are not preserved; why_new=capacity owns two
# individual configure bound rows and datagram_budget_accounting owns the packet-cap 185/186 and
# 43/44/1048576/1048577 edges, so this case claims the remaining domains, validator table, retained
# boundaries and handshake-result propagation; seam=none
# Pinned-only contract, cited in docs rather than asserted locally: src/network/protocol/mod.rs:823-837 rejects
# a zero-byte serialized default input (InputSerializedSizeZero) and :839-859 rejects a frame above
# rle.rs:56 DEFAULT_MAX_DECODED_LEN (64 MiB) with checked_mul; :861-869 runs both and :908 calls it from new.
# Local configure instead validates ProtocolTypes.Config domains and proves the retained rows fit; a zero-byte
# default cannot construct because input_width >= 1 and neutral_input.size() == input_width. The local 64 MiB
# frame ceiling is unreachable (maximum 7 x 65536 = 448 KiB), so the 1 MiB packet cap and 16 MiB retained
# budget are the enforced fences. The packet-cap geometry and the 175/174 minimum stay with their scopes;
# the public API cannot distinguish which refusal gate fired, so this case claims the conjunction, not order.
func _construction_geometry(context: RefCounted) -> void:
	var h: H.Options = H.Options.new()
	var i: I.Options = I.Options.new()
	var base: E = E.new()
	var base_sink: Sink = Sink.new()
	context.equal(base.configure(_geometry_local(_geometry_roster(1, 1)), _id(2), h, i, base_sink.accept), I.Code.OK, "base two-player geometry")
	context.equal(base.status().get("state", "missing"), "initializing", "base geometry publishes initialization")
	var short_neutral: T.Message = _geometry_local(_geometry_roster(1, 1), 2)
	short_neutral.config.neutral_input = PackedByteArray([0])
	var long_neutral: T.Message = _geometry_local(_geometry_roster(1, 1), 2)
	long_neutral.config.neutral_input = PackedByteArray([0, 0, 0])
	var short_roster: T.Message = _geometry_local(_geometry_roster(1, 2))
	short_roster.config.player_count = 2
	var long_roster: T.Message = _geometry_local(_geometry_roster(1, 1))
	long_roster.config.player_count = 3
	var refusals: Array = [
		["input width zero", _geometry_width(0)],
		["input width 65537", _geometry_width(65537)],
		["player count 1", _geometry_local([_id(1)])],
		["player count 9", _geometry_local(_geometry_roster(1, 8))],
		["neutral input short", short_neutral],
		["neutral input long", long_neutral],
		["roster short", short_roster],
		["roster long", long_roster],
		["fps zero", _geometry_config({ "fps": 0 })],
		["fps above u32", _geometry_config({ "fps": 4294967296 })],
		["prediction negative", _geometry_config({ "max_prediction": -1 })],
		["prediction 129", _geometry_config({ "max_prediction": 129 })],
		["delay negative", _geometry_config({ "input_delay": -1 })],
		["delay 65535", _geometry_config({ "queue_capacity": 65536, "max_prediction": 0, "input_delay": 65535 })],
		["delay above effective budget", _geometry_config({ "queue_capacity": 65536, "max_prediction": 0, "input_delay": 32768 })],
		["queue one", _geometry_config({ "queue_capacity": 1, "max_prediction": 0 })],
		["queue 65537", _geometry_config({ "queue_capacity": 65537 })],
		["queue two with default prediction", _geometry_config({ "queue_capacity": 2 })],
		["desync negative", _geometry_config({ "desync_interval": -1 })],
		["desync above u32", _geometry_config({ "desync_interval": 4294967296 })],
		["input format zero", _geometry_config({ "input_format": 0 })],
		["snapshot format zero", _geometry_config({ "snapshot_format": 0 })],
		["checksum algorithm zero", _geometry_config({ "checksum_algorithm": 0 })],
		["input format above u32", _geometry_config({ "input_format": 4294967296 })],
	]
	for row: Array in refusals:
		_assert_geometry_refused(context, row[1], h, i, row[0])
	var accepts: Array = [
		["fps one", _geometry_config({ "fps": 1 })],
		["fps u32 max", _geometry_config({ "fps": 4294967295 })],
		["prediction zero with queue two", _geometry_config({ "max_prediction": 0, "queue_capacity": 2 })],
		["prediction 128", _geometry_config({ "max_prediction": 128, "queue_capacity": 65536 })],
		["queue 65536", _geometry_config({ "queue_capacity": 65536 })],
		["input format u32 max", _geometry_config({ "input_format": 4294967295 })],
		["snapshot format u32 max", _geometry_config({ "snapshot_format": 4294967295 })],
		["checksum algorithm u32 max", _geometry_config({ "checksum_algorithm": 4294967295 })],
		["desync u32 max", _geometry_config({ "desync_interval": 4294967295 })],
		["delay at effective budget", _geometry_config({ "queue_capacity": 65536, "max_prediction": 0, "input_delay": 32767 })],
	]
	for row: Array in accepts:
		_assert_geometry_accepted(context, row[1], h, i, row[0])
	var option_edges: Array = [
		["retry_interval_us", -1, false],
		["retry_interval_us", 0, true],
		["max_input_frames", 0, false],
		["max_input_frames", 1, true],
		["max_input_frames", 128, true],
		["max_input_frames", 129, false],
		["max_pending_frames", 0, false],
		["max_pending_frames", 1, true],
		["max_pending_frames", 4096, true],
		["max_pending_frames", 4097, false],
		["max_received_frames", 0, false],
		["max_received_frames", 1, true],
		["max_received_frames", 4096, true],
		["max_received_frames", 4097, false],
		["max_outbox", 0, false],
		["max_outbox", 1, true],
		["max_outbox", 4096, true],
		["max_outbox", 4097, false],
		["max_events", 0, false],
		["max_events", 1, true],
		["max_events", 4096, true],
		["max_events", 4097, false],
		["max_transitions", 0, false],
		["max_transitions", 1, true],
		["max_transitions", 4096, true],
		["max_transitions", 4097, false],
		["max_buffer_bytes", 0, false],
		["max_buffer_bytes", 1, true],
		["max_buffer_bytes", 16777216, true],
		["max_buffer_bytes", 16777217, false],
	]
	for row: Array in option_edges:
		var options: I.Options = I.Options.new()
		options.set(row[0], row[1])
		context.equal(I.valid_options(options), row[2], "%s %d validity" % [row[0], row[1]])
	for field: String in ["max_outbox", "max_events", "max_transitions"]:
		_assert_geometry_refused(context, _geometry_local(_geometry_roster(1, 1)), h, _geometry_option(field, 0), field + " zero configure")
		_assert_geometry_accepted(context, _geometry_local(_geometry_roster(1, 1)), h, _geometry_option(field, 1), field + " one configure")
	var heavy: T.Message = _geometry_local(_geometry_roster(7, 1), 9)
	var light: T.Message = _geometry_local(_geometry_roster(1, 7), 9)
	_assert_geometry_refused(context, heavy, h, _geometry_options(1, 1, 134), "seven-local retained 134")
	_assert_geometry_accepted(context, heavy, h, _geometry_options(1, 1, 135), "seven-local retained 135")
	_assert_geometry_refused(context, light, h, _geometry_options(1, 1, 80), "one-local retained 80")
	_assert_geometry_accepted(context, light, h, _geometry_options(1, 1, 81), "one-local retained 81")
	var compat: T.Message = _geometry_local(_geometry_roster(1, 1))
	compat.min_compat_version = 2
	var feature: T.Message = _geometry_local(_geometry_roster(1, 1))
	feature.features = 4
	var zero_session: T.Message = _geometry_local(_geometry_roster(1, 1))
	zero_session.session_id = _byte_pattern(16, -1)
	var zero_connection: T.Message = _geometry_local(_geometry_roster(1, 1))
	zero_connection.connection_id = _byte_pattern(8, -1)
	for row: Array in [
		["handshake compatibility refusal", compat],
		["handshake feature refusal", feature],
		["handshake session refusal", zero_session],
		["handshake connection refusal", zero_connection],
	]:
		_assert_geometry_refused(context, row[1], h, i, row[0])
	var wide: E = E.new()
	var wide_sink: Sink = Sink.new()
	context.equal(wide.configure(_geometry_width(65536), _id(2), _geometry_handshake(65662), _geometry_options(1, 1), wide_sink.accept), I.Code.OK, "input width 65536")
	context.equal(wide.begin(0, _id(1, 16)), I.Code.OK, "maximum width begins")
	var wide_out: Array[PackedByteArray] = wide.drain_outbox()
	context.equal(wide_out.size(), 1, "maximum width sends one request")
	if wide_out.size() == 1:
		context.equal(wide_out[0].size(), 65662, "maximum width request exact size")
		var wide_limits: T.Limits = T.Limits.new()
		wide_limits.player_count = 2
		wide_limits.input_width = 65536
		wide_limits.max_packet_bytes = 65662
		var wide_result: T.Result = Codec.decode(wide_out[0], wide_limits)
		context.equal(wide_result.code, T.Code.OK, "maximum width decodes")
		if wide_result.code == T.Code.OK:
			context.equal(wide_result.message.config.input_width, 65536, "maximum width preserved")
			context.equal(wide_result.message.config.neutral_input.size(), 65536, "maximum neutral preserved")
	var maxed: T.Message = _geometry_config(
		{
			"fps": 4294967295,
			"input_format": 4294967295,
			"snapshot_format": 4294967295,
			"checksum_algorithm": 4294967295,
			"desync_interval": 4294967295,
			"queue_capacity": 65536,
			"max_prediction": 0,
			"input_delay": 32767,
		}
	)
	var maxed_endpoint: E = E.new()
	var maxed_sink: Sink = Sink.new()
	context.equal(maxed_endpoint.configure(maxed, _id(2), h, _geometry_options(1, 1), maxed_sink.accept), I.Code.OK, "maximum config fields configure")
	context.equal(maxed_endpoint.begin(0, _id(1, 16)), I.Code.OK, "maximum config fields begin")
	var maxed_out: Array[PackedByteArray] = maxed_endpoint.drain_outbox()
	context.equal(maxed_out.size(), 1, "maximum config fields send one request")
	if maxed_out.size() == 1:
		var maxed_result: T.Result = Codec.decode(maxed_out[0], _limits(2))
		context.equal(maxed_result.code, T.Code.OK, "maximum config fields decode")
		if maxed_result.code == T.Code.OK:
			context.equal(maxed_result.message.config.fps, 4294967295, "maximum fps preserved")
			context.equal(maxed_result.message.config.input_format, 4294967295, "maximum input format preserved")
			context.equal(maxed_result.message.config.snapshot_format, 4294967295, "maximum snapshot format preserved")
			context.equal(maxed_result.message.config.checksum_algorithm, 4294967295, "maximum checksum algorithm preserved")
			context.equal(maxed_result.message.config.desync_interval, 4294967295, "maximum desync preserved")
			context.equal(maxed_result.message.config.queue_capacity, 65536, "maximum queue preserved")
			context.equal(maxed_result.message.config.max_prediction, 0, "minimum prediction preserved")
			context.equal(maxed_result.message.config.input_delay, 32767, "maximum delay preserved")
	var sink: Sink = Sink.new()
	var endpoint: E = E.new()
	context.equal(endpoint.configure(_geometry_width(0), _id(2), h, i, sink.accept), I.Code.INVALID_ARGUMENT, "refusal precedes recovery")
	context.equal(endpoint.status(), { }, "refusal publishes nothing")
	context.equal(sink.calls, 0, "refusal never calls the sink")
	context.equal(endpoint.configure(_geometry_local(_geometry_roster(1, 1)), _id(2), h, i, sink.accept), I.Code.OK, "corrected geometry configures")
	context.equal(endpoint.begin(0, _id(1, 16)), I.Code.OK, "corrected geometry begins")
	context.equal(endpoint.drain_outbox().size(), 1, "corrected geometry publishes one request")
	context.equal(sink.calls, 0, "construction never calls the sink")


# Value: protects=configure refuses a failed local round trip before latching;
# fails_when=a failed decode returns OK, latches the handshake, or blocks recovery;
# why_new=#787 construction audit follow-up; seam=protected _decode_local override
func _decode_preflight(context: RefCounted) -> void:
	var endpoint: FailingDecodeEndpoint = FailingDecodeEndpoint.new()
	var sink: Sink = Sink.new()
	var local: T.Message = _local()
	var handshake_options: H.Options = H.Options.new()
	var options: I.Options = I.Options.new()
	endpoint.remaining_failures = 1
	context.equal(endpoint.configure(local, _id(2), handshake_options, options, sink.accept), I.Code.INVALID_ARGUMENT, "failed local decode refuses configure")
	context.equal(endpoint.status(), { }, "failed local decode latches no state")
	context.equal(endpoint._handshake == null, true, "failed local decode latches no handshake")
	context.equal(endpoint._limits == null, true, "failed local decode latches no limits")
	context.equal(endpoint._local == null, true, "failed local decode latches no local message")
	context.equal(endpoint.configure(local, _id(2), handshake_options, options, sink.accept), I.Code.OK, "refused configure is reconfigure-able")
	context.equal(endpoint.status().get("state", "missing"), "initializing", "reconfigure latches initialization")
	context.equal(endpoint._handshake != null and endpoint._limits != null and endpoint._local != null, true, "reconfigure latches the gate outputs")
	context.equal(endpoint.begin(0, _id(1, 16)), I.Code.OK, "reconfigured endpoint begins")
	context.equal(endpoint.drain_outbox().size(), 1, "reconfigured endpoint publishes one request")
	context.equal(sink.calls, 0, "configure never calls the sink")
