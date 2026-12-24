extends RefCounted

# Value: protects=running controls and strict liveness; fails_when=controls are ignored; why_new=P4 lifecycle; seam=none
const E = preload("res://addons/fortress_rollback/protocol/input_endpoint.gd")
const I = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")
const T = preload("res://addons/fortress_rollback/protocol/protocol_types.gd")
const Codec = preload("res://addons/fortress_rollback/protocol/protocol_codec.gd")
const L = preload("res://addons/fortress_rollback/protocol/lifecycle_types.gd")
const H = preload("res://addons/fortress_rollback/protocol/handshake_types.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")
const Fixture = preload("res://tests/unit/test_input_endpoint.gd")
const PeerFixture = preload("res://tests/unit/test_peer_session.gd")


func cases() -> PackedStringArray:
	return PackedStringArray(
		[
			"control_receive",
			"strict_timers",
			"liveness",
			"quality",
			"quality_cadence",
			"quality_rtt_advantage",
			"checksum_goodbye",
			"capacity",
			"pacing",
			"long_running",
			"retention_failure",
			"status_nudge_capacity",
			"disconnect_shutdown",
		]
	)


func run_case(_name: String, context: RefCounted) -> void:
	if _name != "control_receive":
		call("_" + _name, context)
		context.finish()
		return
	var fixture: RefCounted = Fixture.new()
	var sink: RefCounted = Fixture.Sink.new()
	var endpoint: E = _ready(fixture, sink)
	var message: T.Message = fixture._local(2)
	message.kind = T.Kind.QUALITY_REPORT
	message.frame_advantage = 7
	message.token[15] = 255
	context.equal(endpoint.receive(fixture._encode(message), fixture._id(2), 2), I.Code.OK, "running quality reports are accepted")
	var packets: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "report echoes full timestamp")
	if not packets.is_empty():
		context.equal(fixture._decoded(packets[0]).token, message.token, "wide echo preserved")
	context.finish()


func _ready(fixture: RefCounted, sink: RefCounted, options: L.Options = null, inputs: I.Options = null, begin_us: int = 0) -> E:
	var endpoint: E = E.new()
	_start(fixture, endpoint, sink.accept, options, inputs, begin_us)
	return endpoint


func _start(fixture: RefCounted, endpoint: E, accept: Callable, options: L.Options = null, inputs: I.Options = null, begin_us: int = 0) -> void:
	var handshake: H.Options = H.Options.new()
	handshake.roundtrips = 1
	endpoint.configure(fixture._local(), fixture._id(2), handshake, inputs if inputs != null else I.Options.new(), accept, options if options != null else L.Options.new())
	endpoint.begin(begin_us, fixture._id(1, 16))
	endpoint.drain_outbox()
	var reply: T.Message = fixture._local(2)
	reply.kind = T.Kind.SYNC_REPLY
	reply.token = fixture._id(1, 16)
	endpoint.receive(fixture._encode(reply), fixture._id(2), begin_us + 1)
	endpoint.drain_events()
	endpoint.drain_transitions()


func _message(fixture: RefCounted, kind: int) -> T.Message:
	var result: T.Message = fixture._local(2)
	result.kind = kind
	return result


func _strict_timers(context: RefCounted) -> void:
	var f: RefCounted = Fixture.new()
	var options: L.Options = L.Options.new()
	var endpoint: E = _ready(f, Fixture.Sink.new(), options)
	context.equal(endpoint.poll(200000), I.Code.OK, "quality equality does not fire")
	context.equal(endpoint.drain_outbox().size(), 0, "strict timer equality")
	context.equal(endpoint.poll(200001), I.Code.OK, "quality strict boundary")
	var packets: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "quality suppresses keepalive")
	context.equal(f._decoded(packets[0]).kind, T.Kind.QUALITY_REPORT, "quality before keepalive")
	context.equal(f._decoded(packets[0]).token.decode_s64(0), 200, "own elapsed integer milliseconds")
	endpoint.drain_events()
	context.equal(endpoint.poll(500001), I.Code.OK, "notify exact boundary")
	context.equal(endpoint.drain_events().size(), 0, "no interruption at equality")
	endpoint.drain_outbox()
	endpoint.poll(500002)
	context.equal(endpoint.drain_events(), [{ "kind": "network_interrupted", "disconnect_timeout_ms": 1500 }], "notify remaining constant")
	endpoint.drain_outbox()
	endpoint.poll(2000001)
	context.equal(endpoint.status().state, "running", "timeout equality still runs")
	endpoint.drain_outbox()
	context.equal(endpoint.poll(2000002), I.Code.OK, "timeout strict boundary")
	context.equal(endpoint.drain_events(), [{ "kind": "disconnected", "reason": "timeout" }], "timeout emits once")
	context.equal(endpoint.status().state, "terminated", "fixed membership closes on timeout")
	context.equal(endpoint.poll(2000003), I.Code.TERMINATED, "terminal cannot resurrect")
	options.quality_report_interval_us = 1000000
	endpoint = _ready(f, Fixture.Sink.new(), options)
	endpoint.poll(200001)
	context.equal(f._decoded(endpoint.drain_outbox()[0]).kind, T.Kind.KEEP_ALIVE, "independent keepalive cadence")
	var sink: RefCounted = Fixture.Sink.new()
	endpoint = _ready(f, sink, options)
	endpoint.submit(0, PackedByteArray([1]), f._statuses(), 2)
	endpoint.drain_outbox()
	for now: int in [200003, 400004]:
		endpoint.poll(now)
		var retry: Array[PackedByteArray] = endpoint.drain_outbox()
		context.equal(retry.size(), 1, "input retry suppresses keepalive in same service")
		context.equal(f._decoded(retry[0]).kind, T.Kind.INPUT, "input retry is the sent message")
	endpoint = _ready(f, sink, options)
	var request: T.Message = f._local(2)
	context.equal(endpoint.receive(f._encode(request), f._id(2), 200000), I.Code.OK, "running handshake request is accepted")
	context.equal(endpoint.drain_outbox().size(), 1, "running handshake request sends its reply")
	context.equal(endpoint.poll(200001), I.Code.OK, "service immediately after handshake reply")
	context.equal(endpoint.drain_outbox().size(), 0, "handshake reply postpones keepalive")


func _liveness(context: RefCounted) -> void:
	var f: RefCounted = Fixture.new()
	var endpoint: E = _ready(f, Fixture.Sink.new())
	endpoint.poll(500002)
	endpoint.drain_outbox()
	endpoint.drain_events()
	var before: Dictionary = endpoint.status()
	var message: T.Message = _message(f, T.Kind.KEEP_ALIVE)
	message.connection_id[0] += 1
	context.equal(endpoint.receive(f._encode(message), f._id(2), 600000), I.Code.WRONG_CONNECTION, "wrong era cannot refresh liveness")
	context.equal(endpoint.status(), before, "rejected era preserves clock")
	context.equal(endpoint.receive(PackedByteArray([1]), f._id(2), 600000), I.Code.INVALID_PACKET, "invalid body")
	context.equal(endpoint.status(), before, "invalid body preserves clocks")
	message.connection_id = f._id(20)
	context.equal(endpoint.receive(f._encode(message), f._id(2), 600000), I.Code.OK, "keepalive resumes")
	context.equal(endpoint.drain_events(), [{ "kind": "network_resumed" }], "resume once")
	context.equal(endpoint.status().last_recv_us, 600000, "accepted packet refreshes liveness")
	endpoint.receive(f._encode(message), f._id(2), 600001)
	context.equal(endpoint.drain_events().size(), 0, "duplicate connected traffic emits no resume")
	var ack: T.Message = _message(f, T.Kind.INPUT_ACK)
	ack.ack_frame = 2147483647
	endpoint.receive(f._encode(ack), f._id(2), 700000)
	context.equal(endpoint.status().last_recv_us, 700000, "valid future ACK is ignored but remains liveness evidence")
	context.equal(endpoint.status().last_acked_frame, -1, "future ACK cannot consume input")


func _quality(context: RefCounted) -> void:
	var f: RefCounted = Fixture.new()
	var endpoint: E = _ready(f, Fixture.Sink.new())
	endpoint.poll(200001)
	var sent: T.Message = f._decoded(endpoint.drain_outbox()[0])
	var reply: T.Message = _message(f, T.Kind.QUALITY_REPLY)
	reply.token = sent.token
	context.equal(endpoint.receive(f._encode(reply), f._id(2), 250001), I.Code.OK, "known quality echo")
	context.equal(endpoint.status().round_trip_time_ms, 50, "RTT uses own echoed timestamp")
	endpoint.receive(f._encode(reply), f._id(2), 300001)
	context.equal(endpoint.status().round_trip_time_ms, 100, "duplicate echo re-measures against the current clock")
	reply.token[15] = 255
	endpoint.receive(f._encode(reply), f._id(2), 310001)
	context.equal(endpoint.status().round_trip_time_ms, 0, "wide/future pong saturates to a harmless zero")
	reply.token[15] = 0
	reply.token[7] = 128
	endpoint.receive(f._encode(reply), f._id(2), 320001)
	context.equal(endpoint.status().round_trip_time_ms, 0, "u64-wrapped pong saturates to a harmless zero")
	context.equal(endpoint.poll(310001.0), I.Code.INVALID_ARGUMENT, "float time rejected")
	context.equal(endpoint.poll(310000), I.Code.INVALID_ARGUMENT, "clock cannot rewind")


func _token(low: int, high: int = 0) -> PackedByteArray:
	var result: PackedByteArray = PackedByteArray()
	result.resize(16)
	result.encode_s64(0, low)
	result.encode_s64(8, high)
	return result


func _quality_packet(f: RefCounted, kind: int, advantage: int = 0, token: PackedByteArray = PackedByteArray()) -> PackedByteArray:
	var message: T.Message = _message(f, kind)
	if kind == T.Kind.QUALITY_REPORT:
		message.frame_advantage = advantage
	message.token = token if not token.is_empty() else _token(0)
	return f._encode(message)


func _quality_field_packet(f: RefCounted, kind: int, field: String, value: PackedByteArray) -> PackedByteArray:
	var message: T.Message = _message(f, kind)
	message.token = _token(13)
	message.set(field, value)
	return f._encode(message)


func _quality_wire_variant(packet: PackedByteArray, length: int) -> PackedByteArray:
	var result: PackedByteArray = packet.duplicate()
	while result.size() < Codec.HEADER_BYTES + length:
		result.append(0)
	if result.size() > Codec.HEADER_BYTES + length:
		result.resize(Codec.HEADER_BYTES + length)
	result.encode_u32(Codec.HEADER_BYTES - 4, length)
	return result


func _decoded_packet(context: RefCounted, packet: PackedByteArray, label: String) -> T.Message:
	var limits: T.Limits = T.Limits.new()
	limits.player_count = 2
	var result: T.Result = Codec.decode(packet, limits)
	context.equal(result.code, T.Code.OK, label + " decodes")
	if result.code != T.Code.OK:
		return T.Message.new()
	return result.message


# Value: protects=FRGP v3 kind 5/6 quality wire, signed i16 and 128-bit token; fails_when=wire layout or token bounds drift; why_new=no case pins quality codec bounds; seam=none
func _quality_wire_checks(context: RefCounted, f: RefCounted) -> void:
	var limits: T.Limits = f._limits(2)
	var pattern: PackedByteArray = "ffeeddccbbaa99887766554433221100".hex_decode()
	var full: PackedByteArray = PackedByteArray()
	full.resize(16)
	full.fill(255)
	var report_packet: PackedByteArray = PackedByteArray()
	var report_rows: Array[Dictionary] = [
		{ "value": -32768, "body": PackedByteArray([0, 128]), "token": pattern },
		{ "value": 32767, "body": PackedByteArray([255, 127]), "token": full },
	]
	for row: Dictionary in report_rows:
		var value: int = row.value
		var body: PackedByteArray = row.body
		var row_token: PackedByteArray = row.token
		var message: T.Message = _message(f, T.Kind.QUALITY_REPORT)
		message.frame_advantage = value
		message.token = row_token
		var encoded: T.Result = Codec.encode(message, limits)
		context.equal(encoded.code, T.Code.OK, "quality report i16 %d encodes" % value)
		if encoded.code != T.Code.OK:
			continue
		var packet: PackedByteArray = encoded.bytes
		if value == -32768:
			report_packet = packet
		context.equal(packet.size(), 62, "quality report i16 %d packet size" % value)
		context.equal(packet.slice(0, 4), PackedByteArray([70, 82, 71, 80]), "quality report i16 %d FRGP magic" % value)
		context.equal(packet.slice(4, 6), PackedByteArray([3, 0]), "quality report i16 %d FRGP v3" % value)
		context.equal(packet[6], T.Kind.QUALITY_REPORT, "quality report i16 %d kind tag" % value)
		context.equal(packet[7], 0, "quality report i16 %d flags" % value)
		context.equal(packet.slice(8, 24), f._id(9, 16), "quality report i16 %d session" % value)
		context.equal(packet.slice(24, 32), f._id(2), "quality report i16 %d sender" % value)
		context.equal(packet.slice(32, 40), f._id(20), "quality report i16 %d connection" % value)
		context.equal(packet.slice(40, 44), PackedByteArray([18, 0, 0, 0]), "quality report i16 %d body length" % value)
		context.equal(packet.slice(44, 46), body, "quality report i16 %d signed bytes" % value)
		context.equal(packet.slice(46, 62), row_token, "quality report i16 %d token bytes" % value)
		var decoded: T.Result = Codec.decode(packet, limits)
		context.equal(decoded.code, T.Code.OK, "quality report i16 %d decodes" % value)
		if decoded.code == T.Code.OK:
			context.equal(decoded.message.kind, T.Kind.QUALITY_REPORT, "quality report i16 %d decoded kind" % value)
			context.equal(decoded.message.frame_advantage, value, "quality report i16 %d round-trips" % value)
			context.equal(decoded.message.token, row_token, "quality report i16 %d token round-trips" % value)
	var reply_message: T.Message = _message(f, T.Kind.QUALITY_REPLY)
	reply_message.token = pattern
	var encoded_reply: T.Result = Codec.encode(reply_message, limits)
	context.equal(encoded_reply.code, T.Code.OK, "quality reply encodes")
	var reply_packet: PackedByteArray = encoded_reply.bytes
	if encoded_reply.code == T.Code.OK:
		context.equal(reply_packet.size(), 60, "quality reply packet size")
		context.equal(reply_packet.slice(0, 4), PackedByteArray([70, 82, 71, 80]), "quality reply FRGP magic")
		context.equal(reply_packet.slice(4, 6), PackedByteArray([3, 0]), "quality reply FRGP v3")
		context.equal(reply_packet[6], T.Kind.QUALITY_REPLY, "quality reply kind tag")
		context.equal(reply_packet[7], 0, "quality reply flags")
		context.equal(reply_packet.slice(8, 24), f._id(9, 16), "quality reply session")
		context.equal(reply_packet.slice(24, 32), f._id(2), "quality reply sender")
		context.equal(reply_packet.slice(32, 40), f._id(20), "quality reply connection")
		context.equal(reply_packet.slice(40, 44), PackedByteArray([16, 0, 0, 0]), "quality reply body length")
		context.equal(reply_packet.slice(44, 60), pattern, "quality reply token bytes")
		var decoded_reply: T.Result = Codec.decode(reply_packet, limits)
		context.equal(decoded_reply.code, T.Code.OK, "quality reply decodes")
		if decoded_reply.code == T.Code.OK:
			context.equal(decoded_reply.message.kind, T.Kind.QUALITY_REPLY, "quality reply decoded kind")
			context.equal(decoded_reply.message.token, pattern, "quality reply token round-trips")
	if not report_packet.is_empty() and not reply_packet.is_empty():
		context.equal(Codec.quality_token(report_packet, T.Kind.QUALITY_REPORT), pattern, "quality_token reads report token")
		context.equal(Codec.quality_token(reply_packet, T.Kind.QUALITY_REPLY), pattern, "quality_token reads reply token")
		context.equal(Codec.quality_token(report_packet, T.Kind.QUALITY_REPLY).is_empty(), true, "quality_token wrong kind")
		context.equal(Codec.quality_token(report_packet.slice(0, 61), T.Kind.QUALITY_REPORT).is_empty(), true, "quality_token truncated")
		var wrong_report_kind: PackedByteArray = report_packet.duplicate()
		wrong_report_kind[6] = T.Kind.QUALITY_REPLY
		context.equal(Codec.quality_token(wrong_report_kind, T.Kind.QUALITY_REPORT).is_empty(), true, "quality_token same-length report wrong kind")
		var wrong_reply_kind: PackedByteArray = reply_packet.duplicate()
		wrong_reply_kind[6] = T.Kind.QUALITY_REPORT
		context.equal(Codec.quality_token(wrong_reply_kind, T.Kind.QUALITY_REPLY).is_empty(), true, "quality_token same-length reply wrong kind")
	for bad: int in [-32769, 32768]:
		var message: T.Message = _message(f, T.Kind.QUALITY_REPORT)
		message.frame_advantage = bad
		context.equal(Codec.encode(message, limits).code, T.Code.INVALID_MESSAGE, "quality frame advantage %d rejected" % bad)
	for kind: int in [T.Kind.QUALITY_REPORT, T.Kind.QUALITY_REPLY]:
		for width: int in [0, 15, 17]:
			var message: T.Message = _message(f, kind)
			message.token = PackedByteArray()
			message.token.resize(width)
			context.equal(Codec.encode(message, limits).code, T.Code.INVALID_MESSAGE, "quality token width %d kind %d rejected" % [width, kind])
	var report_short: PackedByteArray = report_packet.slice(0, 61)
	var report_trailing: PackedByteArray = report_packet.duplicate()
	report_trailing.append(0)
	var reply_short: PackedByteArray = reply_packet.slice(0, 59)
	var reply_trailing: PackedByteArray = reply_packet.duplicate()
	reply_trailing.append(0)
	var malformed: Array[Dictionary] = [
		{ "label": "report truncated header", "packet": report_packet.slice(0, 43) },
		{ "label": "report truncated token", "packet": report_short },
		{ "label": "report zero body", "packet": _quality_wire_variant(report_packet, 0) },
		{ "label": "report body 16", "packet": _quality_wire_variant(report_packet, 16) },
		{ "label": "report token width 15", "packet": _quality_wire_variant(report_packet, 17) },
		{ "label": "report body 19", "packet": _quality_wire_variant(report_packet, 19) },
		{ "label": "report trailing byte", "packet": report_trailing },
		{ "label": "reply truncated header", "packet": reply_packet.slice(0, 43) },
		{ "label": "reply truncated token", "packet": reply_short },
		{ "label": "reply zero body", "packet": _quality_wire_variant(reply_packet, 0) },
		{ "label": "reply token width 15", "packet": _quality_wire_variant(reply_packet, 15) },
		{ "label": "reply body 17", "packet": _quality_wire_variant(reply_packet, 17) },
		{ "label": "reply trailing byte", "packet": reply_trailing },
	]
	var sink: RefCounted = Fixture.Sink.new()
	var endpoint: E = _ready(f, sink)
	var before: Dictionary = endpoint.status()
	for row: Dictionary in malformed:
		var label: String = row.label
		var packet: PackedByteArray = row.packet
		context.equal(Codec.decode(packet, limits).code, T.Code.INVALID_PACKET, label + " codec rejects")
		context.equal(endpoint.receive(packet, f._id(2), 2), I.Code.INVALID_PACKET, label + " endpoint rejects")
		f._assert_preserved(context, endpoint, sink, before, label + " rejection is atomic")
	context.equal(endpoint.status().remote_frame_advantage, 0, "malformed quality never changes advantage")


# Value: protects=nonzero origin, strict timer, floor millis, send refresh and clamp; fails_when=token/clamp/timer drift; why_new=no case drives clamp; seam=none
func _quality_timer_clamp_checks(context: RefCounted, f: RefCounted) -> void:
	var zero_tail: PackedByteArray = PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0])
	var rows: Array[Dictionary] = [
		{ "label": "quality equality silent", "begin": 123456, "poll": 323456, "due": false, "token": -1, "last_quality": 123456, "last_send": 123456 },
		{ "label": "quality one microsecond due", "begin": 123456, "poll": 323457, "due": true, "token": 200, "last_quality": 323457, "last_send": 323457 },
		{ "label": "quality token floors millis", "begin": 123456, "poll": 324455, "due": true, "token": 200, "last_quality": 324455, "last_send": 324455 },
	]
	for row: Dictionary in rows:
		var label: String = row.label
		var begin_us: int = row.begin
		var poll_us: int = row.poll
		var endpoint: E = _ready(f, Fixture.Sink.new(), null, null, begin_us)
		var before: Dictionary = endpoint.status()
		context.equal(before.clock_origin_us, begin_us, label + " records begin origin")
		context.equal(before.last_quality_us, begin_us, label + " starts quality timer at origin")
		context.equal(before.last_send_us, begin_us, label + " starts send clock at origin")
		context.equal(before.last_recv_us, begin_us + 1, label + " sync reply refreshes receive")
		context.equal(endpoint.poll(poll_us), I.Code.OK, label + " poll")
		var packets: Array[PackedByteArray] = endpoint.drain_outbox()
		var status: Dictionary = endpoint.status()
		context.equal(status.now_us, poll_us, label + " advances operation clock")
		context.equal(status.last_quality_us, int(row.last_quality), label + " quality timer")
		context.equal(status.last_send_us, int(row.last_send), label + " send clock")
		context.equal(status.last_recv_us, begin_us + 1, label + " poll preserves receive clock")
		context.equal(endpoint.drain_events().size(), 0, label + " emits no event")
		if not bool(row.due):
			context.equal(packets.size(), 0, label + " emits no packet")
			continue
		context.equal(packets.size(), 1, label + " emits one packet")
		if packets.is_empty():
			continue
		var report: T.Message = _decoded_packet(context, packets[0], label + " quality report")
		context.equal(report.kind, T.Kind.QUALITY_REPORT, label + " sends quality")
		context.equal(report.frame_advantage, 0, label + " default advantage")
		context.equal(report.token.decode_s64(0), int(row.token), label + " token milliseconds")
		context.equal(report.token.slice(8, 16), zero_tail, label + " high token zero")
	var suppress_options: L.Options = L.Options.new()
	suppress_options.keepalive_interval_us = 100000
	var suppressed: E = _ready(f, Fixture.Sink.new(), suppress_options, null, 123456)
	context.equal(suppressed.poll(323457), I.Code.OK, "suppression fixture polls due quality")
	var suppressed_packets: Array[PackedByteArray] = suppressed.drain_outbox()
	context.equal(suppressed_packets.size(), 1, "quality suppresses overdue keepalive")
	if not suppressed_packets.is_empty():
		var suppressed_report: T.Message = _decoded_packet(context, suppressed_packets[0], "suppressed quality report")
		context.equal(suppressed_report.kind, T.Kind.QUALITY_REPORT, "suppression sends only quality")
	context.equal(suppressed.status().last_quality_us, 323457, "suppression refreshes quality timer")
	context.equal(suppressed.status().last_send_us, 323457, "suppression refreshes send clock")
	var keepalive_options: L.Options = L.Options.new()
	keepalive_options.quality_report_interval_us = 1000000
	var keepalive: E = _ready(f, Fixture.Sink.new(), keepalive_options, null, 123456)
	context.equal(keepalive.poll(323457), I.Code.OK, "independent keepalive fixture polls")
	var keepalive_packets: Array[PackedByteArray] = keepalive.drain_outbox()
	context.equal(keepalive_packets.size(), 1, "quality not due keeps independent keepalive")
	if not keepalive_packets.is_empty():
		var keepalive_message: T.Message = _decoded_packet(context, keepalive_packets[0], "independent keepalive")
		context.equal(keepalive_message.kind, T.Kind.KEEP_ALIVE, "keepalive cadence remains")
	context.equal(keepalive.status().last_quality_us, 123456, "keepalive leaves quality timer")
	context.equal(keepalive.status().last_send_us, 323457, "keepalive refreshes send clock")
	var sink: RefCounted = Fixture.Sink.new()
	var endpoint: E = _ready(f, sink)
	context.equal(endpoint.receive(f._encode(f._input(0, PackedByteArray([1]))), f._id(2), 2), I.Code.OK, "clamp fixture retains remote frame")
	endpoint.drain_outbox()
	endpoint.drain_events()
	endpoint.drain_transitions()
	var pong: T.Message = _message(f, T.Kind.QUALITY_REPLY)
	pong.token = _token(0)
	context.equal(endpoint.receive(f._encode(pong), f._id(2), 1200000000), I.Code.OK, "clamp fixture measures large RTT")
	context.equal(endpoint.status().round_trip_time_ms, 1200000, "clamp fixture RTT integer ms")
	context.equal(endpoint.update_local_frame_advantage(0), I.Code.OK, "clamp fixture sets high advantage")
	context.equal(endpoint.status().local_frame_advantage, 36000, "clamp fixture advantage above i16")
	context.equal(endpoint.poll(1200200001), I.Code.OK, "upper clamp poll")
	var upper_packets: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(upper_packets.size(), 1, "upper clamp sends one packet")
	if not upper_packets.is_empty():
		var upper: T.Message = _decoded_packet(context, upper_packets[0], "upper clamp report")
		context.equal(upper.kind, T.Kind.QUALITY_REPORT, "upper clamp report kind")
		context.equal(upper.frame_advantage, 32767, "upper clamp report value")
		context.equal(upper_packets[0].slice(44, 46), PackedByteArray([255, 127]), "upper clamp report bytes")
		context.equal(upper.token.decode_s64(0), 1200200, "upper clamp report token")
	context.equal(endpoint.status().last_quality_us, 1200200001, "upper clamp refreshes quality timer")
	context.equal(endpoint.status().last_send_us, 1200200001, "upper clamp refreshes send clock")
	context.equal(endpoint.update_local_frame_advantage(100000), I.Code.OK, "clamp fixture sets low advantage")
	context.equal(endpoint.status().local_frame_advantage, -64000, "clamp fixture status keeps raw advantage")
	context.equal(endpoint.poll(1200400002), I.Code.OK, "lower clamp poll")
	var lower_packets: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(lower_packets.size(), 1, "lower clamp sends one packet")
	if not lower_packets.is_empty():
		var lower: T.Message = _decoded_packet(context, lower_packets[0], "lower clamp report")
		context.equal(lower.kind, T.Kind.QUALITY_REPORT, "lower clamp report kind")
		context.equal(lower.frame_advantage, -32768, "lower clamp report value")
		context.equal(lower_packets[0].slice(44, 46), PackedByteArray([0, 128]), "lower clamp report bytes")
		context.equal(lower.token.decode_s64(0), 1200400, "lower clamp report token")
	context.equal(endpoint.status().last_quality_us, 1200400002, "lower clamp refreshes quality timer")
	context.equal(endpoint.status().last_send_us, 1200400002, "lower clamp refreshes send clock")


# Value: protects=Running-only signed quality receive and verbatim single reply; fails_when=state/refusal/echo drift; why_new=quality case used only one value; seam=none
func _quality_receive_checks(context: RefCounted, f: RefCounted) -> void:
	var sink: RefCounted = Fixture.Sink.new()
	var endpoint: E = _ready(f, sink, null, null, 123456)
	var pattern: PackedByteArray = "00112233445566778899aabbccddeeff".hex_decode()
	var full: PackedByteArray = PackedByteArray()
	full.resize(16)
	full.fill(255)
	var rows: Array[Dictionary] = [
		{ "value": -32768, "token": _token(0) },
		{ "value": -1, "token": _token(-1, 0) },
		{ "value": 0, "token": _token(5, 1) },
		{ "value": 1, "token": pattern },
		{ "value": 32767, "token": full },
	]
	for row: Dictionary in rows:
		var value: int = row.value
		var row_token: PackedByteArray = row.token
		var message: T.Message = _message(f, T.Kind.QUALITY_REPORT)
		message.frame_advantage = value
		message.token = row_token
		var packet: PackedByteArray = f._encode(message)
		context.equal(endpoint.receive(packet, f._id(2), 200000), I.Code.OK, "signed quality report %d accepted" % value)
		var status: Dictionary = endpoint.status()
		context.equal(status.state, "running", "signed quality report %d stays running" % value)
		context.equal(status.remote_frame_advantage, value, "signed quality report %d assigns remote advantage" % value)
		context.equal(typeof(status.remote_frame_advantage), TYPE_INT, "signed quality report %d stores integer" % value)
		context.equal(status.last_recv_us, 200000, "signed quality report %d refreshes liveness" % value)
		context.equal(status.round_trip_time_ms, 0, "signed quality report %d leaves RTT" % value)
		var packets: Array[PackedByteArray] = endpoint.drain_outbox()
		context.equal(packets.size(), 1, "signed quality report %d queues one reply" % value)
		if not packets.is_empty():
			var reply: T.Message = _decoded_packet(context, packets[0], "signed quality report %d reply" % value)
			context.equal(reply.kind, T.Kind.QUALITY_REPLY, "signed quality report %d reply kind" % value)
			context.equal(reply.token, row_token, "signed quality report %d echoes token" % value)
			context.equal(reply.token.size(), 16, "signed quality report %d reply token width" % value)
			context.equal(packets[0].size(), 60, "signed quality report %d reply packet size" % value)
		context.equal(endpoint.drain_events().size(), 0, "signed quality report %d emits no event" % value)
		context.equal(endpoint.drain_transitions().size(), 0, "signed quality report %d records no transition" % value)


# Value: protects=Running-only quality admission and atomic refusal; fails_when=refusal mutates state or replies; why_new=quality case lacked refusal matrix; seam=none
func _quality_refusal_checks(context: RefCounted, f: RefCounted) -> void:
	_quality_state_refusals(context, f)
	_quality_packet_refusals(context, f)
	_quality_interruption_resume(context, f)
	_quality_pressure_retry(context, f)


func _quality_state_refusals(context: RefCounted, f: RefCounted) -> void:
	var kinds: Array[int] = [T.Kind.QUALITY_REPORT, T.Kind.QUALITY_REPLY]
	var names: Array[String] = ["report", "reply"]
	var handshake: H.Options = H.Options.new()
	handshake.roundtrips = 1
	var sink: RefCounted = Fixture.Sink.new()
	var endpoint: E = E.new()
	context.equal(endpoint.configure(f._local(), f._id(2), handshake, I.Options.new(), sink.accept, L.Options.new()), I.Code.OK, "initializing quality fixture configures")
	var before: Dictionary = endpoint.status()
	context.equal(before.state, "initializing", "initializing quality fixture state")
	for index: int in range(kinds.size()):
		var packet: PackedByteArray = _quality_packet(f, kinds[index], -3, _token(9))
		context.equal(endpoint.receive(packet, f._id(2), 2), I.Code.WRONG_STATE, "initializing quality %s refused" % names[index])
		f._assert_preserved(context, endpoint, sink, before, "initializing quality %s refusal preserves" % names[index])
	sink = Fixture.Sink.new()
	endpoint = E.new()
	context.equal(endpoint.configure(f._local(), f._id(2), handshake, I.Options.new(), sink.accept, L.Options.new()), I.Code.OK, "synchronizing quality fixture configures")
	context.equal(endpoint.begin(0, f._id(1, 16)), I.Code.OK, "synchronizing quality fixture begins")
	endpoint.drain_outbox()
	endpoint.drain_events()
	endpoint.drain_transitions()
	before = endpoint.status()
	context.equal(before.state, "synchronizing", "synchronizing quality fixture state")
	for index: int in range(kinds.size()):
		var packet: PackedByteArray = _quality_packet(f, kinds[index], -3, _token(9))
		context.equal(endpoint.receive(packet, f._id(2), 2), I.Code.OK, "synchronizing quality %s discards" % names[index])
		f._assert_preserved(context, endpoint, sink, before, "synchronizing quality %s discard preserves" % names[index])
	sink = Fixture.Sink.new()
	endpoint = E.new()
	context.equal(endpoint.configure(f._local(), f._id(2), handshake, I.Options.new(), sink.accept, L.Options.new()), I.Code.OK, "mismatched quality fixture configures")
	context.equal(endpoint.begin(0, f._id(1, 16)), I.Code.OK, "mismatched quality fixture begins")
	endpoint.drain_outbox()
	var reply: T.Message = _message(f, T.Kind.SYNC_REPLY)
	reply.token = f._id(1, 16)
	reply.config.fps = 30
	context.equal(endpoint.receive(f._encode(reply), f._id(2), 1), I.Code.OK, "mismatched quality fixture replies")
	endpoint.drain_outbox()
	endpoint.drain_events()
	endpoint.drain_transitions()
	before = endpoint.status()
	context.equal(before.state, "synchronizing", "mismatched quality fixture stays synchronizing")
	context.equal(before.handshake.mismatch.field, "fps", "mismatched quality fixture records mismatch")
	for index: int in range(kinds.size()):
		var packet: PackedByteArray = _quality_packet(f, kinds[index], -3, _token(9))
		context.equal(endpoint.receive(packet, f._id(2), 2), I.Code.WRONG_STATE, "mismatched quality %s refused" % names[index])
		f._assert_preserved(context, endpoint, sink, before, "mismatched quality %s refusal preserves" % names[index])
	var disabled_sink: RefCounted = Fixture.Sink.new()
	var disabled: E = f._ready(disabled_sink)
	disabled.drain_outbox()
	disabled.drain_events()
	disabled.drain_transitions()
	before = disabled.status()
	context.equal(before.state, "running", "disabled quality fixture running")
	for index: int in range(kinds.size()):
		var packet: PackedByteArray = _quality_packet(f, kinds[index], -3, _token(9))
		context.equal(disabled.receive(packet, f._id(2), 2), I.Code.UNSUPPORTED_KIND, "disabled quality %s refused" % names[index])
		f._assert_preserved(context, disabled, disabled_sink, before, "disabled quality %s refusal preserves" % names[index])
	var terminated_sink: RefCounted = Fixture.Sink.new()
	var terminated: E = _ready(f, terminated_sink)
	context.equal(terminated.close(2), I.Code.OK, "terminated quality fixture closes")
	terminated.drain_outbox()
	terminated.drain_events()
	terminated.drain_transitions()
	before = terminated.status()
	context.equal(before.state, "terminated", "terminated quality fixture state")
	for index: int in range(kinds.size()):
		var packet: PackedByteArray = _quality_packet(f, kinds[index], -3, _token(9))
		context.equal(terminated.receive(packet, f._id(2), 3), I.Code.TERMINATED, "terminated quality %s refused" % names[index])
		f._assert_preserved(context, terminated, terminated_sink, before, "terminated quality %s refusal preserves" % names[index])


func _quality_packet_refusals(context: RefCounted, f: RefCounted) -> void:
	var sink: RefCounted = Fixture.Sink.new()
	var endpoint: E = _ready(f, sink)
	var before: Dictionary = endpoint.status()
	var rows: Array[Dictionary] = []
	for kind: int in [T.Kind.QUALITY_REPORT, T.Kind.QUALITY_REPLY]:
		var name: String = "report" if kind == T.Kind.QUALITY_REPORT else "reply"
		var valid: PackedByteArray = _quality_packet(f, kind, -5, _token(11))
		var trailing: PackedByteArray = valid.duplicate()
		trailing.append(0)
		rows.append({ "label": name + " wrong attributed sender", "packet": valid, "sender": f._id(3), "now": 2, "code": I.Code.WRONG_SOURCE })
		rows.append(
			{ "label": name + " wrong header sender", "packet": _quality_field_packet(f, kind, "sender_id", f._id(3)), "sender": f._id(2), "now": 2, "code": I.Code.WRONG_SOURCE }
		)
		rows.append(
			{
				"label": name + " wrong header session",
				"packet": _quality_field_packet(f, kind, "session_id", f._id(8, 16)),
				"sender": f._id(2),
				"now": 2,
				"code": I.Code.WRONG_SOURCE,
			}
		)
		rows.append(
			{
				"label": name + " zero connection",
				"packet": _quality_field_packet(f, kind, "connection_id", f._id(0)),
				"sender": f._id(2),
				"now": 2,
				"code": I.Code.WRONG_CONNECTION,
			}
		)
		rows.append(
			{
				"label": name + " stale connection",
				"packet": _quality_field_packet(f, kind, "connection_id", f._id(21)),
				"sender": f._id(2),
				"now": 2,
				"code": I.Code.WRONG_CONNECTION,
			}
		)
		rows.append({ "label": name + " decode failure", "packet": PackedByteArray([1]), "sender": f._id(2), "now": 2, "code": I.Code.INVALID_PACKET })
		rows.append({ "label": name + " truncated packet", "packet": valid.slice(0, valid.size() - 1), "sender": f._id(2), "now": 2, "code": I.Code.INVALID_PACKET })
		rows.append({ "label": name + " trailing packet", "packet": trailing, "sender": f._id(2), "now": 2, "code": I.Code.INVALID_PACKET })
		rows.append({ "label": name + " regressed clock", "packet": valid, "sender": f._id(2), "now": 0, "code": I.Code.INVALID_ARGUMENT })
	rows.append(
		{ "label": "report non-byte sender", "packet": _quality_packet(f, T.Kind.QUALITY_REPORT, 3, _token(12)), "sender": "sender", "now": 2, "code": I.Code.INVALID_ARGUMENT }
	)
	for row: Dictionary in rows:
		var label: String = row.label
		var packet: PackedByteArray = row.packet
		context.equal(endpoint.receive(packet, row.sender, int(row.now)), int(row.code), label + " code")
		f._assert_preserved(context, endpoint, sink, before, label + " preserves status, queues and sink")
	context.equal(endpoint.status().remote_frame_advantage, 0, "packet refusals never update advantage")
	context.equal(endpoint.drain_outbox().size(), 0, "packet refusals never queue reply")


func _quality_interruption_resume(context: RefCounted, f: RefCounted) -> void:
	var sink: RefCounted = Fixture.Sink.new()
	var endpoint: E = _ready(f, sink)
	context.equal(endpoint.poll(500002), I.Code.OK, "interrupted quality fixture polls")
	endpoint.drain_outbox()
	var warning: Array[Dictionary] = endpoint.drain_events()
	context.equal(warning.size(), 1, "interrupted quality fixture warns")
	if warning.size() == 1:
		context.equal(warning[0], { "kind": "network_interrupted", "disconnect_timeout_ms": 1500 }, "interrupted quality warning payload")
	context.equal(endpoint.status().interrupted, true, "interrupted quality fixture latches warning")
	context.equal(endpoint.receive(PackedByteArray([1]), f._id(2), 600000), I.Code.INVALID_PACKET, "malformed quality during interruption rejected")
	context.equal(endpoint.status().interrupted, true, "malformed quality leaves interruption latched")
	var message: T.Message = _message(f, T.Kind.QUALITY_REPORT)
	message.frame_advantage = 7
	message.token = _token(4660)
	context.equal(endpoint.receive(f._encode(message), f._id(2), 600000), I.Code.OK, "interrupted quality report accepted")
	context.equal(endpoint.drain_events(), [{ "kind": "network_resumed" }], "resume publishes before quality dispatch")
	var status: Dictionary = endpoint.status()
	context.equal(status.interrupted, false, "quality report clears interruption latch")
	context.equal(status.last_recv_us, 600000, "quality report refreshes receive clock")
	context.equal(status.remote_frame_advantage, 7, "quality report updates remote advantage")
	context.equal(status.now_us, 600000, "quality report advances operation clock")
	var packets: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "interrupted quality report queues one reply")
	if not packets.is_empty():
		var reply: T.Message = _decoded_packet(context, packets[0], "interrupted quality reply")
		context.equal(reply.kind, T.Kind.QUALITY_REPLY, "interrupted quality reply kind")
		context.equal(reply.token, message.token, "interrupted quality reply token")


func _quality_pressure_retry(context: RefCounted, f: RefCounted) -> void:
	var inputs: I.Options = I.Options.new()
	inputs.max_outbox = 1
	var sink: RefCounted = Fixture.Sink.new()
	var endpoint: E = _ready(f, sink, null, inputs)
	context.equal(endpoint.send_checksum(0, f._id(1, 16), 2), I.Code.OK, "quality pressure fixture fills outbox")
	var before: Dictionary = endpoint.status()
	var message: T.Message = _message(f, T.Kind.QUALITY_REPORT)
	message.frame_advantage = 9
	message.token = _token(77)
	var packet: PackedByteArray = f._encode(message)
	context.equal(endpoint.receive(packet, f._id(2), 3), I.Code.BACKPRESSURE, "quality reply reserve fails atomically")
	context.equal(endpoint.status(), before, "quality pressure refusal preserves status")
	var kept: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(kept.size(), 1, "quality pressure refusal preserves queued packet")
	if not kept.is_empty():
		context.equal(f._decoded(kept[0]).kind, T.Kind.CHECKSUM_REPORT, "quality pressure keeps original report")
	context.equal(endpoint.drain_events().size(), 0, "quality pressure refusal preserves events")
	context.equal(endpoint.drain_transitions().size(), 0, "quality pressure refusal preserves transitions")
	context.equal(sink.calls, 0, "quality pressure refusal preserves sink")
	context.equal(endpoint.receive(packet, f._id(2), 3), I.Code.OK, "draining allows quality report retry")
	var status: Dictionary = endpoint.status()
	context.equal(status.remote_frame_advantage, 9, "pressure retry commits signed advantage")
	context.equal(status.last_recv_us, 3, "pressure retry refreshes receive clock")
	context.equal(status.now_us, 3, "pressure retry advances operation clock")
	var packets: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "pressure retry queues one reply")
	if not packets.is_empty():
		var reply: T.Message = _decoded_packet(context, packets[0], "pressure retry reply")
		context.equal(reply.kind, T.Kind.QUALITY_REPLY, "pressure retry reply kind")
		context.equal(reply.token, message.token, "pressure retry reply token")


# Value: protects=stateless saturating RTT across wide tokens and clock bounds; fails_when=echo/clock arithmetic drifts; why_new=quality case checked only simple RTT; seam=none
func _quality_rtt_checks(context: RefCounted, f: RefCounted) -> void:
	var sink: RefCounted = Fixture.Sink.new()
	var begin: int = 1000000
	var endpoint: E = _ready(f, sink, null, null, begin)
	context.equal(endpoint.poll(begin + 300001), I.Code.OK, "RTT fixture sends quality probe")
	var sent: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(sent.size(), 1, "RTT fixture queues one probe")
	endpoint.drain_events()
	endpoint.drain_transitions()
	var ping_token: PackedByteArray = PackedByteArray()
	if not sent.is_empty():
		var report: T.Message = _decoded_packet(context, sent[0], "RTT fixture probe")
		context.equal(report.kind, T.Kind.QUALITY_REPORT, "RTT fixture probe kind")
		ping_token = report.token
		context.equal(ping_token.decode_s64(0), 300, "RTT probe floors elapsed millis")
		context.equal(ping_token.slice(8, 16), PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]), "RTT probe high token zero")
	var full: PackedByteArray = PackedByteArray()
	full.resize(16)
	full.fill(255)
	var sign_token: PackedByteArray = PackedByteArray()
	sign_token.resize(16)
	sign_token[7] = 128
	var rows: Array[Dictionary] = [
		{ "label": "exact equality zero", "now": 1300001, "token": _token(300), "rtt": 0 },
		{ "label": "one millisecond old pong", "now": 1301000, "token": _token(300), "rtt": 1 },
		{ "label": "equal millisecond pong", "now": 1301000, "token": _token(301), "rtt": 0 },
		{ "label": "one millisecond future pong", "now": 1301000, "token": _token(302), "rtt": 0 },
		{ "label": "duplicate echo first remeasure", "now": 1350001, "token": _token(300), "rtt": 50 },
		{ "label": "duplicate echo second remeasure", "now": 1400001, "token": _token(300), "rtt": 100 },
		{ "label": "zero pong full elapsed", "now": 1500001, "token": _token(0), "rtt": 500 },
		{ "label": "low u64 maximum pong", "now": 1500001, "token": _token(-1, 0), "rtt": 0 },
		{ "label": "low u64 sign bit pong", "now": 1500001, "token": sign_token, "rtt": 0 },
		{ "label": "high u64 pong", "now": 1500001, "token": _token(5, 1), "rtt": 0 },
		{ "label": "full 128-bit pong", "now": 1500001, "token": full, "rtt": 0 },
		{ "label": "old representable subtraction", "now": 1500001, "token": _token(499), "rtt": 1 },
		{ "label": "new representable saturation", "now": 1500001, "token": _token(501), "rtt": 0 },
		{ "label": "wide positive u64 saturation", "now": 1500001, "token": _token(2147483647), "rtt": 0 },
	]
	var reply: T.Message = _message(f, T.Kind.QUALITY_REPLY)
	for row: Dictionary in rows:
		var label: String = row.label
		var row_token: PackedByteArray = row.token
		reply.token = row_token
		var packet: PackedByteArray = f._encode(reply)
		var now_us: int = int(row.now)
		context.equal(endpoint.receive(packet, f._id(2), now_us), I.Code.OK, label + " accepted")
		context.equal(endpoint.status().round_trip_time_ms, int(row.rtt), label + " RTT")
		context.equal(typeof(endpoint.status().round_trip_time_ms), TYPE_INT, label + " integer RTT")
		context.equal(endpoint.drain_outbox().size(), 0, label + " queues no reply")
		context.equal(endpoint.drain_events().size(), 0, label + " emits no event")
	reply.token = _token(0)
	var rewind_packet: PackedByteArray = f._encode(reply)
	var before: Dictionary = endpoint.status()
	for bad_time: Variant in [-1, 1499999, 1500000.0, true, "1500001"]:
		context.equal(endpoint.receive(rewind_packet, f._id(2), bad_time), I.Code.INVALID_ARGUMENT, "quality reply clock %s rejected" % str(bad_time))
		f._assert_preserved(context, endpoint, sink, before, "quality reply clock %s preserves" % str(bad_time))
	var poll_before: Dictionary = endpoint.status()
	context.equal(endpoint.poll(1499999), I.Code.INVALID_ARGUMENT, "quality poll clock rewind rejected")
	f._assert_preserved(context, endpoint, sink, poll_before, "quality poll clock rewind preserves")


# Value: protects=update_local_frame_advantage guards and reentrant BUSY; fails_when=guard ordering or NULL handling drifts; why_new=pacing tested only two outcomes; seam=none
func _quality_advantage_guards(context: RefCounted, f: RefCounted) -> void:
	var unconfigured: E = E.new()
	context.equal(unconfigured.update_local_frame_advantage(0), I.Code.WRONG_STATE, "unconfigured advantage wrong state")
	context.equal(unconfigured.update_local_frame_advantage(true), I.Code.WRONG_STATE, "unconfigured state precedes invalid frame")
	var busy_endpoint: E = E.new()
	var observed: Array[int] = []
	var busy_reference: WeakRef = weakref(busy_endpoint)
	var accept: Callable = func(_frame: int, _data: PackedByteArray) -> int:
		var target: E = busy_reference.get_ref() as E
		observed.append(target.update_local_frame_advantage(0))
		observed.append(target.update_local_frame_advantage(100))
		observed.append(target.update_local_frame_advantage(true))
		return 0
	_start(f, busy_endpoint, accept)
	context.equal(busy_endpoint.receive(f._encode(f._input(0, PackedByteArray([1]))), f._id(2), 2), I.Code.OK, "BUSY quality fixture accepts input")
	context.equal(observed, [I.Code.BUSY, I.Code.BUSY, I.Code.BUSY], "reentrant advantage calls report BUSY")
	var disabled_sink: RefCounted = Fixture.Sink.new()
	var disabled: E = f._ready(disabled_sink)
	disabled.drain_outbox()
	disabled.drain_events()
	disabled.drain_transitions()
	context.equal(disabled.update_local_frame_advantage(0), I.Code.WRONG_STATE, "disabled advantage wrong state")
	context.equal(disabled.update_local_frame_advantage(true), I.Code.WRONG_STATE, "disabled state precedes invalid frame")
	var terminated_sink: RefCounted = Fixture.Sink.new()
	var terminated: E = _ready(f, terminated_sink)
	context.equal(terminated.close(2), I.Code.OK, "advantage terminated fixture closes")
	terminated.drain_outbox()
	terminated.drain_events()
	terminated.drain_transitions()
	context.equal(terminated.update_local_frame_advantage(0), I.Code.WRONG_STATE, "terminated advantage wrong state")
	var sink: RefCounted = Fixture.Sink.new()
	var endpoint: E = _ready(f, sink)
	context.equal(endpoint.update_local_frame_advantage(-1), I.Code.OK, "NULL local and NULL remote return early")
	context.equal(endpoint.update_local_frame_advantage(10), I.Code.OK, "valid local and NULL remote return early")
	context.equal(endpoint.status().local_frame_advantage, 0, "NULL guards preserve advantage")
	for bad_frame: Variant in [-2, 2147483648, true, 1.0, "0", null]:
		context.equal(endpoint.update_local_frame_advantage(bad_frame), I.Code.INVALID_FRAME, "invalid frame %s rejected" % str(bad_frame))
	context.equal(endpoint.status().local_frame_advantage, 0, "invalid frames preserve advantage")
	context.equal(endpoint.update_local_frame_advantage(-2), I.Code.INVALID_FRAME, "invalid frame precedes NULL remote early return")
	context.equal(endpoint.receive(f._encode(f._input(0, PackedByteArray([1]))), f._id(2), 2), I.Code.OK, "advantage fixture retains remote frame")
	endpoint.drain_outbox()
	endpoint.drain_events()
	endpoint.drain_transitions()
	context.equal(endpoint.update_local_frame_advantage(5), I.Code.OK, "remote non-NULL computes advantage")
	context.equal(endpoint.status().local_frame_advantage, -5, "remote minus local with zero RTT")
	context.equal(endpoint.update_local_frame_advantage(-1), I.Code.OK, "NULL local with remote returns early")
	context.equal(endpoint.status().local_frame_advantage, -5, "NULL local preserves advantage")
	context.equal(endpoint.update_local_frame_advantage(-2), I.Code.INVALID_FRAME, "negative non-NULL frame rejected")
	context.equal(endpoint.status().local_frame_advantage, -5, "invalid frame preserves computed advantage")


# Value: protects=RTT/fps truncation, i32 delta saturation and remote/advantage clamps; fails_when=rounding or bounds drift; why_new=no case drives huge RTT; seam=none
func _quality_advantage_math(context: RefCounted, f: RefCounted) -> void:
	var sink: RefCounted = Fixture.Sink.new()
	var endpoint: E = _ready(f, sink)
	context.equal(endpoint.receive(f._encode(f._input(0, PackedByteArray([1]))), f._id(2), 2), I.Code.OK, "advantage math fixture retains remote frame")
	endpoint.drain_outbox()
	endpoint.drain_events()
	endpoint.drain_transitions()
	var rows: Array[Dictionary] = [
		{ "rtt": 32, "delta": 0 },
		{ "rtt": 33, "delta": 0 },
		{ "rtt": 34, "delta": 1 },
		{ "rtt": 50, "delta": 1 },
		{ "rtt": 99, "delta": 2 },
		{ "rtt": 100, "delta": 3 },
	]
	var reply: T.Message = _message(f, T.Kind.QUALITY_REPLY)
	for row: Dictionary in rows:
		var rtt: int = row.rtt
		reply.token = _token(1000 - rtt)
		context.equal(endpoint.receive(f._encode(reply), f._id(2), 1000000), I.Code.OK, "advantage RTT %d accepted" % rtt)
		context.equal(endpoint.status().round_trip_time_ms, rtt, "advantage RTT %d exact" % rtt)
		context.equal(endpoint.update_local_frame_advantage(0), I.Code.OK, "advantage RTT %d update" % rtt)
		context.equal(endpoint.status().local_frame_advantage, int(row.delta), "advantage RTT %d delta" % rtt)
	var huge_zero_reply: T.Message = _message(f, T.Kind.QUALITY_REPLY)
	huge_zero_reply.token = _token(0)
	context.equal(endpoint.receive(f._encode(huge_zero_reply), f._id(2), 80000000000000), I.Code.OK, "zero-frame huge RTT accepted")
	context.equal(endpoint.status().round_trip_time_ms, 80000000000, "zero-frame huge RTT measured")
	context.equal(endpoint.update_local_frame_advantage(0), I.Code.OK, "zero-frame saturation update")
	context.equal(endpoint.status().local_frame_advantage, 2147483647, "delta saturates at i32 maximum")
	var huge_sink: RefCounted = Fixture.Sink.new()
	var huge_endpoint: E = _ready(f, huge_sink)
	var input_data: PackedByteArray = PackedByteArray()
	input_data.resize(101)
	input_data.fill(1)
	context.equal(huge_endpoint.receive(f._encode(f._input(0, input_data)), f._id(2), 2), I.Code.OK, "huge RTT fixture retains frames through 100")
	context.equal(huge_endpoint.status().last_received_frame, 100, "huge RTT fixture remote frame")
	huge_endpoint.drain_outbox()
	huge_endpoint.drain_events()
	huge_endpoint.drain_transitions()
	var huge_reply: T.Message = _message(f, T.Kind.QUALITY_REPLY)
	huge_reply.token = _token(0)
	context.equal(huge_endpoint.receive(f._encode(huge_reply), f._id(2), 80000000000000), I.Code.OK, "huge RTT fixture reply accepted")
	context.equal(huge_endpoint.status().round_trip_time_ms, 80000000000, "huge RTT fixture measured")
	context.equal(huge_endpoint.update_local_frame_advantage(10), I.Code.OK, "saturated delta update")
	context.equal(huge_endpoint.status().local_frame_advantage, 2147483637, "remote clamp with nonzero local frame")
	context.equal(huge_endpoint.update_local_frame_advantage(0), I.Code.OK, "upper advantage update")
	context.equal(huge_endpoint.status().local_frame_advantage, 2147483647, "advantage saturates at upper bound")


func _quality_surface_checks(context: RefCounted, f: RefCounted) -> void:
	var sink: RefCounted = Fixture.Sink.new()
	var endpoint: E = _ready(f, sink)
	context.equal(endpoint.has_method("update_local_frame_advantage"), true, "local advantage method present")
	for method: String in ["send_quality_report", "on_quality_report", "on_quality_reply", "ping_millis", "network_stats"]:
		context.equal(endpoint.has_method(method), false, "pinned method %s absent" % method)
	var status: Dictionary = endpoint.status()
	for key: String in ["round_trip_time_ms", "local_frame_advantage", "remote_frame_advantage"]:
		context.equal(status.has(key), true, "timing status key %s present" % key)
	context.equal(status.has("network_stats"), false, "pinned network_stats status key absent")
	context.equal(status.clock_origin_us, 0, "timing status records zero origin")


func _quality_rtt_advantage(context: RefCounted) -> void:
	var f: RefCounted = Fixture.new()
	_quality_wire_checks(context, f)
	_quality_timer_clamp_checks(context, f)
	_quality_receive_checks(context, f)
	_quality_refusal_checks(context, f)
	_quality_rtt_checks(context, f)
	_quality_advantage_guards(context, f)
	_quality_advantage_math(context, f)
	_quality_surface_checks(context, f)


# Value: protects=steady-state quality cadence, timers, token floor and clamp;
# fails_when=strict boundary, timer refresh, keepalive suppression or clamp drift;
# why_new=quality_rtt_advantage polls one due edge per fixture; seam=none
func _quality_cadence(context: RefCounted) -> void:
	var f: RefCounted = Fixture.new()
	var options: L.Options = L.Options.new()
	options.quality_report_interval_us = 200000
	options.keepalive_interval_us = 200000
	options.disconnect_notify_us = 10000000
	options.disconnect_timeout_us = 20000000
	var begin_us: int = 123456
	var endpoint: E = _ready(f, Fixture.Sink.new(), options, null, begin_us)
	var status: Dictionary = endpoint.status()
	context.equal(status.clock_origin_us, begin_us, "cadence clock origin")
	context.equal(status.last_quality_us, begin_us, "cadence quality timer starts at origin")
	context.equal(status.last_send_us, begin_us, "cadence send timer starts at origin")
	var zero_tail: PackedByteArray = PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0])
	var last_due: int = begin_us
	for round_index: int in range(3):
		var equality: int = last_due + options.quality_report_interval_us
		context.equal(endpoint.poll(equality), I.Code.OK, "quality interval %d equality poll" % round_index)
		context.equal(endpoint.drain_outbox().size(), 0, "quality interval %d equality sends nothing" % round_index)
		status = endpoint.status()
		context.equal(status.last_quality_us, last_due, "quality interval %d equality keeps quality timer" % round_index)
		context.equal(status.last_send_us, last_due, "quality interval %d equality keeps send clock" % round_index)
		context.equal(endpoint.drain_events().size(), 0, "quality interval %d equality emits no event" % round_index)
		var due: int = equality + 1
		context.equal(endpoint.poll(due), I.Code.OK, "quality interval %d due poll" % round_index)
		var packets: Array[PackedByteArray] = endpoint.drain_outbox()
		context.equal(packets.size(), 1, "quality interval %d due sends one quality report" % round_index)
		if packets.size() == 1:
			var report: T.Message = _decoded_packet(context, packets[0], "quality interval %d report" % round_index)
			context.equal(report.kind, T.Kind.QUALITY_REPORT, "quality interval %d report kind" % round_index)
			context.equal(report.frame_advantage, 0, "quality interval %d default advantage" % round_index)
			context.equal(report.token.size(), 16, "quality interval %d token width" % round_index)
			context.equal(report.token.decode_s64(0), (due - begin_us) / 1000, "quality interval %d floored millisecond token" % round_index)
			context.equal(report.token.slice(8, 16), zero_tail, "quality interval %d token high half" % round_index)
		status = endpoint.status()
		context.equal(status.last_quality_us, due, "quality interval %d due refreshes quality timer" % round_index)
		context.equal(status.last_send_us, due, "quality interval %d due refreshes send clock" % round_index)
		context.equal(status.now_us, due, "quality interval %d due advances operation clock" % round_index)
		context.equal(endpoint.drain_events().size(), 0, "quality interval %d due emits no event" % round_index)
		last_due = due
	var keepalive_options: L.Options = L.Options.new()
	keepalive_options.quality_report_interval_us = 300000
	keepalive_options.keepalive_interval_us = 100000
	keepalive_options.disconnect_notify_us = 10000000
	keepalive_options.disconnect_timeout_us = 20000000
	var keepalive: E = _ready(f, Fixture.Sink.new(), keepalive_options)
	context.equal(keepalive.poll(100000), I.Code.OK, "keepalive equality poll")
	context.equal(keepalive.drain_outbox().size(), 0, "keepalive equality sends nothing")
	context.equal(keepalive.poll(100001), I.Code.OK, "first keepalive due poll")
	var keepalive_packets: Array[PackedByteArray] = keepalive.drain_outbox()
	context.equal(keepalive_packets.size(), 1, "independent keepalive sends one packet")
	if keepalive_packets.size() == 1:
		var keepalive_message: T.Message = _decoded_packet(context, keepalive_packets[0], "first independent keepalive")
		context.equal(keepalive_message.kind, T.Kind.KEEP_ALIVE, "first independent keepalive kind")
	context.equal(keepalive.status().last_send_us, 100001, "first keepalive refreshes send clock")
	context.equal(keepalive.status().last_quality_us, 0, "first keepalive leaves quality timer")
	context.equal(keepalive.poll(200001), I.Code.OK, "second keepalive equality poll")
	context.equal(keepalive.drain_outbox().size(), 0, "second keepalive equality sends nothing")
	context.equal(keepalive.poll(200002), I.Code.OK, "second keepalive due poll")
	keepalive_packets = keepalive.drain_outbox()
	context.equal(keepalive_packets.size(), 1, "second independent keepalive sends one packet")
	if keepalive_packets.size() == 1:
		var second_keepalive: T.Message = _decoded_packet(context, keepalive_packets[0], "second independent keepalive")
		context.equal(second_keepalive.kind, T.Kind.KEEP_ALIVE, "second independent keepalive kind")
	context.equal(keepalive.status().last_send_us, 200002, "second keepalive refreshes send clock")
	context.equal(keepalive.status().last_quality_us, 0, "second keepalive leaves quality timer")
	context.equal(keepalive.poll(300003), I.Code.OK, "quality and overdue keepalive poll")
	keepalive_packets = keepalive.drain_outbox()
	context.equal(keepalive_packets.size(), 1, "due quality suppresses an overdue keepalive")
	if keepalive_packets.size() == 1:
		var due_quality: T.Message = _decoded_packet(context, keepalive_packets[0], "suppressing quality report")
		context.equal(due_quality.kind, T.Kind.QUALITY_REPORT, "suppressing quality report kind")
		context.equal(due_quality.token.decode_s64(0), 300, "suppressing quality report token")
	context.equal(keepalive.status().last_quality_us, 300003, "suppressing quality refreshes quality timer")
	context.equal(keepalive.status().last_send_us, 300003, "suppressing quality refreshes send clock")
	context.equal(keepalive.poll(400003), I.Code.OK, "post-quality keepalive equality poll")
	context.equal(keepalive.drain_outbox().size(), 0, "post-quality keepalive equality sends nothing")
	context.equal(keepalive.poll(400004), I.Code.OK, "post-quality keepalive due poll")
	keepalive_packets = keepalive.drain_outbox()
	context.equal(keepalive_packets.size(), 1, "keepalive cadence resumes after quality")
	if keepalive_packets.size() == 1:
		var resumed: T.Message = _decoded_packet(context, keepalive_packets[0], "resumed keepalive")
		context.equal(resumed.kind, T.Kind.KEEP_ALIVE, "resumed keepalive kind")
	context.equal(keepalive.status().last_send_us, 400004, "resumed keepalive refreshes send clock")
	context.equal(keepalive.status().last_quality_us, 300003, "resumed keepalive leaves quality timer")
	var clamp_sink: RefCounted = Fixture.Sink.new()
	var clamp: E = _ready(f, clamp_sink)
	context.equal(clamp.receive(f._encode(f._input(0, PackedByteArray([1]))), f._id(2), 2), I.Code.OK, "clamp fixture retains remote frame")
	clamp.drain_outbox()
	clamp.drain_events()
	clamp.drain_transitions()
	var pong: T.Message = _message(f, T.Kind.QUALITY_REPLY)
	pong.token = _token(0)
	context.equal(clamp.receive(f._encode(pong), f._id(2), 1200000000), I.Code.OK, "clamp fixture measures large RTT")
	context.equal(clamp.status().round_trip_time_ms, 1200000, "clamp fixture RTT integer milliseconds")
	context.equal(clamp.update_local_frame_advantage(0), I.Code.OK, "clamp fixture sets high advantage")
	context.equal(clamp.status().local_frame_advantage, 36000, "clamp fixture stores raw high advantage")
	context.equal(clamp.poll(1200000000), I.Code.OK, "upper clamp cadence poll")
	var upper: Array[PackedByteArray] = clamp.drain_outbox()
	context.equal(upper.size(), 1, "upper clamp cadence sends one report")
	if upper.size() == 1:
		var upper_report: T.Message = _decoded_packet(context, upper[0], "upper clamp report")
		context.equal(upper_report.kind, T.Kind.QUALITY_REPORT, "upper clamp report kind")
		context.equal(upper_report.frame_advantage, 32767, "upper clamp report advantage")
		context.equal(upper_report.token.decode_s64(0), 1200000, "upper clamp report floored token")
	context.equal(clamp.status().last_quality_us, 1200000000, "upper clamp refreshes quality timer")
	context.equal(clamp.status().last_send_us, 1200000000, "upper clamp refreshes send clock")
	context.equal(clamp.update_local_frame_advantage(100000), I.Code.OK, "clamp fixture sets low advantage")
	context.equal(clamp.status().local_frame_advantage, -64000, "clamp fixture stores raw low advantage")
	context.equal(clamp.poll(1200200001), I.Code.OK, "lower clamp cadence poll")
	var lower: Array[PackedByteArray] = clamp.drain_outbox()
	context.equal(lower.size(), 1, "lower clamp cadence sends one report")
	if lower.size() == 1:
		var lower_report: T.Message = _decoded_packet(context, lower[0], "lower clamp report")
		context.equal(lower_report.kind, T.Kind.QUALITY_REPORT, "lower clamp report kind")
		context.equal(lower_report.frame_advantage, -32768, "lower clamp report advantage")
		context.equal(lower_report.token.decode_s64(0), 1200200, "lower clamp report floored token")
	context.equal(clamp.status().last_quality_us, 1200200001, "lower clamp refreshes quality timer")
	context.equal(clamp.status().last_send_us, 1200200001, "lower clamp refreshes send clock")
	var invalid_options: L.Options = L.Options.new()
	for bad_interval: int in [0, -1, 999]:
		invalid_options.quality_report_interval_us = bad_interval
		context.equal(L.valid_options(invalid_options), false, "quality interval %d rejected" % bad_interval)
	invalid_options.quality_report_interval_us = 1000
	invalid_options.keepalive_interval_us = 1000
	context.equal(L.valid_options(invalid_options), true, "minimum quality and keepalive intervals accepted")
	var disabled_sink: RefCounted = Fixture.Sink.new()
	var disabled: E = f._ready(disabled_sink)
	context.equal(disabled.status().state, "running", "disabled lifecycle running fixture")
	disabled.drain_outbox()
	disabled.drain_events()
	disabled.drain_transitions()
	context.equal(disabled.poll(200001), I.Code.OK, "disabled lifecycle poll accepted")
	context.equal(disabled.drain_outbox().size(), 0, "disabled lifecycle emits no quality or keepalive")
	context.equal(disabled.status().state, "running", "disabled lifecycle poll stays running")
	var sync_sink: RefCounted = Fixture.Sink.new()
	var handshake: H.Options = H.Options.new()
	handshake.roundtrips = 1
	var synchronizing: E = E.new()
	context.equal(
		synchronizing.configure(f._local(), f._id(2), handshake, I.Options.new(), sync_sink.accept, L.Options.new()),
		I.Code.OK,
		"synchronizing cadence fixture configures",
	)
	context.equal(synchronizing.begin(0, f._id(1, 16)), I.Code.OK, "synchronizing cadence fixture begins")
	context.equal(synchronizing.status().state, "synchronizing", "synchronizing cadence fixture state")
	synchronizing.drain_outbox()
	synchronizing.drain_events()
	synchronizing.drain_transitions()
	context.equal(synchronizing.poll(200001, f._id(7, 16)), I.Code.OK, "synchronizing poll beyond quality interval accepted")
	for packet: PackedByteArray in synchronizing.drain_outbox():
		var decoded: T.Message = _decoded_packet(context, packet, "synchronizing cadence packet")
		context.equal(decoded.kind in [T.Kind.QUALITY_REPORT, T.Kind.QUALITY_REPLY, T.Kind.KEEP_ALIVE], false, "synchronizing poll emits no lifecycle control")
	context.equal(synchronizing.status().state, "synchronizing", "synchronizing poll keeps handshake state")
	context.equal(synchronizing.status().last_quality_us, 0, "synchronizing poll leaves quality timer idle")


func _checksum_goodbye(context: RefCounted) -> void:
	var f: RefCounted = Fixture.new()
	var endpoint: E = _ready(f, Fixture.Sink.new())
	var bytes: PackedByteArray = f._id(99, 16)
	context.equal(endpoint.send_checksum(123, bytes, 2), I.Code.OK, "send bounded confirmed checksum")
	bytes.fill(0)
	var report: T.Message = f._decoded(endpoint.drain_outbox()[0])
	context.equal(report.frame, 123, "checksum frame preserved")
	context.equal(report.checksum[0], 99, "checksum bytes owned")
	report.sender_id = f._id(2)
	report.connection_id = f._id(20)
	context.equal(endpoint.receive(f._encode(report), f._id(2), 3), I.Code.OK, "receive checksum report")
	var events: Array[Dictionary] = endpoint.drain_events()
	context.equal(events, [{ "kind": "checksum_received", "frame": 123, "checksum": report.checksum }], "checksum publication owned")
	context.equal(endpoint.close(4, 7), I.Code.OK, "explicit close")
	var packets: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(packets.size(), 3, "source three best effort goodbyes")
	for packet: PackedByteArray in packets:
		context.equal(f._decoded(packet).reason, 7, "closure reason retained")
	context.equal(endpoint.status().state, "terminated", "close is terminal")
	context.equal(endpoint.close(5), I.Code.TERMINATED, "close cannot queue duplicates")
	endpoint = _ready(f, Fixture.Sink.new())
	var goodbye: T.Message = _message(f, T.Kind.GOODBYE)
	goodbye.reason = 5
	endpoint.poll(500002)
	endpoint.drain_outbox()
	endpoint.drain_events()
	endpoint.receive(f._encode(goodbye), f._id(2), 600000)
	context.equal(endpoint.drain_events(), [{ "kind": "network_resumed" }, { "kind": "disconnected", "reason": 5 }], "resume precedes remote closure event")
	context.equal(endpoint.status().state, "terminated", "remote goodbye stops fixed membership")


func _capacity(context: RefCounted) -> void:
	_terminal_capacity_matrix(context)
	var f: RefCounted = Fixture.new()
	var inputs: I.Options = I.Options.new()
	inputs.max_events = 1
	var endpoint: E = _ready(f, Fixture.Sink.new(), null, inputs)
	var report: T.Message = _message(f, T.Kind.CHECKSUM_REPORT)
	endpoint.receive(f._encode(report), f._id(2), 2)
	context.equal(endpoint.receive(f._encode(report), f._id(2), 3), I.Code.BACKPRESSURE, "undrained diagnostics fail explicitly")
	context.equal(endpoint.status().state, "terminated", "event overflow cannot silently lose diagnostics")
	var events: Array[Dictionary] = endpoint.drain_events()
	context.equal(events.size(), 2, "reserved fatal slot bypasses ordinary queue bound")
	context.equal(events[-1].kind, "event_capacity_exceeded", "fatal capacity reason retained")
	context.equal(endpoint.drain_events().size(), 0, "fatal drains once")
	inputs.max_events = 128
	inputs.max_outbox = 1
	endpoint = _ready(f, Fixture.Sink.new(), null, inputs)
	endpoint.send_checksum(0, f._id(1, 16), 2)
	var before: Dictionary = endpoint.status()
	var quality: T.Message = _message(f, T.Kind.QUALITY_REPORT)
	quality.frame_advantage = 9
	context.equal(endpoint.receive(f._encode(quality), f._id(2), 3), I.Code.BACKPRESSURE, "reply reserve fails atomically")
	context.equal(endpoint.status(), before, "reply backpressure preserves advantage and receive time")
	endpoint.drain_outbox()
	context.equal(endpoint.receive(f._encode(quality), f._id(2), 3), I.Code.OK, "draining allows valid control retry")


# Value: protects=terminal causes under pressure; fails_when=packet or transition refusal invents event overflow; why_new=capacity covered ordinary replies; seam=none
func _terminal_capacity_matrix(context: RefCounted) -> void:
	var f: RefCounted = Fixture.new()
	for pressure: String in ["outbox", "transitions", "events"]:
		for action: String in ["goodbye", "timeout", "local"]:
			var inputs: I.Options = I.Options.new()
			inputs.max_outbox = 3
			inputs.max_transitions = 1
			inputs.max_events = 1 if pressure == "events" else 128
			var endpoint: E = _ready(f, Fixture.Sink.new(), null, inputs)
			if pressure == "outbox":
				for packet: int in range(3):
					context.equal(endpoint.send_checksum(1, f._id(1, 16), 2), I.Code.OK, "actual checksum reports fill outbox")
			elif pressure == "transitions":
				context.equal(endpoint.receive(f._encode(_message(f, T.Kind.INPUT_ACK)), f._id(2), 2), I.Code.OK, "actual ACK fills transition queue")
			else:
				context.equal(endpoint.receive(f._encode(_message(f, T.Kind.CHECKSUM_REPORT)), f._id(2), 2), I.Code.OK, "actual checksum fills event queue")
			var code: int = I.Code.OK
			if action == "timeout":
				code = endpoint.poll(2000003)
			elif action == "local":
				code = endpoint.close(3, 7)
			else:
				var goodbye: T.Message = _message(f, T.Kind.GOODBYE)
				goodbye.reason = 7
				code = endpoint.receive(f._encode(goodbye), f._id(2), 3)
			var refused: bool = pressure == "events" or action == "timeout" or (pressure == "outbox" and action == "local")
			context.equal(code, I.Code.BACKPRESSURE if refused else I.Code.OK, "terminal operation reports actual queue pressure")
			context.equal(endpoint.status().state, "terminated", "terminal intent commits despite rejected outgoing work")
			var events: Array[Dictionary] = endpoint.drain_events()
			if pressure == "events":
				context.equal(events.size(), 2, "genuine overflow respects event bound plus reserved fatal slot")
				context.equal(events[-1].kind, "event_capacity_exceeded", "only genuine event overflow uses overflow diagnostic")
			else:
				var expected: Array = [{ "kind": "disconnected", "reason": "timeout" if action == "timeout" else 7 }]
				if action == "timeout":
					expected.push_front({ "kind": "network_interrupted", "disconnect_timeout_ms": 1500 })
				context.equal(events, expected, "owned actual terminal causes survive unrelated queue pressure")
			context.equal(endpoint.drain_outbox().size() <= inputs.max_outbox, true, "terminal refusal never exceeds packet bound")
			context.equal(endpoint.drain_transitions().size() <= inputs.max_transitions, true, "terminal refusal never exceeds transition bound")
			context.equal(endpoint.drain_events().size(), 0, "terminal diagnostics drain exactly once")


# Value: protects=resume before terminal retention failure; fails_when=committed resume event is discarded; why_new=existing refusal coverage lacks interrupted input; seam=none
func _retention_failure(context: RefCounted) -> void:
	var f: RefCounted = Fixture.new()
	for fail_frame: int in [0, 1]:
		var sink: RefCounted = Fixture.Sink.new()
		sink.fail_frame = fail_frame
		var inputs: I.Options = I.Options.new()
		inputs.max_events = 2
		var endpoint: E = _ready(f, sink, null, inputs)
		endpoint.poll(500002)
		endpoint.drain_events()
		endpoint.drain_outbox()
		context.equal(endpoint.receive(f._encode(f._input(0, PackedByteArray([1, 2]))), f._id(2), 600000), I.Code.INPUT_FAILED, "retention refusal terminates")
		context.equal(endpoint.drain_events(), [{ "kind": "network_resumed" }, { "kind": "input_failed", "frame": fail_frame }], "resume precedes failure without success event")
		context.equal(endpoint.status().last_received_frame, fail_frame - 1, "only admitted prefix retained")
		context.equal(endpoint.status().interrupted, false, "published resume matches state")
		context.equal(endpoint.drain_outbox().size(), 0, "failure never acknowledges speculative input")
		context.equal(endpoint.drain_events().size(), 0, "terminal events drain once")
	var sink: RefCounted = Fixture.Sink.new()
	var inputs: I.Options = I.Options.new()
	inputs.max_events = 1
	var endpoint: E = _ready(f, sink, null, inputs)
	endpoint.poll(500002)
	endpoint.drain_events()
	endpoint.drain_outbox()
	context.equal(endpoint.receive(f._encode(f._input(0, PackedByteArray([1]))), f._id(2), 600000), I.Code.BACKPRESSURE, "resume and retention publication reserved together")
	context.equal(sink.frames.size(), 0, "capacity failure precedes irreversible sink")
	context.equal(endpoint.drain_events()[0].kind, "event_capacity_exceeded", "fatal capacity remains observable")


func _pacing(context: RefCounted) -> void:
	var f: RefCounted = Fixture.new()
	var options: L.Options = L.Options.new()
	options.time_sync_window = 2
	var sink: RefCounted = Fixture.Sink.new()
	var endpoint: E = _ready(f, sink, options)
	context.equal(endpoint.update_local_frame_advantage(10), I.Code.OK, "unknown remote frame preserves advantage")
	context.equal(endpoint.status().local_frame_advantage, 0, "NULL remote estimate")
	endpoint.receive(f._encode(f._input(0, PackedByteArray([1]))), f._id(2), 2)
	endpoint.drain_outbox()
	endpoint.drain_events()
	endpoint.update_local_frame_advantage(4)
	context.equal(endpoint.status().local_frame_advantage, -4, "integer remote minus local advantage")
	var quality: T.Message = _message(f, T.Kind.QUALITY_REPORT)
	quality.frame_advantage = 4
	endpoint.receive(f._encode(quality), f._id(2), 3)
	endpoint.drain_outbox()
	endpoint.submit(0, PackedByteArray([1]), f._statuses(), 4)
	endpoint.drain_outbox()
	context.equal(endpoint.status().average_frame_advantage, 2, "zero initialized full window average")
	endpoint.submit(0, PackedByteArray([1]), f._statuses(), 5)
	context.equal(endpoint.status().average_frame_advantage, 2, "duplicate submit never samples twice")
	endpoint.submit(1, PackedByteArray([1]), f._statuses(), 6)
	context.equal(endpoint.status().average_frame_advantage, 4, "ring average after full window")
	endpoint.update_local_frame_advantage(2147483647)
	context.equal(endpoint.status().local_frame_advantage, -2147483647, "frame arithmetic bounded at exhaustion")
	context.equal(endpoint.update_local_frame_advantage(true), I.Code.INVALID_FRAME, "bool frame rejected")
	options.time_sync_window = 4097
	context.equal(L.valid_options(options), false, "window allocation hard cap")


func _long_running(context: RefCounted) -> void:
	var f: RefCounted = Fixture.new()
	var endpoint: E = _ready(f, Fixture.Sink.new())
	for step: int in range(1000):
		var now: int = 200001 * (step + 1)
		context.equal(endpoint.poll(now), I.Code.OK, "healthy repeated quality service")
		var packets: Array[PackedByteArray] = endpoint.drain_outbox()
		context.equal(packets.size(), 1, "bounded periodic output")
		var reply: T.Message = _message(f, T.Kind.QUALITY_REPLY)
		reply.token = f._decoded(packets[0]).token
		context.equal(endpoint.receive(f._encode(reply), f._id(2), now + 1), I.Code.OK, "quality echo keeps idle mesh live")
		endpoint.drain_events()
		endpoint.drain_transitions()
	context.equal(endpoint.status().state, "running", "healthy idle link never times out")
	var before: Dictionary = endpoint.status()
	context.equal(endpoint.poll(9223372036854775807), I.Code.OK, "maximum injected clock cannot overflow timer arithmetic")
	context.equal(endpoint.status().state, "terminated", "maximum elapsed time closes link")
	context.equal(before.state, "running", "owned earlier state remains running")


# Value: protects=minimum publication capacity permits recovery with liveness; fails_when=overdue controls crowd input; why_new=timers used ample outbox; seam=none
func _status_nudge_capacity(context: RefCounted) -> void:
	var f: RefCounted = Fixture.new()
	for capacity: int in [1, 2]:
		for pending: bool in [false, true]:
			var inputs: I.Options = I.Options.new()
			inputs.max_outbox = capacity
			inputs.max_transitions = 1
			var endpoint: E = _ready(f, Fixture.Sink.new(), null, inputs)
			var statuses: Array[T.Status] = f._statuses()
			context.equal(endpoint.submit(0, PackedByteArray([7]), statuses, 9), I.Code.OK, "submit carrier with lifecycle")
			endpoint.drain_outbox()
			endpoint.drain_transitions()
			if not pending:
				context.equal(endpoint.receive(f._ack_packet(0), f._id(2), 10), I.Code.OK, "ACK drains carrier with lifecycle")
				endpoint.drain_transitions()
			context.equal(endpoint.poll(200010, null, statuses, true), I.Code.OK, "overdue quality does not block input at accepted capacities")
			var packets: Array[PackedByteArray] = endpoint.drain_outbox()
			context.equal(packets.size(), capacity, "input has priority and quality uses remaining capacity")
			if not packets.is_empty():
				context.equal(f._decoded(packets[0]).kind, T.Kind.INPUT, "first packet is retained input")
			context.equal(endpoint.status().last_quality_us, 0 if capacity == 1 else 200010, "deferred quality leaves timer unchanged")
			context.equal(endpoint.drain_transitions().size(), 1, "one input transition with lifecycle")
			context.equal(endpoint.poll(200010, null, statuses, true), I.Code.OK, "same clock service can publish deferred control after drain")
			packets = endpoint.drain_outbox()
			context.equal(packets.size(), 1 if capacity == 1 else 0, "quality resumes without postponing input cadence")
			if not packets.is_empty():
				context.equal(f._decoded(packets[0]).kind, T.Kind.QUALITY_REPORT, "deferred quality is eventually published")
			context.equal(endpoint.status().last_quality_us, 200010, "quality timer advances only after publication")
			context.equal(endpoint.poll(600011, null, statuses, true), I.Code.OK, "overdue control cannot block interruption with input")
			context.equal(endpoint.drain_events(), [{ "kind": "network_interrupted", "disconnect_timeout_ms": 1500 }], "interruption survives input priority")
			endpoint.drain_outbox()
			endpoint.drain_transitions()
			context.equal(endpoint.poll(2000011, null, statuses, true), I.Code.OK, "overdue control cannot block timeout with input")
			context.equal(endpoint.status().state, "terminated", "liveness still terminates at original deadline")
			context.equal(endpoint.drain_events(), [{ "kind": "disconnected", "reason": "timeout" }], "timeout diagnostic retained")
			context.equal(endpoint.drain_outbox().size() <= capacity, true, "terminal publication remains bounded")


# Value: protects=close/Goodbye wire and terminal state; fails_when=bad state, reason or clock admitted; why_new=close sampled one reason; seam=none
func _disconnect_shutdown(context: RefCounted) -> void:
	var f: RefCounted = Fixture.new()
	_goodbye_wire_checks(context, f)
	_close_checks(context, f)
	_receive_goodbye_checks(context, f)
	_endpoint_state_gate_checks(context, f)
	_shutdown_delay_checks(context, f)
	_session_close_checks(context)
	_session_termination_checks(context)


func _goodbye_packet(f: RefCounted, reason: int) -> PackedByteArray:
	var message: T.Message = f._local(2)
	message.kind = T.Kind.GOODBYE
	message.reason = reason
	return f._encode(message)


func _assert_disconnect_event(context: RefCounted, event: Dictionary, reason: Variant, label: String) -> void:
	context.equal(event.keys().size(), 2, label + " exact field count")
	context.equal(event.has("kind"), true, label + " kind field")
	context.equal(event.has("reason"), true, label + " reason field")
	context.equal(event.get("kind"), "disconnected", label + " kind")
	context.equal(typeof(event.get("reason")), typeof(reason), label + " reason type")
	context.equal(event.get("reason"), reason, label + " reason value")
	context.equal(event, { "kind": "disconnected", "reason": reason }, label + " exact payload")


func _goodbye_wire_checks(context: RefCounted, f: RefCounted) -> void:
	var limits: T.Limits = f._limits(2)
	var message: T.Message = f._local(2)
	message.kind = T.Kind.GOODBYE
	for reason: int in [0, 7, 255]:
		message.reason = reason
		var encoded: T.Result = Codec.encode(message, limits)
		context.equal(encoded.code, T.Code.OK, "goodbye reason %d encodes" % reason)
		if encoded.code != T.Code.OK:
			continue
		context.equal(encoded.bytes.size(), 45, "goodbye reason %d packet size" % reason)
		context.equal(encoded.bytes.slice(0, 4), PackedByteArray([70, 82, 71, 80]), "goodbye FRGP magic")
		context.equal(encoded.bytes.slice(4, 6), PackedByteArray([3, 0]), "goodbye FRGP v3 version")
		context.equal(encoded.bytes[6], T.Kind.GOODBYE, "goodbye kind tag")
		context.equal(encoded.bytes[7], 0, "goodbye reserved flags")
		context.equal(encoded.bytes.slice(8, 24), f._id(9, 16), "goodbye session identity")
		context.equal(encoded.bytes.slice(24, 32), f._id(2), "goodbye sender identity")
		context.equal(encoded.bytes.slice(32, 40), f._id(20), "goodbye connection identity")
		context.equal(encoded.bytes.slice(40, 45), PackedByteArray([1, 0, 0, 0, reason]), "goodbye body length and reason bytes")
		var decoded: T.Result = Codec.decode(encoded.bytes, limits)
		context.equal(decoded.code, T.Code.OK, "goodbye reason %d decodes" % reason)
		if decoded.code == T.Code.OK:
			context.equal(decoded.message.kind, T.Kind.GOODBYE, "goodbye reason %d decoded kind" % reason)
			context.equal(decoded.message.reason, reason, "goodbye reason %d round-trips" % reason)
			context.equal(decoded.message.connection_id, f._id(20), "goodbye reason %d decoded connection" % reason)
	for bad_reason: int in [-1, 256]:
		message.reason = bad_reason
		context.equal(Codec.encode(message, limits).code, T.Code.INVALID_MESSAGE, "goodbye reason %d rejected at encode" % bad_reason)
	message.reason = 7
	var reference: T.Result = Codec.encode(message, limits)
	context.equal(reference.code, T.Code.OK, "goodbye reference packet encodes")
	if reference.code != T.Code.OK:
		return
	var packet: PackedByteArray = reference.bytes
	for size: int in [0, 43, 44]:
		context.equal(Codec.decode(packet.slice(0, size), limits).code, T.Code.INVALID_PACKET, "goodbye truncation %d rejected" % size)
	var trailing: PackedByteArray = packet.duplicate()
	trailing.append(0)
	context.equal(Codec.decode(trailing, limits).code, T.Code.INVALID_PACKET, "goodbye trailing byte rejected")
	var zero_body: PackedByteArray = packet.slice(0, 44)
	zero_body.encode_u32(40, 0)
	context.equal(Codec.decode(zero_body, limits).code, T.Code.INVALID_PACKET, "goodbye zero body length rejected")
	var long_body: PackedByteArray = packet.duplicate()
	long_body.append(0)
	long_body.encode_u32(40, 2)
	context.equal(Codec.decode(long_body, limits).code, T.Code.INVALID_PACKET, "goodbye oversized body length rejected")
	var raw_max: PackedByteArray = packet.duplicate()
	raw_max[44] = 255
	var decoded_max: T.Result = Codec.decode(raw_max, limits)
	context.equal(decoded_max.code, T.Code.OK, "goodbye raw 255 decodes")
	if decoded_max.code == T.Code.OK:
		context.equal(decoded_max.message.reason, 255, "goodbye raw 255 preserved")


func _close_checks(context: RefCounted, f: RefCounted) -> void:
	var endpoint: E = E.new()
	context.equal(endpoint.close(0), I.Code.WRONG_STATE, "unconfigured close wrong state")
	context.equal(endpoint.close(-1, -1), I.Code.WRONG_STATE, "unconfigured close state before clock")
	context.equal(endpoint.has_method("disconnect"), true, "inherited Object.disconnect method exists")
	context.equal(endpoint.has_method("queue_goodbye"), false, "no split queue_goodbye API")
	context.equal(endpoint.has_method("send_goodbye_now"), false, "no send_goodbye_now API")
	context.equal(endpoint.has_method("disconnect_remote"), false, "no silent disconnect_remote API")
	var sink: RefCounted = Fixture.Sink.new()
	endpoint = _ready(f, sink)
	context.equal(endpoint.status().state, "running", "close fixture running")
	var before: Dictionary = endpoint.status()
	for bad_time: Variant in [-1, 0, 1.0, true, null, "1"]:
		context.equal(endpoint.close(bad_time, 7), I.Code.INVALID_ARGUMENT, "close invalid clock %s rejected" % str(bad_time))
	for bad_reason: Variant in [-1, 256, 1.0, true, null, "7"]:
		context.equal(endpoint.close(2, bad_reason), I.Code.INVALID_ARGUMENT, "close invalid reason %s rejected" % str(bad_reason))
	f._assert_preserved(context, endpoint, sink, before, "close scalar refusals preserve running state")
	for close_reason: int in [0, 7, 255]:
		var boundary_sink: RefCounted = Fixture.Sink.new()
		var boundary: E = _ready(f, boundary_sink)
		var expected_message: T.Message = f._local(1)
		expected_message.kind = T.Kind.GOODBYE
		expected_message.reason = close_reason
		var expected_packet: PackedByteArray = Codec.encode(expected_message, f._limits(2)).bytes
		var code: int = boundary.close(2) if close_reason == 0 else boundary.close(2, close_reason)
		context.equal(code, I.Code.OK, "close reason %d accepted" % close_reason)
		var status: Dictionary = boundary.status()
		context.equal(status.state, "terminated", "close reason %d terminal state" % close_reason)
		context.equal(status.terminated, true, "close reason %d terminal flag" % close_reason)
		context.equal([status.now_us, status.last_send_us], [2, 2], "close reason %d clock and send time" % close_reason)
		var packets: Array[PackedByteArray] = boundary.drain_outbox()
		context.equal(packets.size(), 3, "close reason %d queues three goodbyes" % close_reason)
		for packet: PackedByteArray in packets:
			context.equal(packet.size(), 45, "close reason %d packet size" % close_reason)
			context.equal(packet, expected_packet, "close reason %d exact encoded goodbye" % close_reason)
		var events: Array[Dictionary] = boundary.drain_events()
		context.equal(events.size(), 1, "close reason %d publishes one event" % close_reason)
		if events.size() == 1:
			_assert_disconnect_event(context, events[0], close_reason, "close reason %d event" % close_reason)
		context.equal(boundary.drain_transitions(), [], "close reason %d records no transition" % close_reason)
		context.equal(boundary.poll(3), I.Code.TERMINATED, "close reason %d terminal poll gate" % close_reason)
		context.equal(boundary.close(3, close_reason), I.Code.TERMINATED, "close reason %d repeated close refuses" % close_reason)
		context.equal(boundary.close(-1, -1), I.Code.TERMINATED, "close reason %d terminal gate precedes clock and reason" % close_reason)
		context.equal(boundary.receive(_goodbye_packet(f, close_reason), f._id(2), 3), I.Code.TERMINATED, "close reason %d terminal receive gate" % close_reason)
		context.equal(
			{ "outbox": boundary.drain_outbox(), "events": boundary.drain_events(), "transitions": boundary.drain_transitions() },
			{ "outbox": [], "events": [], "transitions": [] },
			"close reason %d terminal refusals publish nothing" % close_reason,
		)
	var limited_inputs: I.Options = I.Options.new()
	limited_inputs.max_outbox = 2
	var limited_sink: RefCounted = Fixture.Sink.new()
	var limited: E = _ready(f, limited_sink, null, limited_inputs)
	var limited_before: Dictionary = limited.status()
	context.equal(limited.close(2, 7), I.Code.BACKPRESSURE, "close reports real outbox pressure")
	var pressed: Dictionary = limited.status()
	context.equal(pressed.state, "terminated", "pressured close still terminates")
	context.equal(pressed.terminated, true, "pressured close commits terminal flag")
	context.equal(pressed.now_us, 2, "pressured close advances operation clock")
	context.equal(pressed.last_send_us, limited_before.last_send_us, "pressured close preserves send clock")
	context.equal(limited.drain_outbox(), [], "pressured close commits no partial packets")
	context.equal(limited.drain_transitions(), [], "pressured close records no transition")
	var limited_events: Array[Dictionary] = limited.drain_events()
	context.equal(limited_events.size(), 1, "pressured close still publishes terminal cause")
	if limited_events.size() == 1:
		_assert_disconnect_event(context, limited_events[0], 7, "pressured close event")


func _receive_goodbye_checks(context: RefCounted, f: RefCounted) -> void:
	var sink: RefCounted = Fixture.Sink.new()
	var endpoint: E = _ready(f, sink)
	var before: Dictionary = endpoint.status()
	var packet: PackedByteArray = _goodbye_packet(f, 7)
	context.equal(endpoint.receive(packet, f._id(3), 2), I.Code.WRONG_SOURCE, "wrong attributed sender refused")
	context.equal(endpoint.receive(packet, "sender", 2), I.Code.INVALID_ARGUMENT, "non-byte attributed sender rejected")
	context.equal(endpoint.receive(PackedByteArray([1]), f._id(2), 2), I.Code.INVALID_PACKET, "malformed goodbye rejected before state")
	context.equal(endpoint.receive(packet.slice(0, 44), f._id(2), 2), I.Code.INVALID_PACKET, "truncated goodbye rejected")
	var trailing: PackedByteArray = packet.duplicate()
	trailing.append(0)
	context.equal(endpoint.receive(trailing, f._id(2), 2), I.Code.INVALID_PACKET, "trailing goodbye rejected")
	context.equal(endpoint.receive(PackedByteArray([1]), f._id(2), 0), I.Code.INVALID_ARGUMENT, "earlier clock precedes packet validation")
	context.equal(endpoint.receive(packet, f._id(3), 0), I.Code.INVALID_ARGUMENT, "earlier clock precedes source validation")
	context.equal(endpoint.receive(packet, f._id(2), 2.0), I.Code.INVALID_ARGUMENT, "float receive clock rejected")
	context.equal(endpoint.receive(PackedByteArray([1]), f._id(3), 2), I.Code.WRONG_SOURCE, "wrong source precedes malformed packet")
	var foreign_sender: T.Message = f._local(2)
	foreign_sender.kind = T.Kind.GOODBYE
	foreign_sender.reason = 7
	foreign_sender.sender_id = f._id(3)
	context.equal(endpoint.receive(f._encode(foreign_sender), f._id(2), 2), I.Code.WRONG_SOURCE, "foreign header sender refused")
	var foreign_session: T.Message = f._local(2)
	foreign_session.kind = T.Kind.GOODBYE
	foreign_session.reason = 7
	foreign_session.session_id = f._id(8, 16)
	context.equal(endpoint.receive(f._encode(foreign_session), f._id(2), 2), I.Code.WRONG_SOURCE, "foreign session refused")
	var zero_conn: T.Message = f._local(2)
	zero_conn.kind = T.Kind.GOODBYE
	zero_conn.reason = 7
	zero_conn.connection_id = f._id(0)
	context.equal(endpoint.receive(f._encode(zero_conn), f._id(2), 2), I.Code.WRONG_CONNECTION, "zero connection goodbye refused")
	var stale_era: T.Message = f._local(2)
	stale_era.kind = T.Kind.GOODBYE
	stale_era.reason = 7
	stale_era.connection_id = f._id(21)
	context.equal(endpoint.receive(f._encode(stale_era), f._id(2), 2), I.Code.WRONG_CONNECTION, "bound era mismatch refused")
	context.equal(endpoint.receive(f._encode(zero_conn), f._id(3), 2), I.Code.WRONG_SOURCE, "wrong source precedes connection check")
	f._assert_preserved(context, endpoint, sink, before, "running goodbye refusals preserve status, queues and sink")
	var reason0: E = _ready(f, Fixture.Sink.new())
	packet = _goodbye_packet(f, 0)
	context.equal(reason0.receive(packet, f._id(2), 2), I.Code.OK, "running goodbye reason 0 accepted")
	var status: Dictionary = reason0.status()
	context.equal(status.state, "terminated", "remote goodbye reason 0 terminates")
	context.equal(status.terminated, true, "remote goodbye reason 0 commits terminal flag")
	context.equal([status.now_us, status.last_recv_us], [2, 2], "remote goodbye commits receive and operation clocks")
	context.equal(reason0.drain_outbox(), [], "remote goodbye queues no reply")
	context.equal(reason0.drain_transitions(), [], "remote goodbye records no transition")
	var events: Array[Dictionary] = reason0.drain_events()
	context.equal(events.size(), 1, "remote goodbye reason 0 publishes one event")
	if events.size() == 1:
		_assert_disconnect_event(context, events[0], 0, "remote goodbye reason 0 event")
	context.equal(reason0.drain_events().size(), 0, "remote goodbye event drains once")
	context.equal(reason0.receive(packet, f._id(2), 3), I.Code.TERMINATED, "repeated goodbye hits terminal gate")
	context.equal(reason0.receive(packet, "bad", 3), I.Code.TERMINATED, "terminal gate precedes sender validation")
	context.equal(reason0.status(), status, "terminal goodbye status unchanged by refusal")
	var interrupted: E = _ready(f, Fixture.Sink.new())
	context.equal(interrupted.poll(500002), I.Code.OK, "interrupted goodbye fixture warns")
	interrupted.drain_outbox()
	var warning: Array[Dictionary] = interrupted.drain_events()
	context.equal(warning.size(), 1, "interrupted goodbye fixture emits warning")
	if warning.size() == 1:
		context.equal(warning[0], { "kind": "network_interrupted", "disconnect_timeout_ms": 1500 }, "interrupted goodbye warning payload")
	context.equal(interrupted.status().interrupted, true, "warning latches interrupted flag")
	packet = _goodbye_packet(f, 255)
	context.equal(interrupted.receive(packet, f._id(2), 600000), I.Code.OK, "interrupted goodbye reason 255 accepted")
	events = interrupted.drain_events()
	context.equal(events.size(), 2, "interrupted goodbye publishes resume and disconnect")
	if events.size() == 2:
		context.equal(events[0], { "kind": "network_resumed" }, "resume precedes remote goodbye")
		_assert_disconnect_event(context, events[1], 255, "interrupted remote goodbye event")
	var interrupted_status: Dictionary = interrupted.status()
	context.equal(interrupted_status.state, "terminated", "interrupted goodbye terminates")
	context.equal(interrupted_status.interrupted, false, "goodbye clears the prior interruption latch")
	context.equal(interrupted_status.last_recv_us, 600000, "goodbye refreshes receive clock")
	context.equal(interrupted.drain_outbox(), [], "interrupted goodbye replies nothing")


func _endpoint_state_gate_checks(context: RefCounted, f: RefCounted) -> void:
	var goodbye: PackedByteArray = _goodbye_packet(f, 7)
	var zero_message: T.Message = f._local(2)
	zero_message.kind = T.Kind.GOODBYE
	zero_message.reason = 7
	zero_message.connection_id = f._id(0)
	var zero_packet: PackedByteArray = f._encode(zero_message)
	var handshake: H.Options = H.Options.new()
	handshake.roundtrips = 1
	var disabled_options: L.Options = L.Options.new()
	disabled_options.enabled = false
	var rows: Array[Dictionary] = [
		{ "label": "initializing disabled", "lifecycle": null, "begin": false },
		{ "label": "synchronizing disabled", "lifecycle": null, "begin": true },
		{ "label": "initializing enabled", "lifecycle": L.Options.new(), "begin": false },
		{ "label": "synchronizing enabled", "lifecycle": L.Options.new(), "begin": true },
		{ "label": "initializing explicit disabled", "lifecycle": disabled_options, "begin": false },
	]
	for row: Dictionary in rows:
		var sink: RefCounted = Fixture.Sink.new()
		var endpoint: E = E.new()
		var lifecycle: L.Options = row.lifecycle if row.lifecycle is L.Options else null
		var enabled: bool = lifecycle != null and lifecycle.enabled
		context.equal(endpoint.configure(f._local(1), f._id(2), handshake, I.Options.new(), sink.accept, row.lifecycle), I.Code.OK, row.label + " configures")
		context.equal(endpoint.status().state, "initializing", row.label + " starts initializing")
		if row.begin:
			context.equal(endpoint.begin(0, f._id(1, 16)), I.Code.OK, row.label + " begins")
			context.equal(endpoint.status().state, "synchronizing", row.label + " reaches synchronizing")
			context.equal(endpoint.begin(1, f._id(2, 16)), I.Code.WRONG_STATE, row.label + " rejects second synchronize")
			endpoint.drain_outbox()
			endpoint.drain_events()
			endpoint.drain_transitions()
		var before: Dictionary = endpoint.status()
		context.equal(endpoint.close(0), I.Code.WRONG_STATE, row.label + " close requires enabled running")
		context.equal(endpoint.close(0, -1), I.Code.WRONG_STATE, row.label + " close state before reason")
		var expected_receive: int = I.Code.OK if enabled and row.begin else (I.Code.WRONG_STATE if enabled else I.Code.UNSUPPORTED_KIND)
		context.equal(endpoint.receive(goodbye, f._id(2), 1), expected_receive, row.label + " goodbye admission")
		context.equal(endpoint.receive(zero_packet, f._id(2), 1), I.Code.WRONG_CONNECTION, row.label + " zero connection precedes state")
		f._assert_preserved(context, endpoint, sink, before, row.label + " refusals preserve state")
		if lifecycle != null and not enabled:
			_assert_lifecycle_status_absent(context, endpoint, row.label)
	var explicit_roster: Array[PackedByteArray] = []
	var explicit_running: E = f._ready(Fixture.Sink.new(), null, explicit_roster, 0, 65536, 65536, -1, 0, disabled_options)
	context.equal(explicit_running.status().state, "running", "explicit disabled running fixture state")
	context.equal(explicit_running.close(2), I.Code.WRONG_STATE, "explicit disabled running close refused")
	context.equal(explicit_running.receive(goodbye, f._id(2), 2), I.Code.UNSUPPORTED_KIND, "explicit disabled running goodbye refused")
	_assert_lifecycle_status_absent(context, explicit_running, "explicit disabled running endpoint")
	var disabled_sink: RefCounted = Fixture.Sink.new()
	var disabled: E = f._ready(disabled_sink)
	context.equal(disabled.status().state, "running", "disabled running fixture state")
	var disabled_before: Dictionary = disabled.status()
	context.equal(disabled.close(2), I.Code.WRONG_STATE, "disabled running close refused")
	context.equal(disabled.close(2, -1), I.Code.WRONG_STATE, "disabled close state before reason validation")
	context.equal(disabled.receive(goodbye, f._id(2), 2), I.Code.UNSUPPORTED_KIND, "disabled running goodbye refused")
	context.equal(disabled.receive(zero_packet, f._id(2), 2), I.Code.WRONG_CONNECTION, "disabled zero connection precedes kind refusal")
	f._assert_preserved(context, disabled, disabled_sink, disabled_before, "disabled running refusals preserve state")
	var mismatch_sink: RefCounted = Fixture.Sink.new()
	var mismatch: E = E.new()
	context.equal(mismatch.configure(f._local(1), f._id(2), handshake, I.Options.new(), mismatch_sink.accept, L.Options.new()), I.Code.OK, "mismatch fixture configures")
	context.equal(mismatch.begin(0, f._id(1, 16)), I.Code.OK, "mismatch fixture begins")
	var reply: T.Message = f._local(2)
	reply.kind = T.Kind.SYNC_REPLY
	reply.token = f._id(1, 16)
	reply.config.fps = 30
	context.equal(mismatch.receive(f._encode(reply, 2), f._id(2), 1), I.Code.OK, "incompatible reply admitted")
	context.equal(mismatch.status().handshake.mismatch.get("field", ""), "fps", "sticky mismatch recorded")
	mismatch.drain_outbox()
	mismatch.drain_events()
	mismatch.drain_transitions()
	var mismatch_before: Dictionary = mismatch.status()
	context.equal(mismatch.close(2), I.Code.WRONG_STATE, "mismatched synchronizing close refused")
	context.equal(mismatch.receive(goodbye, f._id(2), 2), I.Code.WRONG_STATE, "mismatched synchronizing goodbye refused")
	context.equal(mismatch.receive(zero_packet, f._id(2), 2), I.Code.WRONG_CONNECTION, "mismatch state zero connection precedence")
	f._assert_preserved(context, mismatch, mismatch_sink, mismatch_before, "mismatch refusals preserve handshake state")


func _shutdown_delay_checks(context: RefCounted, f: RefCounted) -> void:
	var endpoint: E = _ready(f, Fixture.Sink.new())
	context.equal(endpoint.poll(500001), I.Code.OK, "interrupt equality stays live")
	context.equal(endpoint.drain_events(), [], "no interruption at equality")
	endpoint.drain_outbox()
	context.equal(endpoint.poll(500002), I.Code.OK, "interrupt strict boundary")
	context.equal(endpoint.drain_events(), [{ "kind": "network_interrupted", "disconnect_timeout_ms": 1500 }], "interrupt margin")
	endpoint.drain_outbox()
	context.equal(endpoint.poll(2000001), I.Code.OK, "timeout equality remains running")
	context.equal(endpoint.status().state, "running", "equality cannot terminate or enter disconnected")
	context.equal(endpoint.drain_events(), [], "timeout equality emits nothing")
	endpoint.drain_outbox()
	context.equal(endpoint.poll(2000002), I.Code.OK, "timeout strict boundary terminates")
	var status: Dictionary = endpoint.status()
	context.equal(status.state, "terminated", "timeout publishes terminal state immediately")
	context.equal(status.terminated, true, "timeout commits terminal flag without shutdown delay")
	context.equal(status.now_us, 2000002, "timeout commits operation clock")
	context.equal(endpoint.drain_outbox(), [], "local timeout verdict queues no goodbye")
	var events: Array[Dictionary] = endpoint.drain_events()
	context.equal(events.size(), 1, "timeout publishes one event")
	if events.size() == 1:
		_assert_disconnect_event(context, events[0], "timeout", "timeout terminal event")
	context.equal(endpoint.poll(7000002), I.Code.TERMINATED, "terminated timeout cannot enter a later shutdown")
	context.equal(endpoint.status().state, "terminated", "no post-timeout shutdown window exists")
	context.equal(endpoint.drain_events(), [], "later poll emits no second event")


func _session_termination_checks(context: RefCounted) -> void:
	var fixture: RefCounted = PeerFixture.new()
	var mesh: Dictionary = fixture._build(context, 3, 0, false, 128, true, false, 8, L.Options.new())
	var peers: Array = mesh.peers
	var live_peer: RefCounted = peers[0]
	fixture._drain(mesh)
	for peer: RefCounted in peers:
		peer.drain_events()
		peer.drain_transitions()
	context.equal(live_peer.poll(500002), I.Code.OK, "session fixture crosses interruption threshold")
	live_peer.drain_outbox()
	live_peer.drain_events()
	var remote: RefCounted = peers[2]
	context.equal(remote.poll(600000), I.Code.OK, "live third peer refreshes contact")
	var contact_packets: Array[Dictionary] = fixture._drain(mesh)
	var delivered: bool = false
	for packet: Dictionary in contact_packets:
		if packet.from == 2 and packet.to == 0 and not delivered:
			context.equal(live_peer.receive(packet.bytes, fixture._id(2), 600000), I.Code.OK, "live peer accepts third peer contact")
			delivered = true
	context.equal(delivered, true, "third peer emitted live contact")
	live_peer.drain_outbox()
	live_peer.drain_events()
	context.equal(live_peer.poll(2000002), I.Code.OK, "one endpoint timeout terminates fixed membership")
	context.equal(live_peer.network_status().state, "terminated", "session termination publishes terminal state")
	context.equal(live_peer.status().reason, Types.Code.PROTOCOL_FAILED, "HALT timeout terminates fixed membership")
	var packets: Array = live_peer.drain_outbox()
	var reasons: Array[int] = []
	var destinations: Array[PackedByteArray] = []
	var limits: T.Limits = T.Limits.new()
	for packet: Variant in packets:
		var decoded: T.Result = Codec.decode(packet.bytes, limits)
		if decoded.code == T.Code.OK and decoded.message.kind == T.Kind.GOODBYE:
			reasons.append(decoded.message.reason)
			destinations.append(packet.to)
	context.equal(reasons, [255, 255, 255], "session termination goodbyes use reason 255")
	context.equal(destinations, [fixture._id(2), fixture._id(2), fixture._id(2)], "session termination targets the live link with three packets")


func _lifecycle_status_keys() -> Array[String]:
	var keys: Array[String] = []
	keys.append_array(
		[
			"last_recv_us",
			"last_send_us",
			"last_quality_us",
			"clock_origin_us",
			"interrupted",
			"round_trip_time_ms",
			"local_frame_advantage",
			"remote_frame_advantage",
			"average_frame_advantage",
			"local_advantages",
			"remote_advantages",
			"local_advantage_sum",
			"remote_advantage_sum",
		]
	)
	return keys


func _packet_digests(packets: Array) -> Array[String]:
	var result: Array[String] = []
	for packet: Variant in packets:
		result.append(packet.to.hex_encode() + ":" + packet.bytes.hex_encode())
	return result


func _peer_snapshot(peer: RefCounted) -> Dictionary:
	var observed: Types.Status = peer.status()
	return {
		"network": peer.network_status(),
		"lifecycle": observed.lifecycle,
		"reason": observed.reason,
		"current_frame": observed.current_frame,
		"confirmed_frame": observed.confirmed_frame,
		"pending_rollback_frame": observed.pending_rollback_frame,
		"outbox": _packet_digests(peer.drain_outbox()),
		"events": peer.drain_events(),
		"transitions": peer.drain_transitions(),
	}


func _assert_lifecycle_status_absent(context: RefCounted, endpoint: E, label: String) -> void:
	var status: Dictionary = endpoint.status()
	var present: Array[String] = []
	for key: String in _lifecycle_status_keys():
		if status.has(key):
			present.append(key)
	context.equal(present, [], label + " lacks lifecycle status keys")


func _session_close_checks(context: RefCounted) -> void:
	var fixture: RefCounted = PeerFixture.new()
	var disabled_options: L.Options = L.Options.new()
	disabled_options.enabled = false
	var disabled_mesh: Dictionary = fixture._build(context, 2, 0, false, 128, true, false, 8, disabled_options)
	var disabled_peers: Array = disabled_mesh.peers
	var disabled_peer: RefCounted = disabled_peers[0]
	fixture._drain(disabled_mesh)
	for peer: RefCounted in disabled_peers:
		peer.drain_events()
		peer.drain_transitions()
	context.equal(disabled_peer.close(2, 7), I.Code.WRONG_STATE, "disabled session close returns endpoint refusal")
	context.equal(disabled_peer.network_status().state, "terminated", "disabled session close still terminates")
	context.equal(disabled_peer.status().reason, Types.Code.TERMINATED, "disabled session close retains best effort halt reason")
	context.equal(disabled_peer.status().lifecycle, Types.Lifecycle.TERMINATED, "disabled session close terminates lifecycle")
	context.equal(_packet_digests(disabled_peer.drain_outbox()), [], "disabled session close queues no goodbyes")
	var enabled_mesh: Dictionary = fixture._build(context, 2, 0, false, 128, true, false, 8, L.Options.new())
	var enabled_peers: Array = enabled_mesh.peers
	var enabled_peer: RefCounted = enabled_peers[0]
	fixture._drain(enabled_mesh)
	for peer: RefCounted in enabled_peers:
		peer.drain_events()
		peer.drain_transitions()
	var before: Dictionary = _peer_snapshot(enabled_peer)
	for bad_time: Variant in [-1, 1.0, true, null, "1"]:
		context.equal(enabled_peer.close(bad_time, 7), I.Code.INVALID_ARGUMENT, "peer close invalid clock %s rejected" % str(bad_time))
		context.equal(_peer_snapshot(enabled_peer), before, "peer close invalid clock %s preserves running state" % str(bad_time))
	for bad_reason: Variant in [-1, 256, 1.0, true, null, "7"]:
		context.equal(enabled_peer.close(2, bad_reason), I.Code.INVALID_ARGUMENT, "peer close invalid reason %s rejected" % str(bad_reason))
		context.equal(_peer_snapshot(enabled_peer), before, "peer close invalid reason %s preserves running state" % str(bad_reason))
	context.equal(enabled_peer.close(2, 7), I.Code.OK, "peer close queues reason 7 goodbyes")
	context.equal(enabled_peer.network_status().state, "terminated", "peer close terminates network state")
	context.equal(enabled_peer.status().reason, Types.Code.TERMINATED, "peer close terminates core reason")
	context.equal(enabled_peer.status().lifecycle, Types.Lifecycle.TERMINATED, "peer close terminates lifecycle")
	var packets: Array = enabled_peer.drain_outbox()
	var reasons: Array[int] = []
	var destinations: Array[PackedByteArray] = []
	var limits: T.Limits = T.Limits.new()
	for packet: Variant in packets:
		var decoded: T.Result = Codec.decode(packet.bytes, limits)
		if decoded.code == T.Code.OK and decoded.message.kind == T.Kind.GOODBYE:
			reasons.append(decoded.message.reason)
			destinations.append(packet.to)
	context.equal(reasons, [7, 7, 7], "peer close queues three reason 7 goodbyes")
	context.equal(destinations, [fixture._id(1), fixture._id(1), fixture._id(1)], "peer close targets the open link with three packets")
	context.equal(enabled_peer.close(3, 9), I.Code.TERMINATED, "repeated peer close refuses after termination")
	context.equal(_packet_digests(enabled_peer.drain_outbox()), [], "repeated peer close queues no additional packets")
