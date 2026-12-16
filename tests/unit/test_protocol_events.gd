extends RefCounted

# Value: protects=protocol event payloads and ownership; fails_when=kind, field, boundary or drain ownership drifts; why_new=event.rs had no scope; seam=none
const Handshake = preload("res://addons/fortress_rollback/protocol/handshake.gd")
const H = preload("res://addons/fortress_rollback/protocol/handshake_types.gd")
const Endpoint = preload("res://addons/fortress_rollback/protocol/input_endpoint.gd")
const I = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")
const L = preload("res://addons/fortress_rollback/protocol/lifecycle_types.gd")
const T = preload("res://addons/fortress_rollback/protocol/protocol_types.gd")
const Fixture = preload("res://tests/unit/test_input_endpoint.gd")


func cases() -> PackedStringArray:
	return PackedStringArray(["event_surface"])


func run_case(_name: String, context: RefCounted) -> void:
	_event_surface(context)
	context.finish()


func _event_surface(context: RefCounted) -> void:
	_assert_handshake_events(context)
	_assert_lifecycle_events(context)
	_assert_input_events(context)
	_assert_extension_events(context)
	_assert_event_ownership(context)


func _assert_event(context: RefCounted, event: Dictionary, expected: Dictionary, label: String) -> void:
	context.equal(event.keys().size(), expected.keys().size(), label + " exact field count")
	for key: String in expected:
		context.equal(event.has(key), true, label + " field " + key)
		context.equal(typeof(event.get(key)), typeof(expected[key]), label + " type " + key)
	context.equal(event, expected, label + " exact payload")


func _assert_reason(context: RefCounted, reason: Variant, expected: Dictionary, label: String) -> void:
	context.equal(reason is Dictionary, true, label + " dictionary")
	if not reason is Dictionary:
		return
	_assert_event(context, reason, expected, label)


## Checks one pinned Event variant as a local dictionary: kind, types, values and no extra fields.
func _assert_handshake_events(context: RefCounted) -> void:
	var fixture: RefCounted = Fixture.new()
	var options: H.Options = H.Options.new()
	options.roundtrips = 3
	options.retry_interval_us = 200
	var endpoint: Handshake = Handshake.new()
	context.equal(endpoint.configure(fixture._local(1), fixture._id(2), options), H.Code.OK, "synchronizing configure")
	context.equal(endpoint.begin(5000, fixture._id(1, 16)), H.Code.OK, "synchronizing begin")
	endpoint.drain_outbox()
	context.equal(endpoint.drain_events().size(), 0, "synchronizing silent before a reply")
	context.equal(endpoint.receive(fixture._encode(_reply(fixture, 1)), fixture._id(2), 6000, fixture._id(2, 16)), H.Code.OK, "synchronizing first reply")
	var events: Array[Dictionary] = endpoint.drain_events()
	context.equal(events.size(), 1, "synchronizing one progress event")
	if events.size() == 1:
		_assert_event(context, events[0], { "kind": "synchronizing", "total": 3, "count": 1, "total_requests_sent": 1, "elapsed_ms": 1 }, "synchronizing")
	context.equal(endpoint.drain_outbox().size(), 1, "synchronizing queues the follow-up request")
	context.equal(endpoint.receive(fixture._encode(_reply(fixture, 2)), fixture._id(2), 7500, fixture._id(3, 16)), H.Code.OK, "synchronizing second reply")
	events = endpoint.drain_events()
	context.equal(events.size(), 1, "synchronizing second progress event")
	if events.size() == 1:
		_assert_event(context, events[0], { "kind": "synchronizing", "total": 3, "count": 2, "total_requests_sent": 2, "elapsed_ms": 2 }, "synchronizing second")
	context.equal(endpoint.receive(fixture._encode(_reply(fixture, 3)), fixture._id(2), 9000), H.Code.OK, "synchronizing final reply")
	events = endpoint.drain_events()
	context.equal(events.size(), 1, "synchronized one completion event")
	if events.size() == 1:
		_assert_event(context, events[0], { "kind": "synchronized" }, "synchronized")

	for timeout_case: Dictionary in [
		{ "timeout_us": 0, "begin": 5000000, "poll": 5000001, "elapsed": 0, "label": "zero timeout" },
		{ "timeout_us": 1999, "begin": 1000, "poll": 3000, "elapsed": 2, "label": "floored timeout" },
	]:
		var timed_options: H.Options = H.Options.new()
		timed_options.roundtrips = 1
		timed_options.retry_interval_us = 100000
		timed_options.timeout_us = timeout_case.timeout_us
		var timed: Handshake = Handshake.new()
		context.equal(timed.configure(fixture._local(1), fixture._id(2), timed_options), H.Code.OK, "timeout configure " + timeout_case.label)
		context.equal(timed.begin(timeout_case.begin, fixture._id(1, 16)), H.Code.OK, "timeout begin " + timeout_case.label)
		timed.drain_outbox()
		context.equal(timed.poll(timeout_case.poll), H.Code.OK, "timeout poll " + timeout_case.label)
		events = timed.drain_events()
		context.equal(events.size(), 1, "timeout one event " + timeout_case.label)
		if events.size() == 1:
			_assert_event(context, events[0], { "kind": "sync_timeout", "elapsed_ms": timeout_case.elapsed }, timeout_case.label)

	var mismatch_options: H.Options = H.Options.new()
	mismatch_options.roundtrips = 1
	var mismatch: Dictionary = { "fps": 30 }
	var mismatched: Handshake = Handshake.new()
	context.equal(mismatched.configure(fixture._local(1), fixture._id(2), mismatch_options), H.Code.OK, "incompatible configure")
	context.equal(mismatched.begin(0, fixture._id(1, 16)), H.Code.OK, "incompatible begin")
	mismatched.drain_outbox()
	context.equal(mismatched.receive(fixture._encode(_reply(fixture, 1, mismatch)), fixture._id(2), 1), H.Code.OK, "incompatible reply")
	events = mismatched.drain_events()
	context.equal(events.size(), 1, "incompatible one event")
	if events.size() == 1:
		_assert_event(context, events[0], { "kind": "incompatible", "reason": { "field": "fps", "ours": 60, "theirs": 30 } }, "incompatible")
		_assert_reason(context, events[0].get("reason"), { "field": "fps", "ours": 60, "theirs": 30 }, "incompatible reason")
	context.equal(mismatched.status().state, "synchronizing", "incompatible stays synchronizing")
	context.equal(mismatched.status().mismatch, { "field": "fps", "ours": 60, "theirs": 30 }, "incompatible keeps oriented mismatch")


func _assert_lifecycle_events(context: RefCounted) -> void:
	var fixture: RefCounted = Fixture.new()
	var sink: RefCounted = Fixture.Sink.new()
	var endpoint: Endpoint = _running_input(fixture, sink, null, null)
	context.equal(endpoint.poll(500002), I.Code.OK, "interruption poll")
	var events: Array[Dictionary] = endpoint.drain_events()
	context.equal(events.size(), 1, "interruption one event")
	if events.size() == 1:
		_assert_event(context, events[0], { "kind": "network_interrupted", "disconnect_timeout_ms": 1500 }, "network_interrupted")
	endpoint.drain_outbox()
	var keepalive: T.Message = fixture._local(2)
	keepalive.kind = T.Kind.KEEP_ALIVE
	context.equal(endpoint.receive(fixture._encode(keepalive), fixture._id(2), 600000), I.Code.OK, "resume keepalive")
	events = endpoint.drain_events()
	context.equal(events.size(), 1, "resume one event")
	if events.size() == 1:
		_assert_event(context, events[0], { "kind": "network_resumed" }, "network_resumed")

	var timed: Endpoint = _running_input(fixture, Fixture.Sink.new(), null, null)
	context.equal(timed.poll(500002), I.Code.OK, "timeout interruption poll")
	timed.drain_events()
	context.equal(timed.poll(2000002), I.Code.OK, "timeout poll")
	events = timed.drain_events()
	context.equal(events.size(), 1, "timeout one disconnect event")
	if events.size() == 1:
		_assert_event(context, events[0], { "kind": "disconnected", "reason": "timeout" }, "disconnected timeout")
	context.equal(timed.status().state, "terminated", "timeout terminates")

	var goodbye_endpoint: Endpoint = _running_input(fixture, Fixture.Sink.new(), null, null)
	var goodbye: T.Message = fixture._local(2)
	goodbye.kind = T.Kind.GOODBYE
	goodbye.reason = 7
	context.equal(goodbye_endpoint.receive(fixture._encode(goodbye), fixture._id(2), 2), I.Code.OK, "goodbye receive")
	events = goodbye_endpoint.drain_events()
	context.equal(events.size(), 1, "goodbye one event")
	if events.size() == 1:
		_assert_event(context, events[0], { "kind": "disconnected", "reason": 7 }, "disconnected goodbye")
	context.equal(goodbye_endpoint.status().state, "terminated", "goodbye terminates")

	var closed: Endpoint = _running_input(fixture, Fixture.Sink.new(), null, null)
	context.equal(closed.close(2, 9), I.Code.OK, "local close")
	events = closed.drain_events()
	context.equal(events.size(), 1, "local close one event")
	if events.size() == 1:
		_assert_event(context, events[0], { "kind": "disconnected", "reason": 9 }, "disconnected close")

	var checksum: PackedByteArray = fixture._id(77, 16)
	var report: T.Message = fixture._local(2)
	report.kind = T.Kind.CHECKSUM_REPORT
	report.frame = 123
	report.checksum = checksum
	var checksum_endpoint: Endpoint = _running_input(fixture, Fixture.Sink.new(), null, null)
	context.equal(checksum_endpoint.receive(fixture._encode(report), fixture._id(2), 2), I.Code.OK, "checksum receive")
	events = checksum_endpoint.drain_events()
	context.equal(events.size(), 1, "checksum one event")
	if events.size() == 1:
		_assert_event(context, events[0], { "kind": "checksum_received", "frame": 123, "checksum": checksum }, "checksum_received")
	context.equal(checksum_endpoint.drain_events().is_empty(), true, "checksum drain consumes once")


func _assert_input_events(context: RefCounted) -> void:
	var fixture: RefCounted = Fixture.new()
	var sink: RefCounted = Fixture.Sink.new()
	var endpoint: Endpoint = _running_input(fixture, sink, null, null)
	context.equal(endpoint.receive(fixture._encode(fixture._input(0, PackedByteArray([7]))), fixture._id(2), 2), I.Code.OK, "input first flight")
	var events: Array[Dictionary] = endpoint.drain_events()
	context.equal(events.size(), 1, "input one summary event")
	if events.size() == 1:
		_assert_event(context, events[0], { "kind": "inputs_received", "start_frame": 0, "frame_count": 1 }, "inputs_received one")
	context.equal(sink.frames, { 0: PackedByteArray([7]) }, "input rows reach the sink")
	context.equal(endpoint.receive(fixture._encode(fixture._input(0, PackedByteArray([7, 8]))), fixture._id(2), 3), I.Code.OK, "input replay with one new frame")
	events = endpoint.drain_events()
	context.equal(events.size(), 1, "input replay one new frame event")
	if events.size() == 1:
		_assert_event(context, events[0], { "kind": "inputs_received", "start_frame": 1, "frame_count": 1 }, "inputs_received replay")
	context.equal(endpoint.receive(fixture._encode(fixture._input(0, PackedByteArray([7]))), fixture._id(2), 4), I.Code.OK, "duplicate-only flight accepted")
	context.equal(endpoint.drain_events().size(), 0, "duplicate-only flight publishes no input event")
	context.equal(endpoint.receive(fixture._encode(fixture._input(2, PackedByteArray([9, 10]))), fixture._id(2), 5), I.Code.OK, "input new batched flight")
	events = endpoint.drain_events()
	context.equal(events.size(), 1, "input one batched summary event")
	if events.size() == 1:
		_assert_event(context, events[0], { "kind": "inputs_received", "start_frame": 2, "frame_count": 2 }, "inputs_received batch")

	var refused: RefCounted = Fixture.Sink.new()
	refused.fail_frame = 1
	var failing: Endpoint = _running_input(fixture, refused, null, null)
	context.equal(failing.receive(fixture._encode(fixture._input(0, PackedByteArray([7, 8]))), fixture._id(2), 2), I.Code.INPUT_FAILED, "input sink refusal")
	events = failing.drain_events()
	context.equal(events.size(), 1, "input failure one event")
	if events.size() == 1:
		_assert_event(context, events[0], { "kind": "input_failed", "frame": 1 }, "input_failed")
	context.equal(failing.status().state, "terminated", "input failure terminates")


func _assert_extension_events(context: RefCounted) -> void:
	var fixture: RefCounted = Fixture.new()
	var capacity_options: I.Options = I.Options.new()
	capacity_options.max_events = 1
	var capacity: Endpoint = _running_input(fixture, Fixture.Sink.new(), capacity_options, null)
	var first_checksum: PackedByteArray = fixture._id(41, 16)
	var first: T.Message = fixture._local(2)
	first.kind = T.Kind.CHECKSUM_REPORT
	first.frame = 1
	first.checksum = first_checksum
	context.equal(capacity.receive(fixture._encode(first), fixture._id(2), 2), I.Code.OK, "capacity first report")
	var second_checksum: PackedByteArray = fixture._id(42, 16)
	var second: T.Message = fixture._local(2)
	second.kind = T.Kind.CHECKSUM_REPORT
	second.frame = 2
	second.checksum = second_checksum
	context.equal(capacity.receive(fixture._encode(second), fixture._id(2), 3), I.Code.BACKPRESSURE, "capacity second report refused")
	var events: Array[Dictionary] = capacity.drain_events()
	context.equal(events.size(), 2, "capacity retains the queued event and fatal diagnostic")
	if events.size() == 2:
		_assert_event(context, events[0], { "kind": "checksum_received", "frame": 1, "checksum": first_checksum }, "capacity first event")
		_assert_event(
			context,
			events[1],
			{ "kind": "event_capacity_exceeded", "terminal_cause": [{ "kind": "checksum_received", "frame": 2, "checksum": second_checksum }] },
			"event_capacity_exceeded",
		)
		var causes: Variant = events[1].get("terminal_cause", [])
		context.equal(causes is Array, true, "capacity terminal cause array")
		if causes is Array:
			context.equal(causes.size(), 1, "capacity terminal cause count")
			if causes.size() == 1:
				_assert_event(context, causes[0], { "kind": "checksum_received", "frame": 2, "checksum": second_checksum }, "capacity terminal cause")
	context.equal(capacity.drain_events().is_empty(), true, "capacity drain consumes once")
	context.equal(capacity.status().state, "terminated", "capacity fatal terminates")

	var barrier: T.Message = fixture._local(2)
	barrier.kind = T.Kind.DROP_BARRIER
	barrier.phase = 1
	barrier.stage = 2
	barrier.reason = 3
	barrier.coordinator = 4
	barrier.coordinator_generation = 5
	barrier.operation = 6
	barrier.target_set_digest = 7
	barrier.participants_digest = 8
	barrier.cut = 9
	barrier.bound = 10
	barrier.available_through = 11
	barrier.cut_digest = 12
	barrier.chunk_index = 13
	barrier.chunk_count = 14
	barrier.witnessed = 1
	barrier.data = PackedByteArray([0, 0, 0])
	barrier.bytes = PackedByteArray([1, 2, 3])
	var barrier_endpoint: Endpoint = _running_input(fixture, Fixture.Sink.new(), null, null)
	context.equal(barrier_endpoint.receive(fixture._encode(barrier), fixture._id(2), 2), I.Code.OK, "barrier receive")
	events = barrier_endpoint.drain_events()
	context.equal(events.size(), 1, "barrier one event")
	if events.size() == 1:
		_assert_event(
			context,
			events[0],
			{
				"kind": "drop_barrier",
				"phase": 1,
				"stage": 2,
				"reason": 3,
				"operation": 6,
				"coordinator": 4,
				"coordinator_generation": 5,
				"target_set_digest": 7,
				"participants_digest": 8,
				"cut": 9,
				"bound": 10,
				"available_through": 11,
				"cut_digest": 12,
				"chunk_index": 13,
				"chunk_count": 14,
				"witnessed": 1,
				"slots": PackedByteArray([0, 0, 0]),
				"bytes": PackedByteArray([1, 2, 3]),
			},
			"drop_barrier",
		)
	context.equal(barrier_endpoint.drain_events().is_empty(), true, "barrier drain consumes once")

	var gated: Endpoint = _running_input(fixture, Fixture.Sink.new(), null, null)
	var stale: T.Message = fixture._local(2)
	stale.kind = T.Kind.GOODBYE
	stale.reason = 7
	stale.connection_id = fixture._id(21)
	context.equal(gated.receive(fixture._encode(stale), fixture._id(2), 2), I.Code.WRONG_CONNECTION, "stale era goodbye refused")
	context.equal(gated.drain_events().is_empty(), true, "stale era goodbye publishes no event")
	context.equal(gated.status().state, "running", "stale era goodbye leaves the link running")


func _assert_event_ownership(context: RefCounted) -> void:
	var fixture: RefCounted = Fixture.new()
	var options: H.Options = H.Options.new()
	options.roundtrips = 1
	var endpoint: Handshake = Handshake.new()
	context.equal(endpoint.configure(fixture._local(1), fixture._id(2), options), H.Code.OK, "ownership configure")
	context.equal(endpoint.begin(0, fixture._id(1, 16)), H.Code.OK, "ownership begin")
	endpoint.drain_outbox()
	context.equal(endpoint.receive(fixture._encode(_reply(fixture, 1, { "fps": 30 })), fixture._id(2), 1), H.Code.OK, "ownership mismatch reply")
	var drained: Array[Dictionary] = endpoint.drain_events()
	context.equal(drained.size(), 1, "ownership drained mismatch")
	context.equal(endpoint.drain_events().size(), 0, "ownership drain empties")
	if drained.size() == 1:
		var event: Dictionary = drained[0]
		event.reason.ours = 1
		event.kind = "mutated"
		context.equal(endpoint.status().mismatch, { "field": "fps", "ours": 60, "theirs": 30 }, "drained mismatch detached")


func _reply(fixture: RefCounted, token_value: int, changes: Dictionary = { }) -> T.Message:
	var message: T.Message = fixture._local(2)
	message.kind = T.Kind.SYNC_REPLY
	message.token = fixture._id(token_value, 16)
	for field: String in changes:
		message.config.set(field, changes[field])
	return message


func _running_input(fixture: RefCounted, sink: RefCounted, inputs: I.Options, lifecycle: L.Options) -> Endpoint:
	var endpoint: Endpoint = Endpoint.new()
	var handshake: H.Options = H.Options.new()
	handshake.roundtrips = 1
	endpoint.configure(
		fixture._local(1),
		fixture._id(2),
		handshake,
		inputs if inputs != null else I.Options.new(),
		sink.accept,
		lifecycle if lifecycle != null else L.Options.new(),
	)
	endpoint.begin(0, fixture._id(1, 16))
	endpoint.drain_outbox()
	var reply: T.Message = fixture._local(2)
	reply.kind = T.Kind.SYNC_REPLY
	reply.token = fixture._id(1, 16)
	endpoint.receive(fixture._encode(reply), fixture._id(2), 1)
	endpoint.drain_events()
	endpoint.drain_transitions()
	return endpoint
