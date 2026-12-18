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


func _ready(fixture: RefCounted, sink: RefCounted, options: L.Options = null, inputs: I.Options = null) -> E:
	var endpoint: E = E.new()
	var handshake: H.Options = H.Options.new()
	handshake.roundtrips = 1
	endpoint.configure(fixture._local(), fixture._id(2), handshake, inputs if inputs != null else I.Options.new(), sink.accept, options if options != null else L.Options.new())
	endpoint.begin(0, fixture._id(1, 16))
	endpoint.drain_outbox()
	var reply: T.Message = fixture._local(2)
	reply.kind = T.Kind.SYNC_REPLY
	reply.token = fixture._id(1, 16)
	endpoint.receive(fixture._encode(reply), fixture._id(2), 1)
	endpoint.drain_events()
	endpoint.drain_transitions()
	return endpoint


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
