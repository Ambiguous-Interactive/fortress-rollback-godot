extends RefCounted

# Value: protects=byte handshake source/config/time/echo gates; fails_when=hostile traffic advances peers or partial queue failure; why_new=first endpoint; seam=none
const Endpoint = preload("res://addons/fortress_rollback/protocol/handshake.gd")
const H = preload("res://addons/fortress_rollback/protocol/handshake_types.gd")
const T = preload("res://addons/fortress_rollback/protocol/protocol_types.gd")
const Codec = preload("res://addons/fortress_rollback/protocol/protocol_codec.gd")
# Exact bytes from the retired and active wire fixtures documented in docs/reference/INVENTORY.md.
const RETIRED_WIRE_PACKETS: Dictionary = {
	"Rust v0.9.0 SyncRequest": "34120000000040302010",
	"Rust v1 SyncReply": "f55201003412000001000000807060500101000000030004003c0000000800780000001817161514131211",
	"Rust v5 DropPrepare": "f55205003412000012000000020007004030201008070605040302011817161514131211887766550200000000000000040009000500090004000000000000000000010002000300",
}
const PINNED_V6_WIRE_PACKETS: Dictionary = {
	"Fortress v6 SyncRequest": "f55206003412000000000000403020100101000000030004003c0000000800780000000807060504030201",
	"Fortress v6 SyncReply": "f55206003412000001000000807060500101000000030004003c0000000800780000001817161514131211",
	"Fortress v6 Input": "f552060034120000020000000200000000000000000a00000001020114000000070064000000320000000400000000000000aabbccdd",
}


class CountingEndpoint:
	extends Endpoint
	var identity_checks: int = 0


	func _nonzero(bytes: PackedByteArray, width: int) -> bool:
		identity_checks += 1
		return super._nonzero(bytes, width)


class FailingDecodeEndpoint:
	extends Endpoint
	var remaining_failures: int = 0


	func _decode_local(encoded: T.Result, limits: T.Limits) -> T.Result:
		if remaining_failures > 0:
			remaining_failures -= 1
			return T.Result.new(T.Code.INVALID_PACKET)
		return super._decode_local(encoded, limits)


func cases() -> PackedStringArray:
	return PackedStringArray(
		[
			"roundtrips",
			"echoes",
			"requests",
			"wire_layout",
			"tokens",
			"mismatch",
			"delay_profile",
			"time",
			"timers",
			"warnings",
			"trace_bounds",
			"trace_schema",
			"identity",
			"backpressure",
			"timeout_pressure",
			"ownership",
			"identity_preflight",
			"decode_preflight",
		]
	)


func run_case(name: String, context: RefCounted) -> void:
	match name:
		"roundtrips":
			_roundtrips(context)
		"echoes":
			_echoes(context)
		"requests":
			_requests(context)
		"wire_layout":
			_wire_layout(context)
		"tokens":
			_tokens(context)
		"mismatch":
			_mismatch(context)
		"delay_profile":
			_delay_profile(context)
		"time":
			_time(context)
		"timers":
			_timers(context)
		"warnings":
			_warnings(context)
		"trace_bounds":
			_trace_bounds(context)
		"trace_schema":
			_trace_schema(context)
		"identity":
			_identity(context)
		"backpressure":
			_backpressure(context)
		"timeout_pressure":
			_timeout_pressure(context)
		"ownership":
			_ownership(context)
		"identity_preflight":
			_identity_preflight(context)
		"decode_preflight":
			_decode_preflight(context)
	context.finish()


func _id(value: int, width: int = 8) -> PackedByteArray:
	var bytes: PackedByteArray = PackedByteArray()
	bytes.resize(width)
	bytes[0] = value
	return bytes


func _message(sender: int = 1, connection: int = 10) -> T.Message:
	var message: T.Message = T.Message.new()
	message.kind = T.Kind.SYNC_REQUEST
	message.session_id = _id(9, 16)
	message.sender_id = _id(sender)
	message.connection_id = _id(connection)
	message.config.roster = [_id(1), _id(2)]
	return message


func _endpoint(options: H.Options = null) -> Endpoint:
	var endpoint: Endpoint = Endpoint.new()
	var chosen: H.Options = options if options != null else H.Options.new()
	chosen.retry_interval_us = 200
	endpoint.configure(_message(), _id(2), chosen)
	return endpoint


func _delay_endpoint(delay: int, options: H.Options) -> Endpoint:
	var local: T.Message = _message()
	local.config.input_delay = delay
	var endpoint: Endpoint = Endpoint.new()
	endpoint.configure(local, _id(2), options)
	return endpoint


func _timed_endpoint(options: H.Options) -> Endpoint:
	var endpoint: Endpoint = Endpoint.new()
	endpoint.configure(_message(), _id(2), options)
	return endpoint


func _decoded(packet: PackedByteArray) -> T.Message:
	return Codec.decode(packet, T.Limits.new()).message


## An answered request refreshes the retry deadline; identity and accounting fields must not move.
func _ignoring_timers(status: Dictionary) -> Dictionary:
	var copy: Dictionary = status.duplicate(true)
	copy.erase("now_us")
	copy.erase("last_send_us")
	return copy


func _token_at(index: int, value: int = 1) -> PackedByteArray:
	var bytes: PackedByteArray = PackedByteArray()
	bytes.resize(16)
	bytes[index] = value
	return bytes


func _packet(kind: int, token: Variant, changes: Dictionary = { }, connection: int = 20) -> PackedByteArray:
	var message: T.Message = _message(2, connection)
	message.kind = kind
	if token is PackedByteArray:
		message.token = token.duplicate()
	else:
		message.token = _id(token, 16)
	for field: String in changes:
		if field in ["min_compat_version", "features", "config_digest", "session_id", "sender_id", "max_packet_bytes"]:
			message.set(field, changes[field])
		elif field == "roster":
			var roster: Array[PackedByteArray] = []
			for identity: PackedByteArray in changes[field]:
				roster.append(identity)
			message.config.roster = roster
		else:
			message.config.set(field, changes[field])
	return Codec.encode(message, T.Limits.new()).bytes


func _roundtrips(context: RefCounted) -> void:
	var options: H.Options = H.Options.new()
	options.roundtrips = 3
	var endpoint: Endpoint = _endpoint(options)
	context.equal(endpoint.begin(5000, _id(1, 16)), H.Code.OK, "start")
	context.equal(endpoint.status().state, "synchronizing", "begin enters synchronization")
	context.equal(endpoint.status().remaining, 3, "begin arms every roundtrip")
	context.equal(endpoint.status().requests_sent, 1, "begin sends the first request")
	context.equal(endpoint.drain_outbox().size(), 1, "one initial request")
	context.equal(endpoint.drain_events().size(), 0, "no progress before the first echo")
	context.equal(endpoint.remote_packet_bytes(), 65536, "local packet limit before any reply")
	# One retry before any reply leaves two live echoes and separates the sent
	# request count from the completed roundtrip count in the progress event.
	context.equal(endpoint.poll(5201, _id(2, 16)), H.Code.OK, "retry after the interval")
	context.equal(endpoint.status().requests_sent, 2, "retry is another sent request")
	context.equal(endpoint.status().pending.size(), 2, "retry adds a second live echo")
	context.equal(endpoint.drain_outbox().size(), 1, "one retried request")
	var advertised: Array[int] = [9000, 4000, 70000]
	var reply_us: Array[int] = [6000, 7500, 9000]
	for token: int in range(1, 4):
		var reply: PackedByteArray = _packet(T.Kind.SYNC_REPLY, token, { "max_packet_bytes": advertised[token - 1] })
		context.equal(endpoint.receive(reply, _id(2), reply_us[token - 1], _id(token + 2, 16)), H.Code.OK, "valid echo")
		context.equal(endpoint.remote_packet_bytes(), [9000, 4000, 4000][token - 1], "smallest advertised packet limit kept")
		context.equal(endpoint.status().remaining, 3 - token, "single decrement")
		context.equal(endpoint.status().remote_connection, _id(20).hex_encode(), "first roundtrip binds")
		var packets: Array[PackedByteArray] = endpoint.drain_outbox()
		context.equal(packets.size(), 1 if token < 3 else 0, "request only when remaining")
		context.equal(endpoint.status().requests_sent, [3, 4, 4][token - 1], "one more request per accepted echo")
		var events: Array[Dictionary] = endpoint.drain_events()
		context.equal(events.size(), 1, "one event")
		if token < 3:
			var progress: Dictionary = { }
			for field: String in ["kind", "total", "count", "total_requests_sent", "elapsed_ms"]:
				progress[field] = events[0].get(field, null)
			context.equal(
				progress,
				{ "kind": "synchronizing", "total": 3, "count": token, "total_requests_sent": [2, 3][token - 1], "elapsed_ms": [1, 2][token - 1] },
				"progress payload",
			)
		else:
			context.equal(events[0], { "kind": "synchronized" }, "completion payload")
	context.equal(endpoint.status().state, "running", "running")
	# Token 4 is still a live request at zero remaining. A running reply must be
	# ignored before it can decrement the count or apply its configuration.
	var running: Dictionary = endpoint.status()
	context.equal(
		endpoint.receive(_packet(T.Kind.SYNC_REPLY, 4, { "fps": 30, "input_delay": 9, "max_packet_bytes": 100 }), _id(2), 10000, _id(9, 16)),
		H.Code.OK,
		"live echo after running",
	)
	var after_stale: Dictionary = endpoint.status()
	for field: String in [
		"state",
		"remaining",
		"requests_sent",
		"pending",
		"consumed",
		"remote_connection",
		"mismatch",
		"timeout_sent",
		"remote_packet_bytes",
		"remote_input_delay",
	]:
		context.equal(after_stale[field], running[field], "running stale %s unchanged" % field)
	context.equal(endpoint.drain_outbox().size(), 0, "stale echo sends nothing")
	context.equal(endpoint.drain_events().size(), 0, "stale echo emits nothing")
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REQUEST, 90, { "fps": 30 }), _id(2), 10001), H.Code.OK, "running answers foreign config")
	context.equal(endpoint.drain_outbox().size(), 1, "running reply")
	context.equal(endpoint.drain_events().size(), 0, "no running config poison")
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REQUEST, 91, { "max_packet_bytes": 100 }), _id(2), 10002), H.Code.OK, "running answers a request")
	endpoint.drain_outbox()
	context.equal(endpoint.remote_packet_bytes(), 4000, "a remote request does not change the packet limit")
	context.state(0, JSON.stringify(endpoint.drain_transitions()).to_utf8_buffer())


func _echoes(context: RefCounted) -> void:
	var endpoint: Endpoint = _endpoint()
	context.equal(endpoint.begin(0, _id(1, 16)), H.Code.OK, "start")
	endpoint.drain_outbox()
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REPLY, 99, { "fps": 30 }, 21), _id(2), 1), H.Code.OK, "unknown before config")
	context.equal(endpoint.status().mismatch, { }, "unknown cannot poison")
	context.equal(endpoint.status().pending.size(), 1, "unknown leaves the live echo")
	context.equal(endpoint.status().requests_sent, 1, "unknown sends nothing")
	context.equal(endpoint.status().remote_connection, "", "unknown cannot bind a connection")
	context.equal(endpoint.status().remote_packet_bytes, 65536, "unknown cannot bind a packet limit")
	context.equal(endpoint.status().remote_input_delay, -1, "unknown cannot bind a delay")
	context.equal(endpoint.status().consumed, { }, "unknown cannot consume a token")
	context.equal(endpoint.drain_outbox().size(), 0, "unknown queue")
	context.equal(endpoint.drain_events().size(), 0, "unknown event")
	context.equal(endpoint.poll(201, _id(1, 16)), H.Code.OK, "live collision emits")
	context.equal(endpoint.status().pending.size(), 1, "collision one outstanding")
	context.equal(endpoint.status().requests_sent, 2, "collision counted send")
	var sent: int = endpoint.drain_outbox().size()
	context.equal(sent, 1, "collision one request")
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REPLY, 1), _id(2), 202, _id(2, 16)), H.Code.OK, "one collision echo")
	context.equal(endpoint.status().remaining, 4, "one success")
	context.equal(endpoint.status().requests_sent, 3, "accepted echo sends the next request")
	context.equal(endpoint.drain_outbox().size(), 1, "accepted echo queue")
	context.equal(endpoint.drain_events().size(), 1, "accepted echo event")
	var live_echo: String = _id(2, 16).hex_encode()
	context.equal(endpoint.status().pending.has(live_echo), true, "accepted echo queues the next identity")
	var pending_before: Dictionary = endpoint.status().pending.duplicate(true)
	var consumed_before: Dictionary = endpoint.status().consumed.duplicate(true)
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REPLY, 1, { "fps": 30 }), _id(2), 203), H.Code.OK, "duplicate before config")
	context.equal(endpoint.status().remaining, 4, "duplicate no decrement")
	context.equal(endpoint.status().mismatch, { }, "duplicate no poison")
	context.equal(endpoint.status().requests_sent, 3, "duplicate sends nothing")
	context.equal(endpoint.status().pending, pending_before, "duplicate keeps the live echo")
	context.equal(endpoint.status().consumed, consumed_before, "duplicate consumes nothing new")
	context.equal(endpoint.drain_outbox().size(), 0, "duplicate queue")
	context.equal(endpoint.drain_events().size(), 0, "duplicate event")
	var before: Dictionary = endpoint.status()
	context.equal(endpoint.poll(403, _id(1, 16)), H.Code.TOKEN_REUSED, "consumed fence")
	context.equal(endpoint.status(), before, "fence atomic")
	context.state(0, JSON.stringify(endpoint.drain_transitions()).to_utf8_buffer())


func _matching_changes(local: T.Message) -> Dictionary:
	return { "features": local.features, "config_digest": local.config_digest, "fps": local.config.fps, "max_prediction": local.config.max_prediction }


func _assert_request_accounting(context: RefCounted, current: Dictionary, expected: Dictionary, label: String) -> void:
	for field: String in ["state", "remaining", "requests_sent", "pending", "consumed", "remote_connection", "remote_packet_bytes", "remote_input_delay", "timeout_sent"]:
		context.equal(current[field], expected[field], "%s %s unchanged" % [label, field])


func _requests(context: RefCounted) -> void:
	# Pinned handle_message filters a request by header identity and protocol
	# state before on_sync_request answers with the local configuration. The
	# request token never enters the outgoing echo set, and observation stops
	# after the first mismatch without suppressing later answers.
	var options: H.Options = H.Options.new()
	options.roundtrips = 2
	options.retry_interval_us = 200
	options.max_packet_bytes = 9000
	options.timeout_us = 500
	var local: T.Message = _message()
	local.features = T.FEATURE_HISTORY_DROP
	local.config_digest = _id(4)
	local.config.fps = 45
	local.config.max_prediction = 3
	var endpoint: Endpoint = Endpoint.new()
	context.equal(endpoint.configure(local, _id(2), options), H.Code.OK, "distinctive local configuration")
	var initial: Dictionary = endpoint.status()
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REQUEST, 90, _matching_changes(local)), _id(2), 1), H.Code.WRONG_STATE, "initializing request refused")
	context.equal(endpoint.status(), initial, "initializing refusal atomic")
	context.equal(endpoint.drain_outbox().size(), 0, "initializing refusal answers nothing")
	context.equal(endpoint.drain_events().size(), 0, "initializing refusal emits nothing")
	context.equal(endpoint.drain_transitions().size(), 0, "initializing refusal traces nothing")
	context.equal(endpoint.begin(0, _id(1, 16)), H.Code.OK, "start request admission")
	endpoint.drain_outbox()
	endpoint.drain_transitions()
	var before: Dictionary = endpoint.status()
	var refused: Array[Dictionary] = [
		{ "packet": _packet(T.Kind.SYNC_REQUEST, 90, { "session_id": _id(8, 16) }), "code": H.Code.WRONG_SOURCE, "label": "request session source" },
		{ "packet": _packet(T.Kind.SYNC_REQUEST, 90, { "sender_id": _id(3) }), "code": H.Code.WRONG_SOURCE, "label": "request header source" },
		{ "packet": _packet(T.Kind.SYNC_REQUEST, 90, { }, 0), "code": H.Code.WRONG_CONNECTION, "label": "request zero era" },
		{ "packet": _packet(T.Kind.KEEP_ALIVE, 90), "code": H.Code.UNSUPPORTED_KIND, "label": "request kind scope" },
	]
	for specimen: Dictionary in refused:
		context.equal(endpoint.receive(specimen.packet, _id(2), 100), specimen.code, specimen.label)
		context.equal(endpoint.status(), before, specimen.label + " atomic")
	context.equal(endpoint.receive(PackedByteArray([1]), _id(2), 100), H.Code.INVALID_PACKET, "malformed request")
	context.equal(endpoint.status(), before, "malformed request atomic")
	context.equal(endpoint.drain_outbox().size(), 0, "refused requests answer nothing")
	context.equal(endpoint.drain_events().size(), 0, "refused requests emit nothing")
	context.equal(endpoint.drain_transitions().size(), 0, "refused requests trace nothing")
	# Pinned keeps the bound connection id as a synchronization wildcard: any
	# nonzero peer connection is admitted until an accepted reply binds it.
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REQUEST, 89, _matching_changes(local), 21), _id(2), 100), H.Code.OK, "unbound request wildcard connection admitted")
	context.equal(_ignoring_timers(endpoint.status()), _ignoring_timers(before), "wildcard request changes no accounting")
	var wildcard: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(wildcard.size(), 1, "wildcard request answered once")
	context.equal(_decoded(wildcard[0]).token, _id(89, 16), "wildcard reply echoes the token")
	context.equal(endpoint.drain_transitions()[0].disposition, "observed", "wildcard request observes")
	var changes: Dictionary = _matching_changes(local)
	changes["max_packet_bytes"] = 4000
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REQUEST, 90, changes), _id(2), 101), H.Code.OK, "compatible request admitted")
	context.equal(endpoint.status().remote_connection, "", "request never binds a connection")
	context.equal(endpoint.status().remote_packet_bytes, 9000, "request never binds a packet limit")
	context.equal(endpoint.status().remote_input_delay, -1, "request never binds a delay")
	context.equal(endpoint.status().remaining, 2, "request does not advance roundtrips")
	context.equal(endpoint.status().pending.size(), 1, "request leaves our live echo")
	var packets: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "compatible request answered once")
	var reply: T.Message = _decoded(packets[0])
	context.equal(reply.kind, T.Kind.SYNC_REPLY, "request answered with a reply")
	context.equal(reply.token, _id(90, 16), "reply echoes the request token")
	context.equal(reply.session_id, local.session_id, "reply carries the local session")
	context.equal(reply.sender_id, local.sender_id, "reply carries the local sender")
	context.equal(reply.connection_id, local.connection_id, "reply carries the local connection")
	context.equal(reply.min_compat_version, local.min_compat_version, "reply carries the local compatibility version")
	context.equal(reply.features, local.features, "reply carries the local features")
	context.equal(reply.config.fps, local.config.fps, "reply carries the local config")
	context.equal(reply.config.max_prediction, local.config.max_prediction, "reply carries the local prediction window")
	context.equal(reply.config.roster, local.config.roster, "reply carries the local roster")
	context.equal(reply.config_digest, local.config_digest, "reply carries the local digest")
	context.equal(reply.max_packet_bytes, options.max_packet_bytes, "reply advertises the local packet extension")
	var trace: Dictionary = endpoint.drain_transitions()[0]
	context.equal(trace.action, "handle_request", "observed request action")
	context.equal(trace.token, _id(90, 16).hex_encode(), "observed request token")
	context.equal(trace.disposition, "observed", "synchronizing request observes")
	context.equal(endpoint.drain_events().size(), 0, "compatible request emits nothing")
	# Pinned answers every admitted request, even when the same token arrives again.
	var after_request: Dictionary = endpoint.status()
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REQUEST, 90, changes), _id(2), 101), H.Code.OK, "duplicate request admitted")
	context.equal(endpoint.status(), after_request, "duplicate request keeps exact state")
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "duplicate request answered once")
	context.equal(_decoded(packets[0]).token, _id(90, 16), "duplicate reply echoes the request token")
	context.equal(endpoint.drain_events().size(), 0, "duplicate request emits nothing")
	context.equal(endpoint.drain_transitions()[0].disposition, "observed", "duplicate request observes")
	# A peer request token that collides with a live outgoing echo stays an
	# answered request; it must not consume, replace or bind that echo.
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REQUEST, 1, _matching_changes(local)), _id(2), 102), H.Code.OK, "request collides with the live echo")
	context.equal(_ignoring_timers(endpoint.status()), _ignoring_timers(before), "request collision changes no accounting")
	context.equal(endpoint.status().requests_sent, 1, "request collision sends nothing")
	context.equal(endpoint.status().pending.has(_id(1, 16).hex_encode()), true, "request collision keeps the live echo")
	context.equal(endpoint.status().consumed, { }, "request collision consumes nothing")
	context.equal(_decoded(endpoint.drain_outbox()[0]).token, _id(1, 16), "collision request still answered")
	context.equal(endpoint.drain_transitions()[0].disposition, "observed", "collision request observes")
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REPLY, 1, _matching_changes(local)), _id(2), 103, _id(3, 16)), H.Code.OK, "live echo accepted after the collision")
	context.equal(endpoint.status().remaining, 1, "request collision does not skip the reply decrement")
	context.equal(endpoint.status().pending.has(_id(3, 16).hex_encode()), true, "accepted reply sends the follow-up")
	context.equal(endpoint.status().consumed.has(_id(1, 16).hex_encode()), true, "reply token consumed")
	context.equal(endpoint.drain_outbox().size(), 1, "one follow-up request")
	context.equal(endpoint.drain_events().size(), 1, "one progress event")
	endpoint.drain_transitions()
	var before_failure: Dictionary = endpoint.status()
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REQUEST, 91, { "fps": 30 }), _id(2), 104), H.Code.OK, "incompatible request admitted")
	context.equal(endpoint.status().mismatch.get("field", "missing"), "fps", "incompatible request reports the first mismatch")
	var events: Array[Dictionary] = endpoint.drain_events()
	context.equal(events.size(), 1, "incompatible request emits one event")
	context.equal(events[0].get("kind", "missing"), "incompatible", "incompatible request event kind")
	context.equal(events[0].get("reason", { }).get("field", "missing"), "fps", "incompatible request event field")
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "incompatible request answered once")
	reply = _decoded(packets[0])
	context.equal(reply.token, _id(91, 16), "failure reply echoes the request token")
	context.equal(reply.sender_id, local.sender_id, "failure reply carries the local sender")
	context.equal(reply.connection_id, local.connection_id, "failure reply carries the local connection")
	context.equal(reply.min_compat_version, local.min_compat_version, "failure reply carries the local compatibility version")
	context.equal(reply.features, local.features, "failure reply carries the local features")
	context.equal(reply.config.fps, local.config.fps, "failure reply advertises the local config")
	context.equal(reply.config.max_prediction, local.config.max_prediction, "failure reply advertises the local prediction window")
	context.equal(reply.config.roster, local.config.roster, "failure reply carries the local roster")
	context.equal(reply.config_digest, local.config_digest, "failure reply carries the local digest")
	context.equal(reply.max_packet_bytes, options.max_packet_bytes, "failure reply advertises the local packet extension")
	context.equal(endpoint.drain_transitions()[0].disposition, "incompatible", "incompatible request disposition")
	_assert_request_accounting(context, endpoint.status(), before_failure, "incompatible request")
	# Pinned on_sync_request answers every request, including after the local
	# handshake has already failed, so the requester can diagnose its own side.
	changes = _matching_changes(local)
	changes["queue_capacity"] = 256
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REQUEST, 92, changes), _id(2), 105), H.Code.OK, "request after failure admitted")
	context.equal(endpoint.status().mismatch.get("field", "missing"), "fps", "first mismatch stays sticky")
	context.equal(endpoint.drain_events().size(), 0, "failure is not republished")
	_assert_request_accounting(context, endpoint.status(), before_failure, "post-failure request")
	packets = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "post-failure request answered once")
	reply = _decoded(packets[0])
	context.equal(reply.token, _id(92, 16), "post-failure reply echoes the token")
	context.equal(reply.features, local.features, "post-failure reply carries the local features")
	context.equal(reply.config.fps, local.config.fps, "post-failure reply advertises the local config")
	context.equal(reply.config.max_prediction, local.config.max_prediction, "post-failure reply advertises the local prediction window")
	context.equal(reply.config.queue_capacity, local.config.queue_capacity, "post-failure reply advertises the local queue capacity")
	context.equal(reply.config_digest, local.config_digest, "post-failure reply carries the local digest")
	context.equal(endpoint.drain_transitions()[0].disposition, "already_incompatible", "already-incompatible request disposition")
	var failed: Dictionary = endpoint.status()
	context.equal(endpoint.poll(1000, _id(4, 16)), H.Code.OK, "failed handshake polls")
	context.equal(endpoint.drain_outbox().size(), 0, "failed handshake does not retry")
	context.equal(endpoint.drain_events().size(), 0, "failed handshake does not time out")
	context.equal(_ignoring_timers(endpoint.status()), _ignoring_timers(failed), "failed handshake state unchanged")
	context.equal(endpoint.drain_transitions().size(), 0, "failed poll traces nothing")
	# A running endpoint answers requests without observing them: a foreign
	# configuration in a request cannot poison a completed handshake.
	var running: Endpoint = _endpoint(options)
	context.equal(running.begin(0, _id(1, 16)), H.Code.OK, "start running admission")
	running.drain_outbox()
	context.equal(running.receive(_packet(T.Kind.SYNC_REPLY, 1), _id(2), 1, _id(2, 16)), H.Code.OK, "first roundtrip")
	running.drain_outbox()
	context.equal(running.receive(_packet(T.Kind.SYNC_REPLY, 2), _id(2), 2), H.Code.OK, "second roundtrip")
	running.drain_outbox()
	running.drain_events()
	running.drain_transitions()
	var live: Dictionary = running.status()
	context.equal(live.state, "running", "handshake completed")
	context.equal(running.receive(_packet(T.Kind.SYNC_REQUEST, 93), _id(2), 3), H.Code.OK, "running request admitted")
	context.equal(_ignoring_timers(running.status()), _ignoring_timers(live), "running request changes no accounting")
	context.equal(running.status().last_send_us, 3, "running answer refreshes the retry deadline")
	context.equal(running.drain_events().size(), 0, "running request emits nothing")
	packets = running.drain_outbox()
	context.equal(packets.size(), 1, "running request answered once")
	reply = _decoded(packets[0])
	context.equal(reply.token, _id(93, 16), "running reply echoes the request token")
	context.equal(reply.config.fps, 60, "running reply advertises the local config")
	context.equal(running.drain_transitions()[0].disposition, "answered_only", "running request disposition")
	context.equal(running.receive(_packet(T.Kind.SYNC_REQUEST, 94, { "fps": 30, "queue_capacity": 256 }), _id(2), 4), H.Code.OK, "foreign running request admitted")
	context.equal(_ignoring_timers(running.status()), _ignoring_timers(live), "foreign running request changes no accounting")
	context.equal(running.status().last_send_us, 4, "foreign running answer refreshes the retry deadline")
	context.equal(running.drain_events().size(), 0, "foreign running request emits nothing")
	packets = running.drain_outbox()
	context.equal(packets.size(), 1, "foreign running request answered once")
	context.equal(_decoded(packets[0]).config.fps, 60, "foreign running reply advertises the local config")
	context.equal(running.drain_transitions()[0].disposition, "answered_only", "foreign running request disposition")
	var bound: Dictionary = running.status()
	context.equal(running.receive(_packet(T.Kind.SYNC_REQUEST, 95, { }, 21), _id(2), 5), H.Code.WRONG_CONNECTION, "bound-era wrong connection")
	context.equal(running.status(), bound, "bound-era refusal atomic")
	context.equal(running.drain_outbox().size(), 0, "bound-era refusal answers nothing")
	context.equal(running.receive(_packet(T.Kind.SYNC_REQUEST, 2), _id(2), 6), H.Code.OK, "consumed reply token reused by a request")
	context.equal(running.status().consumed.has(_id(2, 16).hex_encode()), true, "request reuse keeps the consumed reply token")
	context.equal(running.drain_outbox().size(), 1, "consumed-token request answered")
	var final_transitions: Array[Dictionary] = running.drain_transitions()
	context.equal(final_transitions.size(), 1, "final request transition count")
	context.equal(final_transitions[0].disposition, "answered_only", "consumed-token request disposition")
	context.state(0, JSON.stringify(final_transitions).to_utf8_buffer())


# Value: protects=handshake wire layout and pinned v6 refusal; fails_when=offsets drift or foreign packets mutate state; why_new=only retired specimens existed; seam=none
func _wire_layout(context: RefCounted) -> void:
	# Pinned Fortress protocol-v6 handshake fixtures from src/network/wire_golden_v6.rs.
	var options: H.Options = H.Options.new()
	options.roundtrips = 1
	options.retry_interval_us = 200
	options.max_packet_bytes = 9000
	var local: T.Message = _message()
	local.features = T.FEATURE_HISTORY_DROP
	local.config_digest = PackedByteArray([8, 7, 6, 5, 4, 3, 2, 1])
	local.config.fps = 45
	local.config.max_prediction = 3
	local.config.input_delay = 2
	local.config.desync_interval = 70
	local.config.input_format = 4
	local.config.snapshot_format = 5
	local.config.checksum_algorithm = 6
	local.config.queue_capacity = 256
	local.config.neutral_input = PackedByteArray([0x5A])
	var endpoint: Endpoint = Endpoint.new()
	context.equal(endpoint.configure(local, _id(2), options), H.Code.OK, "configure layout fixture")
	var token: PackedByteArray = PackedByteArray([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15])
	local.token = token
	local.max_packet_bytes = options.max_packet_bytes
	var limits: T.Limits = T.Limits.new()
	limits.max_packet_bytes = options.max_packet_bytes
	var encoded: T.Result = Codec.encode(local, limits)
	context.equal(encoded.code, T.Code.OK, "direct request encode")
	var packet: PackedByteArray = encoded.bytes
	context.equal(endpoint.begin(0, token), H.Code.OK, "begin layout fixture")
	context.equal(endpoint.drain_outbox()[0], packet, "endpoint request matches direct layout")
	endpoint.drain_transitions()
	context.equal(packet.slice(0, 4), PackedByteArray([70, 82, 71, 80]), "header magic")
	context.equal(packet.decode_u16(4), 3, "layout version")
	context.equal(packet[6], T.Kind.SYNC_REQUEST, "request kind byte")
	context.equal(packet[7], 0, "reserved flags")
	context.equal(packet.slice(8, 24), local.session_id, "session identity bytes")
	context.equal(packet.slice(24, 32), local.sender_id, "sender identity bytes")
	context.equal(packet.slice(32, 40), local.connection_id, "connection identity bytes")
	context.equal(packet.size(), 127, "exact request size")
	context.equal(packet.decode_u32(40), 83, "payload length excludes the header")
	context.equal(packet.slice(44, 60), token, "token all sixteen bytes")
	context.equal(packet[60], 1, "compatibility version byte")
	context.equal(packet.decode_u32(61), T.FEATURE_HISTORY_DROP, "features field offset")
	context.equal(packet[65], 2, "player count offset")
	context.equal(packet.decode_u32(66), 1, "input width offset")
	context.equal(packet.decode_u32(70), 45, "fps offset")
	context.equal(packet.decode_u16(74), 3, "prediction offset")
	context.equal(packet.decode_u16(76), 2, "delay offset")
	context.equal(packet.decode_u32(78), 70, "checksum interval offset")
	context.equal(packet.decode_u32(82), 4, "input format offset")
	context.equal(packet.decode_u32(86), 5, "snapshot format offset")
	context.equal(packet.decode_u32(90), 6, "checksum algorithm offset")
	context.equal(packet.decode_u32(94), 256, "queue capacity offset")
	context.equal(packet[98], 0x5A, "neutral input offset")
	context.equal(packet.slice(99, 107), _id(1), "first roster identity")
	context.equal(packet.slice(107, 115), _id(2), "second roster identity")
	context.equal(packet.slice(115, 123), local.config_digest, "config digest offset")
	context.equal(packet.decode_u32(123), 9000, "packet limit extension offset")
	var decoded: T.Message = _decoded(packet)
	context.equal(decoded.kind, T.Kind.SYNC_REQUEST, "decoded kind")
	context.equal(decoded.session_id, local.session_id, "decoded session")
	context.equal(decoded.sender_id, local.sender_id, "decoded sender")
	context.equal(decoded.connection_id, local.connection_id, "decoded connection")
	context.equal(decoded.min_compat_version, local.min_compat_version, "decoded compatibility")
	context.equal(decoded.features, local.features, "decoded features")
	context.equal(decoded.config_digest, local.config_digest, "decoded digest")
	context.equal(decoded.token, token, "decoded full token")
	context.equal(decoded.config.player_count, local.config.player_count, "decoded players")
	context.equal(decoded.config.input_width, local.config.input_width, "decoded width")
	context.equal(decoded.config.fps, local.config.fps, "decoded fps")
	context.equal(decoded.config.max_prediction, local.config.max_prediction, "decoded prediction")
	context.equal(decoded.config.input_delay, local.config.input_delay, "decoded delay")
	context.equal(decoded.config.desync_interval, local.config.desync_interval, "decoded checksum interval")
	context.equal(decoded.config.input_format, local.config.input_format, "decoded input format")
	context.equal(decoded.config.snapshot_format, local.config.snapshot_format, "decoded snapshot format")
	context.equal(decoded.config.checksum_algorithm, local.config.checksum_algorithm, "decoded checksum algorithm")
	context.equal(decoded.config.queue_capacity, local.config.queue_capacity, "decoded queue capacity")
	context.equal(decoded.config.neutral_input, local.config.neutral_input, "decoded neutral input")
	context.equal(decoded.config.roster, local.config.roster, "decoded roster")
	context.equal(decoded.max_packet_bytes, local.max_packet_bytes, "decoded packet limit")
	var mismatch_changes: Dictionary = _matching_changes(local)
	mismatch_changes["fps"] = 30
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REQUEST, 90, mismatch_changes), _id(2), 1), H.Code.OK, "queue prepopulating mismatch request")
	var before: Dictionary = endpoint.status()
	for specimen: String in PINNED_V6_WIRE_PACKETS:
		var archived: PackedByteArray = PINNED_V6_WIRE_PACKETS[specimen].hex_decode()
		context.equal(endpoint.receive(archived, _id(2), 2), H.Code.INVALID_PACKET, specimen + " layout refused")
		context.equal(endpoint.status(), before, specimen + " leaves state unchanged")
	var queued_packets: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(queued_packets.size(), 1, "foreign v6 layout preserves queued reply")
	var queued_reply: T.Message = _decoded(queued_packets[0])
	context.equal(queued_reply.kind, T.Kind.SYNC_REPLY, "preserved reply kind")
	context.equal(queued_reply.token, _id(90, 16), "preserved reply token")
	var queued_events: Array[Dictionary] = endpoint.drain_events()
	context.equal(queued_events.size(), 1, "foreign v6 layout preserves queued event")
	context.equal(queued_events[0].get("kind", "missing"), "incompatible", "preserved event kind")
	context.equal(queued_events[0].get("reason", { }).get("field", "missing"), "fps", "preserved event reason")
	var queued_transitions: Array[Dictionary] = endpoint.drain_transitions()
	context.equal(queued_transitions.size(), 1, "foreign v6 layout preserves queued transition")
	context.equal(queued_transitions[0].get("action", "missing"), "handle_request", "preserved transition action")
	context.equal(queued_transitions[0].get("disposition", "missing"), "incompatible", "preserved transition disposition")
	var pair: Endpoint = _endpoint(options)
	context.equal(pair.begin(0, _id(1, 16)), H.Code.OK, "start request and reply layout pair")
	var request: PackedByteArray = pair.drain_outbox()[0]
	context.equal(pair.receive(_packet(T.Kind.SYNC_REQUEST, 1), _id(2), 1), H.Code.OK, "peer request admitted")
	var expected: PackedByteArray = request.duplicate()
	expected[6] = T.Kind.SYNC_REPLY
	context.equal(pair.drain_outbox()[0], expected, "reply changes only kind byte")


# Value: protects=opaque sixteen-byte token identity and bounds; fails_when=tokens truncate or skip reuse fences; why_new=existing cases use single-byte tokens only; seam=none
func _tokens(context: RefCounted) -> void:
	var options: H.Options = H.Options.new()
	options.roundtrips = 2
	options.retry_interval_us = 200
	var zero: PackedByteArray = PackedByteArray()
	zero.resize(16)
	var low_only: PackedByteArray = _token_at(0)
	var high_tail: PackedByteArray = low_only.duplicate()
	high_tail[15] = 1
	var short_token: PackedByteArray = zero.slice(0, 15)
	var long_token: PackedByteArray = zero.duplicate()
	long_token.append(1)
	context.equal(low_only.slice(0, 4), high_tail.slice(0, 4), "shared low thirty-two bits")
	var first: Endpoint = _endpoint(options)
	context.equal(first.begin(0, zero), H.Code.OK, "all-zero token accepted")
	var started: PackedByteArray = first.drain_outbox()[0]
	context.equal(started.slice(44, 60), zero, "zero token occupies all sixteen bytes")
	context.equal(first.status().pending.has(zero.hex_encode()), true, "zero token keeps its full hex key")
	context.equal(first.receive(_packet(T.Kind.SYNC_REPLY, zero), _id(2), 1, low_only), H.Code.OK, "zero token echo accepted")
	context.equal(first.status().remaining, 1, "zero token echo decrements once")
	context.equal(first.status().consumed.has(zero.hex_encode()), true, "zero token enters consumed history")
	context.equal(first.status().pending.has(low_only.hex_encode()), true, "follow-up uses the supplied token")
	var before: Dictionary = first.status()
	context.equal(first.poll(202, zero), H.Code.TOKEN_REUSED, "consumed zero token cannot be reused")
	context.equal(first.status(), before, "token reuse refusal atomic")
	var preserved_outbox: Array[PackedByteArray] = first.drain_outbox()
	context.equal(preserved_outbox.size(), 1, "token reuse refusal preserves queued request")
	context.equal(preserved_outbox[0].slice(44, 60), low_only, "follow-up preserves token bytes")
	var preserved_events: Array[Dictionary] = first.drain_events()
	context.equal(preserved_events.size(), 1, "token reuse refusal preserves queued event")
	context.equal(preserved_events[0].get("kind", "missing"), "synchronizing", "preserved progress event")
	var preserved_transitions: Array[Dictionary] = first.drain_transitions()
	context.equal(preserved_transitions.size(), 4, "token reuse refusal preserves queued transitions")
	context.equal(preserved_transitions[2].get("action", "missing"), "handle_reply", "preserved reply transition")
	context.equal(preserved_transitions[3].get("action", "missing"), "send_request", "preserved retry transition")
	var second: Endpoint = _endpoint(options)
	context.equal(second.begin(0, low_only), H.Code.OK, "start prefix collision control")
	var initial_request: PackedByteArray = second.drain_outbox()[0]
	context.equal(initial_request.slice(44, 60), low_only, "initial token exact bytes")
	context.equal(second.poll(201, high_tail), H.Code.OK, "high tail token is a distinct identity")
	context.equal(second.status().pending.size(), 2, "distinct tokens both stay live")
	context.equal(second.status().requests_sent, 2, "retry counted once")
	var retried: PackedByteArray = second.drain_outbox()[0]
	context.equal(retried.slice(44, 60), high_tail, "later token bytes survive the retry")
	context.equal(second.receive(_packet(T.Kind.SYNC_REPLY, low_only), _id(2), 202, zero), H.Code.OK, "low prefix echo accepted")
	context.equal(second.status().remaining, 1, "low echo decrements once")
	context.equal(second.status().pending.has(high_tail.hex_encode()), true, "high tail stays live after low echo")
	var zero_request: PackedByteArray = second.drain_outbox()[0]
	context.equal(zero_request.slice(44, 60), zero, "zero token becomes the next live request")
	context.equal(second.receive(_packet(T.Kind.SYNC_REPLY, high_tail), _id(2), 203), H.Code.OK, "high tail echo completes")
	context.equal(second.status().state, "running", "both distinct tokens complete")
	context.equal(second.status().consumed.has(low_only.hex_encode()), true, "low token consumed")
	context.equal(second.status().consumed.has(high_tail.hex_encode()), true, "high token consumed")
	var high_bits: PackedByteArray = PackedByteArray([0xFF, 0x80, 1, 0xFE, 0x7F, 0x80, 0, 0, 0, 0, 0, 0, 0, 0x80, 0xFF, 0x80])
	var one_round: H.Options = H.Options.new()
	one_round.roundtrips = 1
	one_round.retry_interval_us = 200
	var wide: Endpoint = _endpoint(one_round)
	context.equal(wide.begin(0, high_bits), H.Code.OK, "high-bit token accepted")
	var wide_request: PackedByteArray = wide.drain_outbox()[0]
	context.equal(wide_request.slice(44, 60), high_bits, "high-bit token bytes exact")
	context.equal(wide.status().pending.has(high_bits.hex_encode()), true, "high-bit token live key exact")
	context.equal(wide.receive(_packet(T.Kind.SYNC_REPLY, high_bits), _id(2), 1), H.Code.OK, "high-bit echo accepted")
	context.equal(wide.status().state, "running", "high-bit token completes")
	context.equal(wide.status().consumed.has(high_bits.hex_encode()), true, "high-bit token consumed key exact")
	context.equal(wide.receive(_packet(T.Kind.SYNC_REQUEST, high_bits), _id(2), 2), H.Code.OK, "running high-bit request admitted")
	context.equal(_decoded(wide.drain_outbox()[0]).token, high_bits, "reply echoes high-bit token")
	var capped_options: H.Options = H.Options.new()
	capped_options.roundtrips = 2
	capped_options.retry_interval_us = 200
	capped_options.max_pending_tokens = 1
	var capped: Endpoint = _endpoint(capped_options)
	context.equal(capped.begin(0, low_only), H.Code.OK, "start capped collision control")
	capped.drain_outbox()
	capped.drain_transitions()
	context.equal(capped.poll(201, low_only), H.Code.OK, "collision accepted at live cap")
	context.equal(capped.status().pending.size(), 1, "collision keeps one live slot")
	context.equal(capped.status().requests_sent, 2, "collision retry is counted")
	context.equal(capped.drain_outbox().size(), 1, "collision retry queues one request")
	var collision_transitions: Array[Dictionary] = capped.drain_transitions()
	context.equal(collision_transitions.size(), 1, "collision emits one transition")
	context.equal(collision_transitions[0].get("action", "missing"), "send_request", "collision action")
	context.equal(collision_transitions[0].get("disposition", "missing"), "collision", "collision disposition recorded")
	var three_options: H.Options = H.Options.new()
	three_options.roundtrips = 3
	three_options.retry_interval_us = 200
	var callback: Endpoint = _endpoint(three_options)
	context.equal(callback.begin(0, zero), H.Code.OK, "start callback token control")
	callback.drain_outbox()
	callback.drain_transitions()
	context.equal(callback.receive(_packet(T.Kind.SYNC_REPLY, zero), _id(2), 1, low_only), H.Code.OK, "first callback reply accepted")
	before = callback.status()
	for bad: Variant in [null, short_token, long_token, PackedByteArray(), 3]:
		context.equal(callback.receive(_packet(T.Kind.SYNC_REPLY, low_only), _id(2), 2, bad), H.Code.INVALID_ARGUMENT, "invalid receive token refused")
		context.equal(callback.status(), before, "invalid receive token atomic")
	context.equal(callback.receive(_packet(T.Kind.SYNC_REPLY, low_only), _id(2), 2, zero), H.Code.TOKEN_REUSED, "receive consumed token refused")
	context.equal(callback.status(), before, "receive consumed token atomic")
	var callback_outbox: Array[PackedByteArray] = callback.drain_outbox()
	context.equal(callback_outbox.size(), 1, "receive refusal preserves queued request")
	context.equal(_decoded(callback_outbox[0]).token, low_only, "preserved callback request token")
	var callback_events: Array[Dictionary] = callback.drain_events()
	context.equal(callback_events.size(), 1, "receive refusal preserves queued event")
	context.equal(callback_events[0].get("kind", "missing"), "synchronizing", "preserved callback event kind")
	var callback_transitions: Array[Dictionary] = callback.drain_transitions()
	context.equal(callback_transitions.size(), 2, "receive refusal preserves queued transitions")
	context.equal(callback_transitions[0].get("action", "missing"), "handle_reply", "preserved handle_reply transition")
	context.equal(callback_transitions[1].get("action", "missing"), "send_request", "preserved send_request transition")
	context.equal(callback.receive(_packet(T.Kind.SYNC_REPLY, low_only), _id(2), 2, high_bits), H.Code.OK, "next callback token accepted")
	context.equal(callback.status().remaining, 1, "callback reply decrements once")
	callback.drain_outbox()
	callback.drain_events()
	callback.drain_transitions()
	context.equal(callback.receive(_packet(T.Kind.SYNC_REPLY, high_bits), _id(2), 3), H.Code.OK, "final callback reply accepted")
	context.equal(callback.status().state, "running", "callback control completes")
	var invalid: Endpoint = _endpoint(options)
	var initial: Dictionary = invalid.status()
	for bad: Variant in [short_token, long_token, "token", 7, null]:
		context.equal(invalid.begin(0, bad), H.Code.INVALID_ARGUMENT, "invalid begin token refused")
		context.equal(invalid.status(), initial, "invalid begin token atomic")
	context.equal(invalid.begin(0, low_only), H.Code.OK, "start invalid retry token control")
	invalid.drain_outbox()
	before = invalid.status()
	for bad: Variant in [short_token, long_token, PackedByteArray(), 2]:
		context.equal(invalid.poll(201, bad), H.Code.INVALID_ARGUMENT, "invalid retry token refused")
		context.equal(invalid.status(), before, "invalid retry token atomic")
	context.state(0, JSON.stringify(second.status()).to_utf8_buffer())


func _roster_id(slot: int) -> PackedByteArray:
	return PackedByteArray([0xa0 + slot, 0xb1, 0xc2, 0xd3, 0xe4, 0xf5, 0x06, 0x17])


func _agreement_remote(message: T.Message, fields: Array[String], start: int) -> void:
	for index: int in range(start, fields.size()):
		match fields[index]:
			"min_compat_version":
				message.min_compat_version = 2
			"player_count":
				message.config.player_count = 3
				message.config.roster = [_roster_id(0), _roster_id(1), _roster_id(2)]
			"input_width":
				message.config.input_width = 3
				message.config.neutral_input = PackedByteArray([0x11, 0x22, 0x33])
			"fps":
				message.config.fps = 30
			"max_prediction":
				message.config.max_prediction = 4
			"desync_interval":
				message.config.desync_interval = 0
			"features":
				message.features = 1
			"input_format":
				message.config.input_format = 2
			"snapshot_format":
				message.config.snapshot_format = 2
			"checksum_algorithm":
				message.config.checksum_algorithm = 2
			"queue_capacity":
				message.config.queue_capacity = 256
			"neutral_input":
				var neutral: PackedByteArray = PackedByteArray([0x11, 0x22, 0x33])
				neutral.resize(message.config.input_width)
				message.config.neutral_input = neutral
			"roster":
				var roster: Array[PackedByteArray] = []
				if message.config.player_count == 2:
					roster = [_roster_id(1), _roster_id(0)]
				else:
					for slot: int in range(message.config.player_count):
						roster.append(_roster_id(slot))
				message.config.roster = roster
			"config_digest":
				message.config_digest = "0123456789abcdef".hex_decode()


func _mismatch(context: RefCounted) -> void:
	var fields: Array[String] = [
		"min_compat_version",
		"player_count",
		"input_width",
		"fps",
		"max_prediction",
		"desync_interval",
		"features",
		"input_format",
		"snapshot_format",
		"checksum_algorithm",
		"queue_capacity",
		"neutral_input",
		"roster",
		"config_digest",
	]
	var local: T.Message = _message()
	var local_sender: PackedByteArray = _roster_id(0)
	var remote_sender: PackedByteArray = _roster_id(1)
	local.sender_id = local_sender
	local.config.input_width = 2
	local.config.fps = 45
	local.config.max_prediction = 6
	local.config.input_delay = 5
	local.config.desync_interval = 45
	local.config.input_format = 9
	local.config.snapshot_format = 8
	local.config.checksum_algorithm = 7
	local.config.neutral_input = PackedByteArray([0xab, 0xcd])
	local.config.roster = [local_sender, remote_sender]
	local.config_digest = "a1b2c3d4e5f60718".hex_decode()
	var ours_roster: Array[String] = [_roster_id(0).hex_encode(), _roster_id(1).hex_encode()]
	var theirs_roster: Array[String] = [_roster_id(1).hex_encode(), _roster_id(0).hex_encode()]
	var expected: Array[Dictionary] = [
		{ "field": "min_compat_version", "ours": local.min_compat_version, "theirs": 2 },
		{ "field": "player_count", "ours": local.config.player_count, "theirs": 3 },
		{ "field": "input_width", "ours": local.config.input_width, "theirs": 3 },
		{ "field": "fps", "ours": local.config.fps, "theirs": 30 },
		{ "field": "max_prediction", "ours": local.config.max_prediction, "theirs": 4 },
		{ "field": "desync_interval", "ours": local.config.desync_interval, "theirs": 0 },
		{ "field": "features", "ours": local.features, "theirs": 1 },
		{ "field": "input_format", "ours": local.config.input_format, "theirs": 2 },
		{ "field": "snapshot_format", "ours": local.config.snapshot_format, "theirs": 2 },
		{ "field": "checksum_algorithm", "ours": local.config.checksum_algorithm, "theirs": 2 },
		{ "field": "queue_capacity", "ours": local.config.queue_capacity, "theirs": 256 },
		{ "field": "neutral_input", "ours": "abcd", "theirs": "1122" },
		{ "field": "roster", "ours": ours_roster, "theirs": theirs_roster },
		{ "field": "config_digest", "ours": "a1b2c3d4e5f60718", "theirs": "0123456789abcdef" },
	]
	for start: int in range(fields.size()):
		for kind: int in [T.Kind.SYNC_REQUEST, T.Kind.SYNC_REPLY]:
			var label: String = "%s %s" % [fields[start], "request" if kind == T.Kind.SYNC_REQUEST else "reply"]
			var remote: T.Message = Codec.decode(Codec.encode(local, T.Limits.new()).bytes, T.Limits.new()).message
			remote.kind = kind
			remote.sender_id = remote_sender
			remote.connection_id = _id(20)
			remote.max_packet_bytes = 9000
			remote.config.input_delay = 7
			if kind == T.Kind.SYNC_REPLY:
				remote.token = _id(1, 16)
			_agreement_remote(remote, fields, start)
			var endpoint: Endpoint = Endpoint.new()
			context.equal(endpoint.configure(local, remote_sender, H.Options.new()), H.Code.OK, "agreement %s configure" % label)
			context.equal(endpoint.begin(0, _id(1, 16)), H.Code.OK, "agreement %s start" % label)
			endpoint.drain_outbox()
			var before: Dictionary = endpoint.status()
			var packet: PackedByteArray = Codec.encode(remote, T.Limits.new()).bytes
			context.equal(endpoint.receive(packet, remote_sender, 1, _id(2, 16)), H.Code.OK, "agreement %s delivered" % label)
			var after: Dictionary = endpoint.status()
			var failure: Dictionary = after.mismatch
			context.equal(failure.get("field", "missing"), expected[start].field, "agreement %s field" % label)
			context.equal(failure.get("ours", "missing"), expected[start].ours, "agreement %s ours" % label)
			context.equal(failure.get("theirs", "missing"), expected[start].theirs, "agreement %s theirs" % label)
			context.equal(failure.size(), 3, "agreement %s reason shape" % label)
			context.equal(after.state, "synchronizing", "agreement %s stays synchronizing" % label)
			context.equal(after.remaining, before.remaining, "agreement %s no progress" % label)
			context.equal(after.requests_sent, before.requests_sent, "agreement %s requests unchanged" % label)
			context.equal(after.pending.size(), 1 if kind == T.Kind.SYNC_REQUEST else 0, "agreement %s pending" % label)
			context.equal(after.consumed.size(), 0 if kind == T.Kind.SYNC_REQUEST else 1, "agreement %s consumed" % label)
			context.equal(after.timeout_sent, false, "agreement %s timeout flag" % label)
			context.equal(after.remote_connection, "", "agreement %s never binds" % label)
			context.equal(after.remote_input_delay, -1, "agreement %s never binds delay" % label)
			context.equal(after.remote_packet_bytes, before.remote_packet_bytes, "agreement %s never binds packet limit" % label)
			var events: Array[Dictionary] = endpoint.drain_events()
			context.equal(events.size(), 1, "agreement %s one event" % label)
			context.equal(events[0].get("reason"), failure, "agreement %s event reason" % label)
			context.equal(endpoint.drain_outbox().size(), 1 if kind == T.Kind.SYNC_REQUEST else 0, "agreement %s outbox" % label)
	# A three-slot roster mismatch is the first field difference, so the whole ordered hex roster is reported.
	var triple: T.Message = Codec.decode(Codec.encode(local, T.Limits.new()).bytes, T.Limits.new()).message
	triple.config.player_count = 3
	triple.config.roster = [_roster_id(0), _roster_id(1), _roster_id(2)]
	var triple_remote: T.Message = Codec.decode(Codec.encode(triple, T.Limits.new()).bytes, T.Limits.new()).message
	triple_remote.kind = T.Kind.SYNC_REPLY
	triple_remote.sender_id = remote_sender
	triple_remote.connection_id = _id(20)
	triple_remote.token = _id(1, 16)
	triple_remote.config.roster = [_roster_id(2), _roster_id(1), _roster_id(0)]
	var triple_endpoint: Endpoint = Endpoint.new()
	context.equal(triple_endpoint.configure(triple, remote_sender, H.Options.new()), H.Code.OK, "three-slot local configure")
	triple_endpoint.begin(0, _id(1, 16))
	triple_endpoint.drain_outbox()
	context.equal(triple_endpoint.receive(Codec.encode(triple_remote, T.Limits.new()).bytes, remote_sender, 1, _id(2, 16)), H.Code.OK, "three-slot roster mismatch delivered")
	var triple_expected: Dictionary = {
		"field": "roster",
		"ours": [_roster_id(0).hex_encode(), _roster_id(1).hex_encode(), _roster_id(2).hex_encode()],
		"theirs": [_roster_id(2).hex_encode(), _roster_id(1).hex_encode(), _roster_id(0).hex_encode()],
	}
	context.equal(triple_endpoint.status().mismatch, triple_expected, "three-slot roster mismatch exact")
	# Equal configuration agrees even when the peer declares its own valid delay and packet limit.
	var matching: Endpoint = Endpoint.new()
	var matching_options: H.Options = H.Options.new()
	matching_options.roundtrips = 1
	context.equal(matching.configure(local, remote_sender, matching_options), H.Code.OK, "matching config local")
	context.equal(matching.begin(0, _id(1, 16)), H.Code.OK, "matching config start")
	matching.drain_outbox()
	var matching_remote: T.Message = Codec.decode(Codec.encode(local, T.Limits.new()).bytes, T.Limits.new()).message
	matching_remote.kind = T.Kind.SYNC_REPLY
	matching_remote.sender_id = remote_sender
	matching_remote.connection_id = _id(20)
	matching_remote.token = _id(1, 16)
	matching_remote.max_packet_bytes = 9000
	matching_remote.config.input_delay = 7
	context.equal(matching.receive(Codec.encode(matching_remote, T.Limits.new()).bytes, remote_sender, 1, _id(2, 16)), H.Code.OK, "matching config reply accepted")
	context.equal(matching.status().state, "running", "matching config completes")
	context.equal(matching.status().mismatch, { }, "matching config agrees")
	context.equal(matching.status().remote_input_delay, 7, "matching config exposes peer delay")
	context.equal(matching.status().remote_packet_bytes, 9000, "matching config binds packet limit")


func _delay_profile(context: RefCounted) -> void:
	# Input delay is each endpoint's own schedule in the pinned upstream: a peer that declares
	# a different starting delay still binds and exposes that delay, while every other field
	# refuses exactly as before.
	var options: H.Options = H.Options.new()
	options.roundtrips = 1
	var endpoint: Endpoint = _endpoint(options)
	context.equal(endpoint.begin(0, _id(1, 16)), H.Code.OK, "start foreign-delay profile")
	endpoint.drain_outbox()
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REPLY, 1, { "input_delay": 2 }), _id(2), 1), H.Code.OK, "foreign delay binds")
	context.equal(endpoint.status().mismatch, { }, "delay is not an agreement field")
	context.equal(endpoint.status().remote_input_delay, 2, "declared peer delay exposed")
	context.equal(endpoint.status().state, "running", "running with a foreign delay")
	context.equal(endpoint.drain_events().size(), 1, "one synchronized event")
	var accept_request: Endpoint = _endpoint(options)
	context.equal(accept_request.begin(0, _id(1, 16)), H.Code.OK, "start foreign-delay request profile")
	accept_request.drain_outbox()
	context.equal(accept_request.receive(_packet(T.Kind.SYNC_REQUEST, 90, { "input_delay": 2 }), _id(2), 1), H.Code.OK, "foreign delay request admitted")
	context.equal(accept_request.status().mismatch, { }, "request delay is not an agreement field")
	context.equal(accept_request.status().remote_input_delay, -1, "request never binds a delay")
	context.equal(accept_request.drain_outbox().size(), 1, "foreign delay request answered")
	var endpoint2: Endpoint = _endpoint(options)
	endpoint2.begin(0, _id(1, 16))
	endpoint2.drain_outbox()
	context.equal(endpoint2.receive(_packet(T.Kind.SYNC_REQUEST, 90, { "input_delay": 2, "queue_capacity": 256 }), _id(2), 1), H.Code.OK, "bounded mismatch delivered")
	context.equal(endpoint2.status().mismatch.get("field", "missing"), "queue_capacity", "delay mismatch reports the next refusing field")
	# Default queue 128 with prediction 8 leaves a symmetric peer budget of (128 - 16 - 2) / 2 = 55.
	var at_limit: Endpoint = _delay_endpoint(5, options)
	at_limit.begin(0, _id(1, 16))
	at_limit.drain_outbox()
	context.equal(at_limit.receive(_packet(T.Kind.SYNC_REPLY, 1, { "input_delay": 55 }), _id(2), 1), H.Code.OK, "delay at budget binds")
	context.equal(at_limit.status().state, "running", "delay at budget completes")
	context.equal(at_limit.status().remote_input_delay, 55, "delay at budget exposed")
	context.equal(at_limit.status().mismatch, { }, "delay at budget agrees")
	var at_limit_request: Endpoint = _delay_endpoint(5, options)
	at_limit_request.begin(0, _id(1, 16))
	at_limit_request.drain_outbox()
	context.equal(at_limit_request.receive(_packet(T.Kind.SYNC_REQUEST, 90, { "input_delay": 55 }), _id(2), 1), H.Code.OK, "delay at budget request admitted")
	context.equal(at_limit_request.status().mismatch, { }, "delay at budget request agrees")
	context.equal(at_limit_request.status().remote_input_delay, -1, "delay at budget request never binds delay")
	context.equal(at_limit_request.drain_outbox().size(), 1, "delay at budget request answered")
	var over_reply: Endpoint = _delay_endpoint(5, options)
	over_reply.begin(0, _id(1, 16))
	over_reply.drain_outbox()
	context.equal(over_reply.receive(_packet(T.Kind.SYNC_REPLY, 1, { "input_delay": 56 }), _id(2), 1), H.Code.OK, "over-budget reply diagnosed")
	context.equal(over_reply.status().mismatch, { "field": "input_delay", "ours": 5, "theirs": 56 }, "over-budget reply reason")
	context.equal(over_reply.status().state, "synchronizing", "over-budget reply stays synchronizing")
	context.equal(over_reply.status().remaining, 1, "over-budget reply no progress")
	context.equal(over_reply.status().remote_input_delay, -1, "over-budget reply never binds delay")
	context.equal(over_reply.drain_outbox().size(), 0, "over-budget reply sends no follow-up")
	var over_reply_events: Array[Dictionary] = over_reply.drain_events()
	context.equal(over_reply_events.size(), 1, "over-budget reply one event")
	if over_reply_events.size() == 1:
		context.equal(over_reply_events[0].get("reason"), { "field": "input_delay", "ours": 5, "theirs": 56 }, "over-budget reply event")
	var over_request: Endpoint = _delay_endpoint(5, options)
	over_request.begin(0, _id(1, 16))
	over_request.drain_outbox()
	context.equal(over_request.receive(_packet(T.Kind.SYNC_REQUEST, 90, { "input_delay": 56 }), _id(2), 1), H.Code.OK, "over-budget request diagnosed")
	context.equal(over_request.status().mismatch, { "field": "input_delay", "ours": 5, "theirs": 56 }, "over-budget request reason")
	context.equal(over_request.status().remote_input_delay, -1, "over-budget request never binds delay")
	context.equal(over_request.drain_outbox().size(), 1, "over-budget request answered")
	var over_request_events: Array[Dictionary] = over_request.drain_events()
	context.equal(over_request_events.size(), 1, "over-budget request one event")
	if over_request_events.size() == 1:
		context.equal(over_request_events[0].get("reason"), { "field": "input_delay", "ours": 5, "theirs": 56 }, "over-budget request event")
	var precedence: Endpoint = _delay_endpoint(5, options)
	precedence.begin(0, _id(1, 16))
	precedence.drain_outbox()
	context.equal(precedence.receive(_packet(T.Kind.SYNC_REQUEST, 90, { "fps": 30, "input_delay": 56 }), _id(2), 1), H.Code.OK, "early field precedence delivered")
	context.equal(precedence.status().mismatch, { "field": "fps", "ours": 60, "theirs": 30 }, "early field precedes delay budget")
	var digest: Endpoint = _delay_endpoint(5, options)
	digest.begin(0, _id(1, 16))
	digest.drain_outbox()
	context.equal(digest.receive(_packet(T.Kind.SYNC_REQUEST, 90, { "config_digest": _id(1), "input_delay": 56 }), _id(2), 1), H.Code.OK, "delay digest precedence delivered")
	context.equal(digest.status().mismatch, { "field": "input_delay", "ours": 5, "theirs": 56 }, "delay budget precedes digest")
	var local_limit: T.Message = _message()
	local_limit.config.input_delay = 55
	context.equal(Endpoint.new().configure(local_limit, _id(2), H.Options.new()), H.Code.OK, "local delay at budget configures")
	local_limit.config.input_delay = 56
	context.equal(Endpoint.new().configure(local_limit, _id(2), H.Options.new()), H.Code.INVALID_ARGUMENT, "local delay above budget refused")
	var truncated: T.Message = _message()
	truncated.config.queue_capacity = 9
	truncated.config.max_prediction = 4
	truncated.config.input_delay = 0
	context.equal(Endpoint.new().configure(truncated, _id(2), H.Options.new()), H.Code.OK, "truncating budget accepts zero delay")
	truncated.config.input_delay = 1
	context.equal(Endpoint.new().configure(truncated, _id(2), H.Options.new()), H.Code.INVALID_ARGUMENT, "truncating budget refuses positive delay")


func _time(context: RefCounted) -> void:
	var options: H.Options = H.Options.new()
	options.timeout_us = 200
	var endpoint: Endpoint = _endpoint(options)
	endpoint.begin(10, _id(1, 16))
	endpoint.drain_outbox()
	var waiting: Dictionary = endpoint.status()
	for specimen: String in RETIRED_WIRE_PACKETS:
		var archived: PackedByteArray = RETIRED_WIRE_PACKETS[specimen].hex_decode()
		context.equal(endpoint.receive(archived, _id(2), 209, _id(2, 16)), H.Code.INVALID_PACKET, specimen + " is refused")
	var reply: PackedByteArray = _packet(T.Kind.SYNC_REPLY, 1)
	for wrong_version: int in [Codec.VERSION - 1, Codec.VERSION + 1]:
		var unsupported: PackedByteArray = reply.duplicate()
		unsupported.encode_u16(4, wrong_version)
		context.equal(endpoint.receive(unsupported, _id(2), 209, _id(2, 16)), H.Code.INVALID_PACKET, "unsupported wire version cannot answer a live token")
	var foreign: PackedByteArray = reply.duplicate()
	foreign[0] = 0
	context.equal(endpoint.receive(foreign, _id(2), 209, _id(2, 16)), H.Code.INVALID_PACKET, "wrong magic cannot answer a live token")
	context.equal(endpoint.status(), waiting, "foreign packets leave handshake and retry state intact")
	context.equal(endpoint.drain_outbox().size(), 0, "no reply or retry for foreign packets")
	context.equal(endpoint.poll(210), H.Code.OK, "equal boundary no retry")
	context.equal(endpoint.drain_events().size(), 0, "equal boundary no timeout")
	context.equal(endpoint.poll(211, _id(2, 16)), H.Code.OK, "strictly later retry and timeout")
	context.equal(endpoint.drain_outbox().size(), 1, "retry")
	context.equal(endpoint.drain_events()[0], { "kind": "sync_timeout", "elapsed_ms": 0 }, "timeout payload")
	context.equal(endpoint.poll(412, _id(3, 16)), H.Code.OK, "timeout nonterminal")
	context.equal(endpoint.drain_events().size(), 0, "timeout once")
	var before: Dictionary = endpoint.status()
	for invalid: Variant in [-1, 411, 412.0, true, null]:
		context.equal(endpoint.poll(invalid), H.Code.INVALID_ARGUMENT, "bad clock")
		context.equal(endpoint.status(), before, "bad clock atomic")
	context.equal(endpoint.receive(reply, _id(2), 412, _id(4, 16)), H.Code.OK, "timed out still recovers")
	context.equal(endpoint.status().remaining, 4, "timeout progress")
	options.retry_interval_us = 2000000
	options.timeout_us = 1000000
	endpoint = Endpoint.new()
	options.retry_interval_us = 2000000
	endpoint.configure(_message(), _id(2), options)
	endpoint.begin(0, _id(1, 16))
	var start_trace: Array[Dictionary] = endpoint.drain_transitions()
	context.equal(start_trace[0].elapsed_ms, -1, "absent elapsed sentinel")
	context.equal(endpoint.poll(1000000), H.Code.OK, "timeout equal real millisecond boundary")
	context.equal(endpoint.drain_events().size(), 0, "real timeout equality silent")
	context.equal(endpoint.poll(1001000), H.Code.OK, "real timeout with no retry")
	context.equal(endpoint.drain_events()[0].elapsed_ms, 1001, "event milliseconds once")
	context.equal(endpoint.drain_transitions()[0].elapsed_ms, 1001, "trace milliseconds once")
	endpoint = _endpoint()
	context.equal(endpoint.begin(0, _id(1, 16)), H.Code.OK, "start reply timer regression")
	endpoint.drain_outbox()
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REQUEST, 90), _id(2), 190), H.Code.OK, "queue matching reply near retry boundary")
	context.equal(endpoint.drain_outbox().size(), 1, "matching request produces reply")
	context.equal(endpoint.poll(201), H.Code.OK, "queued reply refreshes retry timer without needing token")
	context.equal(endpoint.drain_outbox().size(), 0, "no retry eleven microseconds after reply")
	context.equal(endpoint.poll(390), H.Code.OK, "reply retry equality remains silent")
	context.equal(endpoint.poll(391, _id(2, 16)), H.Code.OK, "retry strictly after reply interval")
	context.equal(endpoint.drain_outbox().size(), 1, "retry resumes from reply enqueue time")


# Value: protects=handshake timers; fails_when=deadline, refresh or suppression drift; why_new=time covers one run; timers adds zero/disabled, order, suppression; seam=none
func _timers(context: RefCounted) -> void:
	var options: H.Options = H.Options.new()
	options.retry_interval_us = 0
	options.timeout_us = 0
	var endpoint: Endpoint = _timed_endpoint(options)
	context.equal(endpoint.poll(1000, _id(1, 16)), H.Code.OK, "initializing poll returns ok")
	context.equal(endpoint.status().state, "initializing", "initializing poll stays initializing")
	context.equal(endpoint.status().requests_sent, 0, "initializing poll sends no retry")
	context.equal(endpoint.status().timeout_sent, false, "initializing poll emits no timeout")
	context.equal(endpoint.drain_outbox().size(), 0, "initializing poll queues nothing")
	context.equal(endpoint.drain_events().size(), 0, "initializing poll events empty")
	context.equal(endpoint.drain_transitions().size(), 0, "initializing poll traces nothing")
	options = H.Options.new()
	options.retry_interval_us = 1000
	options.timeout_us = 550
	endpoint = _timed_endpoint(options)
	context.equal(endpoint.begin(1000, _id(1, 16)), H.Code.OK, "timer begin above zero")
	context.equal(endpoint.status().start_us, 1000, "timer starts at begin")
	context.equal(endpoint.status().last_send_us, 1000, "initial request sets send clock")
	context.equal(endpoint.drain_outbox().size(), 1, "initial timer request")
	context.equal(endpoint.drain_transitions().size(), 2, "begin traces")
	context.equal(endpoint.poll(1549), H.Code.OK, "before timer boundaries")
	context.equal(endpoint.drain_outbox().size(), 0, "no early retry")
	context.equal(endpoint.drain_events().size(), 0, "no early timeout")
	context.equal(endpoint.drain_transitions().size(), 0, "no early timer transition")
	context.equal(endpoint.poll(1550), H.Code.OK, "at timer equality")
	context.equal(endpoint.drain_outbox().size(), 0, "retry equality silent")
	context.equal(endpoint.drain_events().size(), 0, "timeout equality silent")
	context.equal(endpoint.status().timeout_sent, false, "timeout flag waits past equality")
	context.equal(endpoint.poll(1551), H.Code.OK, "past timeout boundary")
	context.equal(endpoint.drain_outbox().size(), 0, "timeout does not force a retry")
	var events: Array[Dictionary] = endpoint.drain_events()
	context.equal(events.size(), 1, "one timeout event")
	if events.size() == 1:
		context.equal(events[0], { "kind": "sync_timeout", "elapsed_ms": 0 }, "floored timeout payload")
	var transitions: Array[Dictionary] = endpoint.drain_transitions()
	context.equal(transitions.size(), 1, "one timeout transition")
	if transitions.size() == 1:
		context.equal(transitions[0].action, "report_timeout", "timeout action")
		context.equal(transitions[0].elapsed_ms, 0, "timeout trace elapsed")
		context.equal(transitions[0].timeout_sent, true, "timeout transition observes flag")
	context.equal(endpoint.status().timeout_sent, true, "timeout flag latched")
	context.equal(endpoint.status().last_send_us, 1000, "timeout does not refresh send clock")
	context.equal(endpoint.poll(1999), H.Code.OK, "after timeout before retry")
	context.equal(endpoint.drain_events().size(), 0, "timeout fires once")
	context.equal(endpoint.drain_outbox().size(), 0, "retry not due before equality")
	context.equal(endpoint.poll(2000), H.Code.OK, "retry equality")
	context.equal(endpoint.drain_outbox().size(), 0, "retry equality silent after timeout")
	context.equal(endpoint.poll(2001, _id(2, 16)), H.Code.OK, "retry past equality")
	var packets: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "one retry request")
	if packets.size() == 1:
		context.equal(_decoded(packets[0]).token, _id(2, 16), "retry echoes supplied token")
	context.equal(endpoint.status().requests_sent, 2, "retry increments sent requests")
	context.equal(endpoint.status().last_send_us, 2001, "retry refreshes send clock")
	context.equal(endpoint.status().pending.size(), 2, "retry adds one live token")
	context.equal(endpoint.drain_events().size(), 0, "retry does not repeat timeout")
	transitions = endpoint.drain_transitions()
	context.equal(transitions.size(), 1, "one retry transition")
	if transitions.size() == 1:
		context.equal(transitions[0].action, "send_request", "retry action")
		context.equal(transitions[0].token, _id(2, 16).hex_encode(), "retry trace token")
	context.equal(endpoint.poll(3001), H.Code.OK, "second retry equality")
	context.equal(endpoint.drain_outbox().size(), 0, "retry clock restarts at send")
	context.equal(endpoint.poll(3002, _id(3, 16)), H.Code.OK, "second retry past equality")
	context.equal(endpoint.drain_outbox().size(), 1, "second retry queued")
	context.equal(endpoint.status().requests_sent, 3, "second retry counted")
	# A same-poll timeout and retry report the timeout first, then send the retry.
	options = H.Options.new()
	options.retry_interval_us = 100
	options.timeout_us = 50
	endpoint = _timed_endpoint(options)
	context.equal(endpoint.begin(100, _id(1, 16)), H.Code.OK, "combined timer begin")
	endpoint.drain_outbox()
	endpoint.drain_transitions()
	context.equal(endpoint.poll(201, _id(2, 16)), H.Code.OK, "same-poll timeout and retry")
	context.equal(endpoint.drain_outbox().size(), 1, "same-poll retry queued")
	events = endpoint.drain_events()
	context.equal(events.size(), 1, "same-poll timeout event count")
	if events.size() == 1:
		context.equal(events[0], { "kind": "sync_timeout", "elapsed_ms": 0 }, "same-poll timeout event")
	transitions = endpoint.drain_transitions()
	context.equal(transitions.size(), 2, "same-poll transition count")
	if transitions.size() == 2:
		context.equal(transitions[0].action, "report_timeout", "timeout precedes retry")
		context.equal(transitions[0].outstanding_request_count, 1, "timeout observes pre-retry count")
		context.equal(transitions[0].state, "synchronizing", "timeout stays synchronizing")
		context.equal(transitions[1].action, "send_request", "retry follows timeout")
		context.equal(transitions[1].outstanding_request_count, 2, "retry observes incremented count")
		context.equal(transitions[1].timeout_sent, true, "retry observes timeout flag")
	# A disabled timeout never fires; a zero timeout fires strictly after begin.
	options = H.Options.new()
	options.retry_interval_us = 1000000
	options.timeout_us = -1
	endpoint = _timed_endpoint(options)
	context.equal(endpoint.begin(500, _id(1, 16)), H.Code.OK, "disabled timeout begin")
	endpoint.drain_outbox()
	endpoint.drain_transitions()
	context.equal(endpoint.poll(1000501, _id(2, 16)), H.Code.OK, "disabled timeout large poll")
	context.equal(endpoint.drain_events().size(), 0, "disabled timeout never emits")
	context.equal(endpoint.status().timeout_sent, false, "disabled timeout flag stays clear")
	context.equal(endpoint.drain_outbox().size(), 1, "disabled timeout still retries")
	options = H.Options.new()
	options.retry_interval_us = 100
	options.timeout_us = 0
	endpoint = _timed_endpoint(options)
	context.equal(endpoint.begin(700, _id(1, 16)), H.Code.OK, "zero timeout begin")
	endpoint.drain_outbox()
	endpoint.drain_transitions()
	context.equal(endpoint.poll(700), H.Code.OK, "zero timeout equality")
	context.equal(endpoint.drain_events().size(), 0, "zero timeout silent at begin time")
	context.equal(endpoint.poll(701), H.Code.OK, "zero timeout one microsecond later")
	events = endpoint.drain_events()
	context.equal(events.size(), 1, "zero timeout event count")
	if events.size() == 1:
		context.equal(events[0], { "kind": "sync_timeout", "elapsed_ms": 0 }, "zero timeout emits once")
	context.equal(endpoint.poll(801, _id(2, 16)), H.Code.OK, "zero timeout later retry")
	context.equal(endpoint.drain_events().size(), 0, "zero timeout does not repeat")
	context.equal(endpoint.drain_outbox().size(), 1, "zero timeout retries")
	# Only queued packets refresh the retry clock. A queued reply or follow-up
	# request moves it; unknown and duplicate replies do not.
	options = H.Options.new()
	options.roundtrips = 2
	options.retry_interval_us = 200
	options.timeout_us = 1000
	endpoint = _timed_endpoint(options)
	context.equal(endpoint.begin(0, _id(1, 16)), H.Code.OK, "refresh begin")
	endpoint.drain_outbox()
	endpoint.drain_transitions()
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REPLY, 99, { "fps": 30 }), _id(2), 1), H.Code.OK, "unknown reply before retry")
	context.equal(endpoint.status().last_send_us, 0, "unknown reply keeps send clock")
	context.equal(endpoint.poll(200), H.Code.OK, "unknown reply retry equality")
	context.equal(endpoint.drain_outbox().size(), 0, "unknown reply does not postpone retry")
	context.equal(endpoint.poll(201, _id(2, 16)), H.Code.OK, "unknown reply retry due")
	context.equal(endpoint.status().last_send_us, 201, "retry sets send clock")
	endpoint.drain_outbox()
	endpoint.drain_transitions()
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REPLY, 1), _id(2), 250, _id(3, 16)), H.Code.OK, "accepted reply")
	context.equal(endpoint.status().last_send_us, 250, "follow-up request sets send clock")
	context.equal(endpoint.status().remaining, 1, "accepted reply decrements")
	context.equal(endpoint.drain_outbox().size(), 1, "follow-up request queued")
	events = endpoint.drain_events()
	context.equal(events.size(), 1, "accepted reply progress")
	if events.size() == 1:
		context.equal(events[0], { "kind": "synchronizing", "total": 2, "count": 1, "total_requests_sent": 2, "elapsed_ms": 0 }, "refresh progress payload")
	endpoint.drain_transitions()
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REPLY, 1), _id(2), 350), H.Code.OK, "duplicate reply before refresh deadline")
	context.equal(endpoint.status().last_send_us, 250, "duplicate reply keeps send clock")
	context.equal(endpoint.poll(449), H.Code.OK, "follow-up retry before boundary")
	context.equal(endpoint.drain_outbox().size(), 0, "follow-up retry not early")
	context.equal(endpoint.poll(450), H.Code.OK, "follow-up retry equality")
	context.equal(endpoint.drain_outbox().size(), 0, "follow-up retry equality silent")
	context.equal(endpoint.poll(451, _id(4, 16)), H.Code.OK, "follow-up retry past equality")
	context.equal(endpoint.drain_outbox().size(), 1, "follow-up retry queued")
	context.equal(endpoint.status().last_send_us, 451, "follow-up retry sets send clock")
	endpoint.drain_outbox()
	endpoint.drain_transitions()
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REPLY, 2), _id(2), 460), H.Code.OK, "final reply")
	context.equal(endpoint.status().state, "running", "final reply finishes")
	context.equal(endpoint.status().last_send_us, 451, "final reply keeps send clock")
	events = endpoint.drain_events()
	context.equal(events.size(), 1, "completion event count")
	if events.size() == 1:
		context.equal(events[0], { "kind": "synchronized" }, "completion only before timeout")
	endpoint.drain_transitions()
	context.equal(endpoint.poll(100000, _id(5, 16)), H.Code.OK, "running poll")
	context.equal(endpoint.drain_outbox().size(), 0, "running poll does not retry")
	context.equal(endpoint.drain_events().size(), 0, "running poll does not time out")
	context.equal(endpoint.drain_transitions().size(), 0, "running poll traces nothing")
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REPLY, 3), _id(2), 100001), H.Code.OK, "stale running reply")
	context.equal(endpoint.status().last_send_us, 451, "stale running reply keeps send clock")
	context.equal(endpoint.drain_outbox().size(), 0, "stale running reply sends nothing")
	context.equal(endpoint.drain_events().size(), 0, "stale running reply emits nothing")
	# A request answer also refreshes the retry clock.
	options = H.Options.new()
	options.retry_interval_us = 200
	options.timeout_us = 1000
	endpoint = _timed_endpoint(options)
	context.equal(endpoint.begin(0, _id(1, 16)), H.Code.OK, "answer refresh begin")
	endpoint.drain_outbox()
	endpoint.drain_transitions()
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REQUEST, 90), _id(2), 190), H.Code.OK, "answer refresh request")
	context.equal(endpoint.drain_outbox().size(), 1, "request answer queued")
	context.equal(endpoint.status().last_send_us, 190, "request answer sets send clock")
	context.equal(endpoint.poll(390), H.Code.OK, "answer refresh equality")
	context.equal(endpoint.drain_outbox().size(), 0, "answer refresh equality silent")
	context.equal(endpoint.poll(391, _id(2, 16)), H.Code.OK, "answer refresh past equality")
	context.equal(endpoint.drain_outbox().size(), 1, "answer refresh retry queued")
	# Timeout is checked only by poll: a reply after the deadline still completes.
	options = H.Options.new()
	options.roundtrips = 1
	options.retry_interval_us = 1000
	options.timeout_us = 10
	endpoint = _timed_endpoint(options)
	context.equal(endpoint.begin(0, _id(1, 16)), H.Code.OK, "late receive begin")
	endpoint.drain_outbox()
	endpoint.drain_transitions()
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REPLY, 1), _id(2), 50), H.Code.OK, "late reply after timeout deadline")
	context.equal(endpoint.status().state, "running", "late reply completes")
	context.equal(endpoint.status().last_send_us, 0, "late reply keeps send clock")
	context.equal(endpoint.status().timeout_sent, false, "receive does not report timeout")
	events = endpoint.drain_events()
	context.equal(events.size(), 1, "late reply event count")
	if events.size() == 1:
		context.equal(events[0], { "kind": "synchronized" }, "late reply emits no timeout")
	context.equal(endpoint.poll(100000, _id(2, 16)), H.Code.OK, "late running poll")
	context.equal(endpoint.drain_events().size(), 0, "running suppresses timeout deadline")
	context.equal(endpoint.drain_outbox().size(), 0, "running suppresses retry after reply")
	endpoint = _timed_endpoint(options)
	context.equal(endpoint.begin(0, _id(1, 16)), H.Code.OK, "late request begin")
	endpoint.drain_outbox()
	endpoint.drain_transitions()
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REQUEST, 90), _id(2), 50), H.Code.OK, "late request after timeout deadline")
	context.equal(endpoint.status().state, "synchronizing", "late request stays synchronizing")
	context.equal(endpoint.status().last_send_us, 50, "late request answer sets send clock")
	context.equal(endpoint.status().timeout_sent, false, "late request receive emits no timeout")
	context.equal(endpoint.drain_events().size(), 0, "late request events empty")
	context.equal(endpoint.drain_outbox().size(), 1, "late request answered")
	# A sticky mismatch from either path suppresses both retry and timeout.
	for path: String in ["request", "reply"]:
		options = H.Options.new()
		options.retry_interval_us = 100
		options.timeout_us = 100
		endpoint = _timed_endpoint(options)
		context.equal(endpoint.begin(0, _id(1, 16)), H.Code.OK, "failed timer begin %s" % path)
		endpoint.drain_outbox()
		endpoint.drain_transitions()
		var incoming: PackedByteArray = _packet(T.Kind.SYNC_REQUEST, 90, { "fps": 30 }) if path == "request" else _packet(T.Kind.SYNC_REPLY, 1, { "fps": 30 })
		context.equal(endpoint.receive(incoming, _id(2), 50), H.Code.OK, "failed timer mismatch %s" % path)
		context.equal(endpoint.status().mismatch.get("field", "missing"), "fps", "failed timer field %s" % path)
		events = endpoint.drain_events()
		context.equal(events.size(), 1, "failed timer event %s" % path)
		if events.size() == 1:
			context.equal(events[0].get("kind", "missing"), "incompatible", "failed timer event kind %s" % path)
		endpoint.drain_outbox()
		endpoint.drain_transitions()
		var send_clock: int = 50 if path == "request" else 0
		context.equal(endpoint.status().last_send_us, send_clock, "failed timer receive clock %s" % path)
		var failed: Dictionary = _ignoring_timers(endpoint.status())
		context.equal(endpoint.poll(1000, _id(2, 16)), H.Code.OK, "failed timer poll %s" % path)
		context.equal(endpoint.drain_outbox().size(), 0, "failed timer no retry %s" % path)
		context.equal(endpoint.drain_events().size(), 0, "failed timer no timeout %s" % path)
		context.equal(endpoint.drain_transitions().size(), 0, "failed timer no transition %s" % path)
		context.equal(_ignoring_timers(endpoint.status()), failed, "failed timer state unchanged %s" % path)
		context.equal(endpoint.status().last_send_us, send_clock, "failed timer poll clock %s" % path)
		context.equal(endpoint.status().timeout_sent, false, "failed timer timeout flag %s" % path)
	context.state(0, JSON.stringify(endpoint.status()).to_utf8_buffer())


# Value: protects=warning thresholds stay telemetry-only; fails_when=thresholds leak into events, state or wrap the count; why_new=timers checks deadlines only; seam=none
func _warnings(context: RefCounted) -> void:
	var defaults: H.Options = H.Options.new()
	context.equal(defaults.roundtrips, 5, "warning local default roundtrips")
	context.equal(defaults.retry_interval_us, 200000, "warning local default retry interval")
	context.equal(defaults.timeout_us, -1, "warning local default timeout")
	context.equal(defaults.max_transitions, 1024, "warning local default transition bound")
	var option_names: Array[String] = []
	for property: Dictionary in defaults.get_property_list():
		if int(property.usage) & PROPERTY_USAGE_SCRIPT_VARIABLE != 0:
			option_names.append(str(property.name))
	option_names.sort()
	context.equal(
		option_names,
		["max_consumed_tokens", "max_events", "max_outbox", "max_packet_bytes", "max_pending_tokens", "max_transitions", "retry_interval_us", "roundtrips", "timeout_us"],
		"warning options expose only operational bounds",
	)
	var options: H.Options = H.Options.new()
	options.roundtrips = 2
	options.retry_interval_us = 0
	var endpoint: Endpoint = _timed_endpoint(options)
	context.equal(endpoint.begin(0, _id(1, 16)), H.Code.OK, "warning count begin")
	context.equal(endpoint.drain_outbox().size(), 1, "warning count initial packet")
	context.equal(endpoint.drain_transitions().size(), 2, "warning count begin records")
	var records: Array[Dictionary] = []
	for count: int in range(2, 12):
		context.equal(endpoint.poll(count - 1, _id(count, 16)), H.Code.OK, "warning count poll %d" % count)
		context.equal(endpoint.status().requests_sent, count, "warning count requests %d" % count)
		context.equal(endpoint.drain_outbox().size(), 1, "warning count packet %d" % count)
		context.equal(endpoint.drain_events().size(), 0, "warning count event %d" % count)
		records = endpoint.drain_transitions()
		context.equal(records.size(), 1, "warning count record %d" % count)
		if records.size() == 1:
			context.equal(records[0].action, "send_request", "warning count action %d" % count)
			context.equal(records[0].disposition, "fresh", "warning count disposition %d" % count)
			context.equal(records[0].outstanding_request_count, count, "warning count outstanding %d" % count)
			context.equal(records[0].elapsed_ms, -1, "warning count has no elapsed diagnostic %d" % count)
	context.equal(endpoint.status().state, "synchronizing", "warning count stays synchronizing")
	context.equal(endpoint.status().pending.size(), 11, "warning count live tokens")
	context.equal(endpoint.status().timeout_sent, false, "warning count no timeout")
	var status_keys: Array[String] = []
	for key: Variant in endpoint.status().keys():
		status_keys.append(str(key))
	status_keys.sort()
	context.equal(
		status_keys,
		[
			"consumed",
			"last_send_us",
			"mismatch",
			"now_us",
			"pending",
			"remaining",
			"remote_connection",
			"remote_input_delay",
			"remote_packet_bytes",
			"requests_sent",
			"start_us",
			"state",
			"timeout_sent",
		],
		"warning status exposes no telemetry fields",
	)
	# The pinned duration threshold floors begin-to-send elapsed time to whole
	# milliseconds; crossing both defaults changes no local event or state field.
	options = H.Options.new()
	options.roundtrips = 2
	options.retry_interval_us = 0
	var elapsed_endpoint: Endpoint = _timed_endpoint(options)
	context.equal(elapsed_endpoint.begin(5000000, _id(1, 16)), H.Code.OK, "warning elapsed begin")
	elapsed_endpoint.drain_outbox()
	elapsed_endpoint.drain_transitions()
	var elapsed_points: Array[Dictionary] = [{ "at": 7999999, "token": 9 }, { "at": 8000000, "token": 10 }, { "at": 8000001, "token": 11 }, { "at": 8001000, "token": 12 }]
	for point: Dictionary in elapsed_points:
		var at: int = int(point.at)
		context.equal(elapsed_endpoint.poll(at, _id(int(point.token), 16)), H.Code.OK, "warning elapsed poll %d" % at)
		context.equal(elapsed_endpoint.drain_outbox().size(), 1, "warning elapsed packet %d" % at)
		context.equal(elapsed_endpoint.drain_events().size(), 0, "warning elapsed event %d" % at)
		records = elapsed_endpoint.drain_transitions()
		context.equal(records.size(), 1, "warning elapsed record count %d" % at)
		if records.size() == 1:
			context.equal(records[0].action, "send_request", "warning elapsed action %d" % at)
			context.equal(records[0].elapsed_ms, -1, "warning elapsed no diagnostic %d" % at)
	context.equal(elapsed_endpoint.status().requests_sent, 5, "warning elapsed request count")
	context.equal(elapsed_endpoint.status().pending.size(), 5, "warning elapsed live tokens")
	context.equal(elapsed_endpoint.status().timeout_sent, false, "warning elapsed timeout flag")
	# Request counts saturate at the u32 ceiling without producing warning events.
	var saturated: Endpoint = _timed_endpoint(options)
	context.equal(saturated.begin(0, _id(1, 16)), H.Code.OK, "warning saturation begin")
	saturated.drain_outbox()
	saturated.drain_transitions()
	saturated._state.requests_sent = 4294967295
	context.equal(saturated.poll(1, _id(2, 16)), H.Code.OK, "warning saturation poll")
	context.equal(saturated.status().requests_sent, 4294967295, "warning saturation keeps u32 max")
	context.equal(saturated.status().pending.size(), 2, "warning saturation keeps pending")
	context.equal(saturated.drain_outbox().size(), 1, "warning saturation retry packet")
	context.equal(saturated.drain_events().size(), 0, "warning saturation retry event")
	records = saturated.drain_transitions()
	context.equal(records.size(), 1, "warning saturation retry records")
	if records.size() == 1:
		context.equal(records[0].action, "send_request", "warning saturation retry action")
		context.equal(records[0].disposition, "fresh", "warning saturation retry disposition")
		context.equal(records[0].outstanding_request_count, 2, "warning saturation retry outstanding")
		context.equal(records[0].elapsed_ms, -1, "warning saturation retry elapsed")
	context.equal(saturated.receive(_packet(T.Kind.SYNC_REPLY, 1), _id(2), 2, _id(3, 16)), H.Code.OK, "warning saturation reply")
	var saturated_events: Array[Dictionary] = saturated.drain_events()
	context.equal(saturated_events.size(), 1, "warning saturation progress only")
	if saturated_events.size() == 1:
		context.equal(saturated_events[0].kind, "synchronizing", "warning saturation progress kind")
		context.equal(saturated_events[0].total_requests_sent, 4294967295, "warning saturation progress total")
		context.equal(saturated_events[0].count, 1, "warning saturation progress count")
	records = saturated.drain_transitions()
	context.equal(records.size(), 2, "warning saturation reply records")
	if records.size() == 2:
		context.equal(records[0].action, "handle_reply", "warning saturation reply action")
		context.equal(records[0].disposition, "accepted", "warning saturation reply disposition")
		context.equal(records[0].outstanding_request_count, 1, "warning saturation reply consumes only token")
		context.equal(records[1].action, "send_request", "warning saturation follow-up action")
		context.equal(records[1].outstanding_request_count, 2, "warning saturation follow-up pending")
		context.equal(records[1].elapsed_ms, -1, "warning saturation follow-up elapsed")
	context.equal(saturated.status().requests_sent, 4294967295, "warning saturation follow-up keeps u32 max")
	context.equal(saturated.status().state, "synchronizing", "warning saturation remains synchronizing")
	context.state(0, JSON.stringify(saturated.status()).to_utf8_buffer())


# Value: protects=bounded transition recorder; fails_when=capacity, snapshot or overflow drifts; why_new=timers/backpressure omit snapshots and timeout diagnostics; seam=none
func _trace_bounds(context: RefCounted) -> void:
	var defaults: H.Options = H.Options.new()
	context.equal(defaults.max_transitions, 1024, "trace default capacity")
	var options: H.Options = H.Options.new()
	options.max_transitions = 2
	context.equal(Endpoint.new().configure(_message(), _id(2), options), H.Code.OK, "trace minimum capacity configures")
	options.max_transitions = 4096
	context.equal(Endpoint.new().configure(_message(), _id(2), options), H.Code.OK, "trace maximum capacity configures")
	for bad: int in [0, 1, 4097, -1]:
		options = H.Options.new()
		options.max_transitions = bad
		context.equal(Endpoint.new().configure(_message(), _id(2), options), H.Code.INVALID_ARGUMENT, "trace capacity rejected %d" % bad)
	options = H.Options.new()
	options.max_transitions = 2
	var quiet: Endpoint = _timed_endpoint(options)
	context.equal(quiet.drain_transitions().size(), 0, "trace configure records no activation")
	context.equal(quiet.status().state, "initializing", "trace initialize has no transitions")
	context.equal(quiet.begin(0, PackedByteArray([1])), H.Code.INVALID_ARGUMENT, "trace invalid begin token refused")
	context.equal(quiet.drain_transitions().size(), 0, "trace invalid begin records nothing")
	context.equal(quiet.receive(_packet(T.Kind.SYNC_REPLY, 1), _id(2), 1), H.Code.WRONG_STATE, "trace initializing receive refused")
	context.equal(quiet.drain_transitions().size(), 0, "trace initializing receive records nothing")
	context.equal(quiet.status().state, "initializing", "trace pre-begin refusals stay initializing")
	context.equal(quiet.begin(500, _id(1, 16)), H.Code.OK, "trace exact snapshot begin")
	context.equal(quiet.drain_outbox().size(), 1, "trace exact snapshot initial packet")
	var quiet_records: Array[Dictionary] = quiet.drain_transitions()
	context.equal(quiet_records.size(), 2, "trace begin fills minimum capacity")
	if quiet_records.size() == 2:
		context.equal(
			quiet_records[0],
			{
				"action": "begin_synchronization",
				"token": "",
				"disposition": "",
				"state": "synchronizing",
				"remaining": 5,
				"outstanding_request_count": 0,
				"remote_connection": "",
				"timeout_sent": false,
				"mismatch": { },
				"elapsed_ms": -1,
			},
			"trace begin post-transition snapshot",
		)
		context.equal(
			quiet_records[1],
			{
				"action": "send_request",
				"token": _id(1, 16).hex_encode(),
				"disposition": "fresh",
				"state": "synchronizing",
				"remaining": 5,
				"outstanding_request_count": 1,
				"remote_connection": "",
				"timeout_sent": false,
				"mismatch": { },
				"elapsed_ms": -1,
			},
			"trace initial send post-transition snapshot",
		)
	context.equal(quiet.drain_transitions().size(), 0, "trace drain empties the queue")
	var quiet_before: Dictionary = quiet.status()
	context.equal(quiet.receive(_packet(T.Kind.SYNC_REPLY, 1), _id(3), 501), H.Code.WRONG_SOURCE, "trace wrong transport source refused")
	context.equal(quiet.receive(_packet(T.Kind.SYNC_REPLY, 1, { "sender_id": _id(3) }), _id(2), 501), H.Code.WRONG_SOURCE, "trace wrong header source refused")
	context.equal(quiet.receive(_packet(T.Kind.SYNC_REPLY, 1, { }, 0), _id(2), 501), H.Code.WRONG_CONNECTION, "trace zero connection refused")
	context.equal(quiet.receive(PackedByteArray([1]), _id(2), 501), H.Code.INVALID_PACKET, "trace malformed packet refused")
	context.equal(quiet.receive(_packet(T.Kind.KEEP_ALIVE, 1), _id(2), 501), H.Code.UNSUPPORTED_KIND, "trace unsupported kind refused")
	context.equal(quiet.status(), quiet_before, "trace pre-dispatch refusals leave status")
	context.equal(quiet.drain_outbox().size(), 0, "trace pre-dispatch refusals queue no packet")
	context.equal(quiet.drain_events().size(), 0, "trace pre-dispatch refusals emit no event")
	context.equal(quiet.drain_transitions().size(), 0, "trace pre-dispatch refusals record nothing")
	options = H.Options.new()
	options.roundtrips = 1
	options.max_transitions = 2
	var full: Endpoint = _timed_endpoint(options)
	options.max_transitions = 4096
	context.equal(full.begin(0, _id(1, 16)), H.Code.OK, "trace copied capacity begin")
	context.equal(full.drain_outbox().size(), 1, "trace copied capacity initial packet")
	var full_before: Dictionary = full.status()
	context.equal(full.receive(_packet(T.Kind.SYNC_REPLY, 1), _id(2), 1), H.Code.BACKPRESSURE, "trace full recorder refuses reply")
	context.equal(full.status(), full_before, "trace full refusal keeps status atomic")
	context.equal(full.drain_outbox().size(), 0, "trace full refusal queues no packet")
	context.equal(full.drain_events().size(), 0, "trace full refusal emits no event")
	var full_records: Array[Dictionary] = full.drain_transitions()
	context.equal(full_records.size(), 2, "trace full refusal preserves the filled queue")
	context.equal(full.receive(_packet(T.Kind.SYNC_REPLY, 1), _id(2), 2), H.Code.OK, "trace drained recorder retries reply")
	context.equal(full.status().state, "running", "trace retried final reply completes")
	context.equal(full.status().remaining, 0, "trace retried final reply decrements once")
	context.equal(full.status().consumed.size(), 1, "trace retried final reply consumes token")
	context.equal(full.drain_outbox().size(), 0, "trace final reply queues no follow-up")
	var final_events: Array[Dictionary] = full.drain_events()
	context.equal(final_events, [{ "kind": "synchronized" }], "trace final reply emits completion")
	var final_records: Array[Dictionary] = full.drain_transitions()
	context.equal(final_records.size(), 1, "trace final reply records one transition")
	if final_records.size() == 1:
		context.equal(
			final_records[0],
			{
				"action": "handle_reply",
				"token": _id(1, 16).hex_encode(),
				"disposition": "accepted",
				"state": "running",
				"remaining": 0,
				"outstanding_request_count": 0,
				"remote_connection": _id(20).hex_encode(),
				"timeout_sent": false,
				"mismatch": { },
				"elapsed_ms": -1,
			},
			"trace final reply post-transition snapshot",
		)
	options = H.Options.new()
	options.roundtrips = 2
	options.max_transitions = 3
	var multi: Endpoint = _timed_endpoint(options)
	context.equal(multi.begin(0, _id(1, 16)), H.Code.OK, "trace multi begin")
	context.equal(multi.drain_outbox().size(), 1, "trace multi initial packet")
	context.equal(multi.receive(_packet(T.Kind.SYNC_REQUEST, 90), _id(2), 1), H.Code.OK, "trace multi request answer")
	var multi_before: Dictionary = multi.status()
	context.equal(multi.receive(_packet(T.Kind.SYNC_REPLY, 1), _id(2), 2, _id(2, 16)), H.Code.BACKPRESSURE, "trace multi-reply overflow refused")
	context.equal(multi.status(), multi_before, "trace multi-reply overflow keeps status atomic")
	var preserved: Array[PackedByteArray] = multi.drain_outbox()
	context.equal(preserved.size(), 1, "trace multi-reply overflow preserves outbox")
	if preserved.size() == 1:
		context.equal(_decoded(preserved[0]).kind, T.Kind.SYNC_REPLY, "trace preserved packet is the request answer")
		context.equal(_decoded(preserved[0]).token, _id(90, 16), "trace preserved packet keeps the request token")
	context.equal(multi.drain_events().size(), 0, "trace multi-reply overflow preserves empty events")
	var multi_records: Array[Dictionary] = multi.drain_transitions()
	context.equal(multi_records.size(), 3, "trace multi-reply overflow preserves every existing record")
	if multi_records.size() == 3:
		context.equal(
			[multi_records[0].action, multi_records[1].action, multi_records[2].action],
			["begin_synchronization", "send_request", "handle_request"],
			"trace multi preserved record order",
		)
		context.equal(multi_records[2].disposition, "observed", "trace multi request disposition")
	context.equal(multi.receive(_packet(T.Kind.SYNC_REPLY, 1), _id(2), 3, _id(2, 16)), H.Code.OK, "trace multi-reply retries after drain")
	context.equal(multi.status().remaining, 1, "trace multi reply decrements once")
	context.equal(multi.status().requests_sent, 2, "trace multi reply sends follow-up")
	context.equal(multi.drain_events(), [{ "kind": "synchronizing", "total": 2, "count": 1, "total_requests_sent": 1, "elapsed_ms": 0 }], "trace multi reply progress event")
	context.equal(multi.drain_outbox().size(), 1, "trace multi reply follow-up packet")
	multi_records = multi.drain_transitions()
	context.equal(multi_records.size(), 2, "trace multi reply records both transitions")
	if multi_records.size() == 2:
		context.equal(multi_records[0].action, "handle_reply", "trace multi accepted action")
		context.equal(multi_records[0].disposition, "accepted", "trace multi accepted disposition")
		context.equal(multi_records[0].outstanding_request_count, 0, "trace multi accepted cleared live token")
		context.equal(multi_records[0].remote_connection, _id(20).hex_encode(), "trace multi accepted binds remote")
		context.equal(multi_records[1].action, "send_request", "trace multi follow-up action")
		context.equal(multi_records[1].disposition, "fresh", "trace multi follow-up disposition")
		context.equal(multi_records[1].outstanding_request_count, 1, "trace multi follow-up pending")
	options = H.Options.new()
	options.roundtrips = 2
	options.max_transitions = 2
	options.retry_interval_us = 100
	options.timeout_us = 50
	var timeout_full: Endpoint = _timed_endpoint(options)
	context.equal(timeout_full.begin(0, _id(1, 16)), H.Code.OK, "trace timeout full begin")
	context.equal(timeout_full.drain_outbox().size(), 1, "trace timeout full initial packet")
	var tf_before: Dictionary = timeout_full.status()
	context.equal(timeout_full.poll(101, _id(2, 16)), H.Code.BACKPRESSURE, "trace timeout full refuses timeout and retry")
	context.equal(timeout_full.status(), tf_before, "trace timeout full refusal keeps status atomic")
	context.equal(timeout_full.drain_outbox().size(), 0, "trace timeout full refusal queues nothing")
	context.equal(timeout_full.drain_events().size(), 0, "trace timeout full refusal emits nothing")
	context.equal(timeout_full.drain_transitions().size(), 2, "trace timeout full refusal keeps existing records")
	context.equal(timeout_full.poll(101, _id(2, 16)), H.Code.OK, "trace timeout full retries after drain")
	context.equal(timeout_full.status().timeout_sent, true, "trace timeout full retry latches timeout")
	context.equal(timeout_full.status().requests_sent, 2, "trace timeout full retry counts send")
	context.equal(timeout_full.drain_outbox().size(), 1, "trace timeout full retry queues request")
	context.equal(timeout_full.drain_events(), [{ "kind": "sync_timeout", "elapsed_ms": 0 }], "trace timeout full retry emits timeout")
	var tf_records: Array[Dictionary] = timeout_full.drain_transitions()
	context.equal(tf_records.size(), 2, "trace timeout full retry records both transitions")
	if tf_records.size() == 2:
		context.equal(tf_records[0].action, "report_timeout", "trace timeout full timeout action")
		context.equal(tf_records[0].elapsed_ms, 0, "trace timeout full timeout elapsed")
		context.equal(tf_records[0].outstanding_request_count, 1, "trace timeout full timeout outstanding")
		context.equal(tf_records[0].timeout_sent, true, "trace timeout full timeout flag")
		context.equal(tf_records[0].state, "synchronizing", "trace timeout full timeout state")
		context.equal(tf_records[1].action, "send_request", "trace timeout full retry action")
		context.equal(tf_records[1].timeout_sent, true, "trace timeout full retry sees timeout")
		context.equal(tf_records[1].outstanding_request_count, 2, "trace timeout full retry outstanding")
		context.equal(tf_records[1].elapsed_ms, -1, "trace timeout full retry elapsed sentinel")
	options = H.Options.new()
	options.roundtrips = 2
	options.max_transitions = 3
	options.retry_interval_us = 100
	options.timeout_us = 50
	var timeout_partial: Endpoint = _timed_endpoint(options)
	context.equal(timeout_partial.begin(0, _id(1, 16)), H.Code.OK, "trace timeout partial begin")
	context.equal(timeout_partial.drain_outbox().size(), 1, "trace timeout partial initial packet")
	var tp_before: Dictionary = timeout_partial.status()
	context.equal(timeout_partial.poll(101, _id(2, 16)), H.Code.BACKPRESSURE, "trace timeout partial refuses the retry")
	context.equal(timeout_partial.status().timeout_sent, true, "trace timeout partial commits the due timeout")
	context.equal(timeout_partial.status().requests_sent, tp_before.requests_sent, "trace timeout partial keeps request count")
	context.equal(timeout_partial.status().pending, tp_before.pending, "trace timeout partial keeps live tokens")
	context.equal(timeout_partial.status().last_send_us, tp_before.last_send_us, "trace timeout partial keeps send clock")
	context.equal(timeout_partial.status().state, "synchronizing", "trace timeout partial stays synchronizing")
	context.equal(timeout_partial.status().now_us, 101, "trace timeout partial commits the clock")
	context.equal(timeout_partial.drain_outbox().size(), 0, "trace timeout partial queues no retry")
	context.equal(timeout_partial.drain_events(), [{ "kind": "sync_timeout", "elapsed_ms": 0 }], "trace timeout partial emits one timeout")
	var tp_records: Array[Dictionary] = timeout_partial.drain_transitions()
	context.equal(tp_records.size(), 3, "trace timeout partial fills the queue with the timeout")
	if tp_records.size() == 3:
		context.equal(tp_records[2].action, "report_timeout", "trace timeout partial timeout action")
		context.equal(tp_records[2].timeout_sent, true, "trace timeout partial timeout flag")
		context.equal(tp_records[2].outstanding_request_count, 1, "trace timeout partial timeout outstanding")
	context.equal(timeout_partial.poll(102, _id(2, 16)), H.Code.OK, "trace timeout partial retry after diagnostic drain")
	context.equal(timeout_partial.status().requests_sent, 2, "trace timeout partial retry counts send")
	context.equal(timeout_partial.status().last_send_us, 102, "trace timeout partial retry moves send clock")
	context.equal(timeout_partial.drain_events().size(), 0, "trace timeout partial retry emits no timeout")
	context.equal(timeout_partial.drain_outbox().size(), 1, "trace timeout partial retry queues request")
	var tp_retry_records: Array[Dictionary] = timeout_partial.drain_transitions()
	context.equal(tp_retry_records.size(), 1, "trace timeout partial retry records one send")
	if tp_retry_records.size() == 1:
		context.equal(tp_retry_records[0].action, "send_request", "trace timeout partial retry action")
		context.equal(tp_retry_records[0].timeout_sent, true, "trace timeout partial retry sees timeout")
		context.equal(tp_retry_records[0].outstanding_request_count, 2, "trace timeout partial retry outstanding")
	options = H.Options.new()
	options.roundtrips = 2
	options.max_transitions = 3
	options.max_pending_tokens = 1
	options.retry_interval_us = 100
	options.timeout_us = 50
	var timeout_token: Endpoint = _timed_endpoint(options)
	context.equal(timeout_token.begin(0, _id(1, 16)), H.Code.OK, "trace timeout token begin")
	context.equal(timeout_token.drain_outbox().size(), 1, "trace timeout token initial packet")
	context.equal(timeout_token.poll(101, _id(2, 16)), H.Code.BACKPRESSURE, "trace timeout token refuses the retry")
	context.equal(timeout_token.status().timeout_sent, true, "trace timeout token commits the due timeout")
	context.equal(timeout_token.status().requests_sent, 1, "trace timeout token keeps request count")
	context.equal(timeout_token.status().pending.size(), 1, "trace timeout token keeps live tokens")
	context.equal(timeout_token.status().last_send_us, 0, "trace timeout token keeps send clock")
	context.equal(timeout_token.drain_outbox().size(), 0, "trace timeout token queues no retry")
	context.equal(timeout_token.drain_events(), [{ "kind": "sync_timeout", "elapsed_ms": 0 }], "trace timeout token emits one timeout")
	var token_records: Array[Dictionary] = timeout_token.drain_transitions()
	context.equal(token_records.size(), 3, "trace timeout token fills the queue with the timeout")
	if token_records.size() == 3:
		context.equal(token_records[2].action, "report_timeout", "trace timeout token timeout action")
		context.equal(token_records[2].timeout_sent, true, "trace timeout token timeout flag")
	context.equal(timeout_token.poll(102, _id(2, 16)), H.Code.BACKPRESSURE, "trace timeout token still refuses retry")
	context.equal(timeout_token.drain_outbox().size(), 0, "trace timeout token still queues nothing")
	context.equal(timeout_token.drain_events().size(), 0, "trace timeout token does not repeat timeout")
	context.equal(timeout_token.drain_transitions().size(), 0, "trace timeout token refusal records nothing")
	options = H.Options.new()
	options.roundtrips = 1
	options.max_transitions = 3
	var mismatched: Endpoint = _timed_endpoint(options)
	context.equal(mismatched.begin(0, _id(1, 16)), H.Code.OK, "trace mismatch begin")
	mismatched.drain_outbox()
	mismatched.drain_transitions()
	context.equal(mismatched.receive(_packet(T.Kind.SYNC_REPLY, 1, { "fps": 30 }), _id(2), 1), H.Code.OK, "trace mismatch reply")
	var queued_record: Dictionary = mismatched._transitions[0]
	mismatched._state.mismatch.ours = 2
	context.equal(queued_record.mismatch, { "field": "fps", "ours": 60, "theirs": 30 }, "trace mismatch snapshot detached from live state")
	var mismatch_records: Array[Dictionary] = mismatched.drain_transitions()
	context.equal(mismatch_records.size(), 1, "trace mismatch reply records one transition")
	if mismatch_records.size() == 1:
		context.equal(
			mismatch_records[0],
			{
				"action": "handle_reply",
				"token": _id(1, 16).hex_encode(),
				"disposition": "incompatible",
				"state": "synchronizing",
				"remaining": 1,
				"outstanding_request_count": 0,
				"remote_connection": "",
				"timeout_sent": false,
				"mismatch": { "field": "fps", "ours": 60, "theirs": 30 },
				"elapsed_ms": -1,
			},
			"trace mismatch post-transition snapshot",
		)
		var queued_copy: Dictionary = queued_record.duplicate(true)
		mismatch_records[0].mismatch["ours"] = 1
		mismatch_records[0].action = "mutated"
		context.equal(queued_record, queued_copy, "trace drain returns an owned mismatch copy")
	context.equal(mismatched.status().mismatch, { "field": "fps", "ours": 2, "theirs": 30 }, "trace mismatch mutation leaves live status separate")
	context.state(0, JSON.stringify(timeout_token.status()).to_utf8_buffer())


# Value: protects=transition schema and dispositions; fails_when=classification or snapshot drifts; why_new=only accepted snapshots were pinned; seam=none
func _trace_schema(context: RefCounted) -> void:
	var options: H.Options = H.Options.new()
	options.roundtrips = 1
	var endpoint: Endpoint = _endpoint(options)
	context.equal(endpoint.begin(0, _id(1, 16)), H.Code.OK, "schema begin")
	endpoint.drain_outbox()
	var records: Array[Dictionary] = endpoint.drain_transitions()
	context.equal(records.size(), 2, "schema begin record count")
	if records.size() == 2:
		context.equal(records[0], _record("begin_synchronization", "", "", "synchronizing", 1, 0, "", false, { }, -1), "schema begin snapshot")
		context.equal(records[1], _record("send_request", _id(1, 16).hex_encode(), "fresh", "synchronizing", 1, 1, "", false, { }, -1), "schema initial send snapshot")
	_assert_transitions(context, records, "schema begin")
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REPLY, 9), _id(2), 1), H.Code.OK, "schema unknown reply")
	records = endpoint.drain_transitions()
	context.equal(records.size(), 1, "schema unknown reply record count")
	if records.size() == 1:
		context.equal(records[0], _record("handle_reply", _id(9, 16).hex_encode(), "unknown", "synchronizing", 1, 1, "", false, { }, -1), "schema unknown reply snapshot")
	_assert_transitions(context, records, "schema unknown reply")
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REPLY, 1, { "fps": 30 }), _id(2), 2), H.Code.OK, "schema incompatible reply")
	records = endpoint.drain_transitions()
	context.equal(records.size(), 1, "schema incompatible reply record count")
	if records.size() == 1:
		context.equal(
			records[0],
			_record("handle_reply", _id(1, 16).hex_encode(), "incompatible", "synchronizing", 1, 0, "", false, { "field": "fps", "ours": 60, "theirs": 30 }, -1),
			"schema incompatible reply snapshot",
		)
	_assert_transitions(context, records, "schema incompatible reply")
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REPLY, 2), _id(2), 3), H.Code.OK, "schema already-incompatible reply")
	records = endpoint.drain_transitions()
	context.equal(records.size(), 1, "schema already-incompatible reply record count")
	if records.size() == 1:
		context.equal(
			records[0],
			_record("handle_reply", _id(2, 16).hex_encode(), "already_incompatible", "synchronizing", 1, 0, "", false, { "field": "fps", "ours": 60, "theirs": 30 }, -1),
			"schema already-incompatible reply snapshot",
		)
	_assert_transitions(context, records, "schema already-incompatible reply")
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REQUEST, 90), _id(2), 4), H.Code.OK, "schema already-incompatible request")
	records = endpoint.drain_transitions()
	context.equal(records.size(), 1, "schema already-incompatible request record count")
	if records.size() == 1:
		context.equal(
			records[0],
			_record("handle_request", _id(90, 16).hex_encode(), "already_incompatible", "synchronizing", 1, 0, "", false, { "field": "fps", "ours": 60, "theirs": 30 }, -1),
			"schema already-incompatible request snapshot",
		)
	_assert_transitions(context, records, "schema already-incompatible request")
	context.equal(endpoint.drain_outbox().size(), 1, "schema already-incompatible request answers")
	var request_options: H.Options = H.Options.new()
	var request_endpoint: Endpoint = _endpoint(request_options)
	context.equal(request_endpoint.begin(0, _id(1, 16)), H.Code.OK, "schema request begin")
	request_endpoint.drain_outbox()
	request_endpoint.drain_transitions()
	context.equal(request_endpoint.receive(_packet(T.Kind.SYNC_REQUEST, 90), _id(2), 1), H.Code.OK, "schema observed request")
	records = request_endpoint.drain_transitions()
	context.equal(records.size(), 1, "schema observed request record count")
	if records.size() == 1:
		context.equal(records[0], _record("handle_request", _id(90, 16).hex_encode(), "observed", "synchronizing", 5, 1, "", false, { }, -1), "schema observed request snapshot")
	_assert_transitions(context, records, "schema observed request")
	context.equal(request_endpoint.drain_outbox().size(), 1, "schema observed request answers")
	context.equal(request_endpoint.receive(_packet(T.Kind.SYNC_REQUEST, 91, { "fps": 30 }), _id(2), 2), H.Code.OK, "schema incompatible request")
	records = request_endpoint.drain_transitions()
	context.equal(records.size(), 1, "schema incompatible request record count")
	if records.size() == 1:
		context.equal(
			records[0],
			_record("handle_request", _id(91, 16).hex_encode(), "incompatible", "synchronizing", 5, 1, "", false, { "field": "fps", "ours": 60, "theirs": 30 }, -1),
			"schema incompatible request snapshot",
		)
	_assert_transitions(context, records, "schema incompatible request")
	context.equal(request_endpoint.drain_outbox().size(), 1, "schema incompatible request answers")
	context.equal(request_endpoint.receive(_packet(T.Kind.SYNC_REPLY, 1), _id(2), 3), H.Code.OK, "schema live already-incompatible reply")
	records = request_endpoint.drain_transitions()
	context.equal(records.size(), 1, "schema live already-incompatible reply record count")
	if records.size() == 1:
		context.equal(
			records[0],
			_record("handle_reply", _id(1, 16).hex_encode(), "already_incompatible", "synchronizing", 5, 1, "", false, { "field": "fps", "ours": 60, "theirs": 30 }, -1),
			"schema live already-incompatible reply snapshot",
		)
	_assert_transitions(context, records, "schema live already-incompatible reply")
	context.equal(request_endpoint.status().pending.size(), 1, "schema live already-incompatible reply keeps the live token")
	context.equal(request_endpoint.status().consumed.size(), 0, "schema live already-incompatible reply consumes nothing")
	context.equal(request_endpoint.status().remaining, 5, "schema live already-incompatible reply decrements nothing")
	context.equal(request_endpoint.receive(_packet(T.Kind.SYNC_REQUEST, 92), _id(2), 4), H.Code.OK, "schema later request")
	records = request_endpoint.drain_transitions()
	context.equal(records.size(), 1, "schema later request record count")
	if records.size() == 1:
		context.equal(
			records[0],
			_record("handle_request", _id(92, 16).hex_encode(), "already_incompatible", "synchronizing", 5, 1, "", false, { "field": "fps", "ours": 60, "theirs": 30 }, -1),
			"schema later request snapshot",
		)
	_assert_transitions(context, records, "schema later request")
	request_endpoint.drain_outbox()
	var live_options: H.Options = H.Options.new()
	live_options.roundtrips = 2
	var live: Endpoint = _endpoint(live_options)
	context.equal(live.begin(0, _id(1, 16)), H.Code.OK, "schema live begin")
	live.drain_outbox()
	live.drain_transitions()
	context.equal(live.receive(_packet(T.Kind.SYNC_REPLY, 1), _id(2), 1, _id(2, 16)), H.Code.OK, "schema first accepted reply")
	records = live.drain_transitions()
	context.equal(records.size(), 2, "schema first accepted reply record count")
	if records.size() == 2:
		context.equal(
			records[0],
			_record("handle_reply", _id(1, 16).hex_encode(), "accepted", "synchronizing", 1, 0, _id(20).hex_encode(), false, { }, -1),
			"schema accepted reply snapshot",
		)
		context.equal(
			records[1],
			_record("send_request", _id(2, 16).hex_encode(), "fresh", "synchronizing", 1, 1, _id(20).hex_encode(), false, { }, -1),
			"schema accepted follow-up snapshot",
		)
	_assert_transitions(context, records, "schema first accepted reply")
	live.drain_outbox()
	context.equal(live.receive(_packet(T.Kind.SYNC_REPLY, 1), _id(2), 2), H.Code.OK, "schema duplicate reply")
	records = live.drain_transitions()
	context.equal(records.size(), 1, "schema duplicate reply record count")
	if records.size() == 1:
		context.equal(
			records[0],
			_record("handle_reply", _id(1, 16).hex_encode(), "duplicate", "synchronizing", 1, 1, _id(20).hex_encode(), false, { }, -1),
			"schema duplicate reply snapshot",
		)
	_assert_transitions(context, records, "schema duplicate reply")
	context.equal(live.receive(_packet(T.Kind.SYNC_REPLY, 7), _id(2), 3), H.Code.OK, "schema bound unknown reply")
	records = live.drain_transitions()
	context.equal(records.size(), 1, "schema bound unknown reply record count")
	if records.size() == 1:
		context.equal(
			records[0],
			_record("handle_reply", _id(7, 16).hex_encode(), "unknown", "synchronizing", 1, 1, _id(20).hex_encode(), false, { }, -1),
			"schema bound unknown reply snapshot",
		)
	_assert_transitions(context, records, "schema bound unknown reply")
	context.equal(live.receive(_packet(T.Kind.SYNC_REPLY, 2), _id(2), 4), H.Code.OK, "schema final accepted reply")
	records = live.drain_transitions()
	context.equal(records.size(), 1, "schema final accepted reply record count")
	if records.size() == 1:
		context.equal(
			records[0],
			_record("handle_reply", _id(2, 16).hex_encode(), "accepted", "running", 0, 0, _id(20).hex_encode(), false, { }, -1),
			"schema final accepted reply snapshot",
		)
	_assert_transitions(context, records, "schema final accepted reply")
	context.equal(live.receive(_packet(T.Kind.SYNC_REPLY, 3), _id(2), 5), H.Code.OK, "schema running reply")
	records = live.drain_transitions()
	context.equal(records.size(), 1, "schema running reply record count")
	if records.size() == 1:
		context.equal(
			records[0],
			_record("handle_reply", _id(3, 16).hex_encode(), "not_synchronizing", "running", 0, 0, _id(20).hex_encode(), false, { }, -1),
			"schema running reply snapshot",
		)
	_assert_transitions(context, records, "schema running reply")
	context.equal(live.receive(_packet(T.Kind.SYNC_REQUEST, 91), _id(2), 6), H.Code.OK, "schema running request")
	records = live.drain_transitions()
	context.equal(records.size(), 1, "schema running request record count")
	if records.size() == 1:
		context.equal(
			records[0],
			_record("handle_request", _id(91, 16).hex_encode(), "answered_only", "running", 0, 0, _id(20).hex_encode(), false, { }, -1),
			"schema running request snapshot",
		)
	_assert_transitions(context, records, "schema running request")
	live.drain_outbox()
	var collision_options: H.Options = H.Options.new()
	collision_options.roundtrips = 2
	var collision: Endpoint = _endpoint(collision_options)
	context.equal(collision.begin(0, _id(1, 16)), H.Code.OK, "schema collision begin")
	collision.drain_outbox()
	collision.drain_transitions()
	context.equal(collision.poll(201, _id(1, 16)), H.Code.OK, "schema collision retry")
	records = collision.drain_transitions()
	context.equal(records.size(), 1, "schema collision retry record count")
	if records.size() == 1:
		context.equal(records[0], _record("send_request", _id(1, 16).hex_encode(), "collision", "synchronizing", 2, 1, "", false, { }, -1), "schema collision retry snapshot")
	_assert_transitions(context, records, "schema collision retry")
	collision.drain_outbox()
	context.equal(collision.receive(_packet(T.Kind.SYNC_REPLY, 1), _id(2), 202, _id(2, 16)), H.Code.OK, "schema collision reply")
	records = collision.drain_transitions()
	context.equal(records.size(), 2, "schema collision reply record count")
	if records.size() == 2:
		context.equal(
			records[0],
			_record("handle_reply", _id(1, 16).hex_encode(), "accepted", "synchronizing", 1, 0, _id(20).hex_encode(), false, { }, -1),
			"schema collision reply snapshot",
		)
		context.equal(
			records[1],
			_record("send_request", _id(2, 16).hex_encode(), "fresh", "synchronizing", 1, 1, _id(20).hex_encode(), false, { }, -1),
			"schema collision follow-up snapshot",
		)
	_assert_transitions(context, records, "schema collision reply")
	context.equal(collision.receive(_packet(T.Kind.SYNC_REPLY, 1), _id(2), 203), H.Code.OK, "schema collision echo")
	records = collision.drain_transitions()
	context.equal(records.size(), 1, "schema collision echo record count")
	if records.size() == 1:
		context.equal(
			records[0],
			_record("handle_reply", _id(1, 16).hex_encode(), "duplicate", "synchronizing", 1, 1, _id(20).hex_encode(), false, { }, -1),
			"schema collision echo snapshot",
		)
	_assert_transitions(context, records, "schema collision echo")
	var timeout_options: H.Options = H.Options.new()
	timeout_options.roundtrips = 2
	timeout_options.timeout_us = 1500
	var timeout: Endpoint = _endpoint(timeout_options)
	context.equal(timeout.begin(0, _id(1, 16)), H.Code.OK, "schema timeout begin")
	timeout.drain_outbox()
	timeout.drain_transitions()
	context.equal(timeout.receive(_packet(T.Kind.SYNC_REQUEST, 90), _id(2), 1000), H.Code.OK, "schema timeout clock request")
	context.equal(timeout.drain_outbox().size(), 1, "schema timeout clock request answers")
	timeout.drain_transitions()
	context.equal(timeout.poll(2001, _id(3, 16)), H.Code.OK, "schema timeout poll")
	records = timeout.drain_transitions()
	context.equal(records.size(), 2, "schema timeout record count")
	if records.size() == 2:
		context.equal(records[0], _record("report_timeout", "", "", "synchronizing", 2, 1, "", true, { }, 2), "schema timeout snapshot")
		context.equal(records[1], _record("send_request", _id(3, 16).hex_encode(), "fresh", "synchronizing", 2, 2, "", true, { }, -1), "schema timeout retry snapshot")
	_assert_transitions(context, records, "schema timeout")
	context.equal(timeout.poll(2001, _id(4, 16)), H.Code.OK, "schema silent poll")
	context.equal(timeout.drain_transitions().size(), 0, "schema silent poll records nothing")
	timeout.drain_outbox()
	timeout_options = H.Options.new()
	timeout_options.roundtrips = 2
	timeout_options.retry_interval_us = 100
	timeout_options.timeout_us = 1500
	timeout_options.max_transitions = 4
	var pressured: Endpoint = _timed_endpoint(timeout_options)
	context.equal(pressured.begin(0, _id(1, 16)), H.Code.OK, "schema pressured timeout begin")
	pressured.drain_outbox()
	context.equal(pressured.receive(_packet(T.Kind.SYNC_REQUEST, 90), _id(2), 1000), H.Code.OK, "schema pressured timeout clock request")
	pressured.drain_outbox()
	context.equal(pressured.poll(2001, _id(2, 16)), H.Code.BACKPRESSURE, "schema pressured timeout refuses the retry")
	records = pressured.drain_transitions()
	context.equal(records.size(), 4, "schema pressured timeout record count")
	if records.size() == 4:
		context.equal(records[3], _record("report_timeout", "", "", "synchronizing", 2, 1, "", true, { }, 2), "schema pressured timeout snapshot")
	_assert_transitions(context, records, "schema pressured timeout")
	context.equal(pressured.status().timeout_sent, true, "schema pressured timeout latches the timeout")
	context.equal(pressured.status().pending.size(), 1, "schema pressured timeout keeps the live token")
	context.equal(pressured.status().requests_sent, 1, "schema pressured timeout keeps the request count")
	pressured.drain_outbox()
	pressured.drain_events()


func _record(
	action: String,
	token: String,
	disposition: String,
	state_name: String,
	remaining: int,
	outstanding: int,
	remote: String,
	timeout_sent: bool,
	mismatch: Dictionary,
	elapsed_ms: int,
) -> Dictionary:
	return {
		"action": action,
		"token": token,
		"disposition": disposition,
		"state": state_name,
		"remaining": remaining,
		"outstanding_request_count": outstanding,
		"remote_connection": remote,
		"timeout_sent": timeout_sent,
		"mismatch": mismatch,
		"elapsed_ms": elapsed_ms,
	}


func _assert_transitions(context: RefCounted, records: Array[Dictionary], label: String) -> void:
	for index: int in range(records.size()):
		_assert_transition(context, records[index], "%s record %d" % [label, index])


func _assert_transition(context: RefCounted, record: Dictionary, label: String) -> void:
	var fields: Array = record.keys()
	fields.sort()
	context.equal(
		fields,
		["action", "disposition", "elapsed_ms", "mismatch", "outstanding_request_count", "remaining", "remote_connection", "state", "timeout_sent", "token"],
		label + " field names",
	)
	context.equal(typeof(record.action), TYPE_STRING, label + " action type")
	context.equal(typeof(record.token), TYPE_STRING, label + " token type")
	context.equal(typeof(record.disposition), TYPE_STRING, label + " disposition type")
	context.equal(typeof(record.state), TYPE_STRING, label + " state type")
	context.equal(typeof(record.remaining), TYPE_INT, label + " remaining type")
	context.equal(typeof(record.outstanding_request_count), TYPE_INT, label + " outstanding type")
	context.equal(typeof(record.remote_connection), TYPE_STRING, label + " connection type")
	context.equal(typeof(record.timeout_sent), TYPE_BOOL, label + " timeout type")
	context.equal(typeof(record.mismatch), TYPE_DICTIONARY, label + " mismatch type")
	context.equal(typeof(record.elapsed_ms), TYPE_INT, label + " elapsed type")
	context.equal(record.action in ["begin_synchronization", "send_request", "handle_request", "handle_reply", "report_timeout"], true, label + " action domain")
	context.equal(record.disposition in _trace_dispositions(record.action), true, label + " disposition domain")
	context.equal(record.state in ["synchronizing", "running"], true, label + " state domain")
	context.equal(record.token.is_empty() or _lower_hex(record.token, 32), true, label + " token representation")
	context.equal(record.remote_connection.is_empty() or _lower_hex(record.remote_connection, 16), true, label + " connection representation")
	context.equal(record.remaining >= 0 and record.remaining <= 128, true, label + " remaining bound")
	context.equal(record.outstanding_request_count >= 0, true, label + " outstanding bound")
	var mismatch_shape: bool = record.mismatch.is_empty()
	if not mismatch_shape:
		var keys: Array = record.mismatch.keys()
		keys.sort()
		mismatch_shape = keys == ["field", "ours", "theirs"]
	context.equal(mismatch_shape, true, label + " mismatch shape")
	if record.action == "report_timeout":
		context.equal(record.elapsed_ms >= 0, true, label + " timeout elapsed")
	else:
		context.equal(record.elapsed_ms, -1, label + " elapsed sentinel")
	context.equal(record.has("local_config") or record.has("remote_config"), false, label + " configuration snapshot absence")


func _trace_dispositions(action: String) -> PackedStringArray:
	match action:
		"send_request":
			return PackedStringArray(["fresh", "collision"])
		"handle_request":
			return PackedStringArray(["observed", "incompatible", "already_incompatible", "answered_only"])
		"handle_reply":
			return PackedStringArray(["accepted", "incompatible", "duplicate", "unknown", "not_synchronizing", "already_incompatible"])
		_:
			return PackedStringArray([""])


func _lower_hex(text: String, width: int) -> bool:
	if text.length() != width:
		return false
	for index: int in range(text.length()):
		if not "0123456789abcdef".contains(text[index]):
			return false
	return true


func _identity(context: RefCounted) -> void:
	var endpoint: Endpoint = _endpoint()
	endpoint.begin(0, _id(1, 16))
	var before: Dictionary = endpoint.status()
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REPLY, 1), _id(3), 1), H.Code.WRONG_SOURCE, "transport source")
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REPLY, 1, { "session_id": _id(8, 16) }), _id(2), 1), H.Code.WRONG_SOURCE, "session source")
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REPLY, 1, { "sender_id": _id(3) }), _id(2), 1), H.Code.WRONG_SOURCE, "header source")
	context.equal(endpoint.receive(PackedByteArray([1]), _id(2), 1), H.Code.INVALID_PACKET, "malformed")
	context.equal(endpoint.receive(_packet(T.Kind.KEEP_ALIVE, 1), _id(2), 1), H.Code.UNSUPPORTED_KIND, "handshake scope")
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REPLY, 1, { }, 0), _id(2), 1), H.Code.WRONG_CONNECTION, "zero era")
	context.equal(endpoint.status(), before, "all hostile atomic")
	endpoint.receive(_packet(T.Kind.SYNC_REPLY, 1), _id(2), 1, _id(2, 16))
	before = endpoint.status()
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REPLY, 2, { }, 21), _id(2), 2), H.Code.WRONG_CONNECTION, "bound era")
	context.equal(endpoint.status(), before, "era rejection atomic")


func _backpressure(context: RefCounted) -> void:
	var invalid: H.Options = H.Options.new()
	invalid.max_transitions = 1
	context.equal(Endpoint.new().configure(_message(), _id(2), invalid), H.Code.INVALID_ARGUMENT, "begin requires two transition slots")
	invalid.max_transitions = 2
	invalid.max_consumed_tokens = invalid.roundtrips - 1
	context.equal(Endpoint.new().configure(_message(), _id(2), invalid), H.Code.INVALID_ARGUMENT, "history must hold all roundtrips")
	var minimum: H.Options = H.Options.new()
	minimum.roundtrips = 128
	minimum.max_consumed_tokens = 128
	minimum.max_pending_tokens = 1
	minimum.max_transitions = 2
	minimum.max_events = 1
	minimum.max_outbox = 1
	var bounded: Endpoint = _endpoint(minimum)
	context.equal(bounded.begin(0, _id(1, 16)), H.Code.OK, "max rounds starts with smallest coherent queues")
	for token: int in range(1, 129):
		bounded.drain_outbox()
		bounded.drain_events()
		bounded.drain_transitions()
		context.equal(bounded.receive(_packet(T.Kind.SYNC_REPLY, token), _id(2), token, _id(token + 1, 16)), H.Code.OK, "max rounds progresses after drains")
	context.equal(bounded.status().state, "running", "max rounds completes")
	context.equal(bounded.status().consumed.size(), 128, "minimum history holds every accepted token")
	for bound: String in ["max_pending_tokens", "max_outbox", "max_events", "max_transitions"]:
		var options: H.Options = H.Options.new()
		options.set(bound, 1 if bound != "max_transitions" else 2)
		var endpoint: Endpoint = _endpoint(options)
		context.equal(endpoint.begin(0, _id(1, 16)), H.Code.OK, "bounded start")
		if bound == "max_pending_tokens":
			var before: Dictionary = endpoint.status()
			context.equal(endpoint.poll(201, _id(2, 16)), H.Code.BACKPRESSURE, "pending capacity")
			context.equal(endpoint.status(), before, "pending atomic")
			continue
		if bound not in ["max_outbox", "max_transitions"]:
			endpoint.drain_outbox()
			endpoint.drain_transitions()
			endpoint.receive(_packet(T.Kind.SYNC_REPLY, 1), _id(2), 1, _id(2, 16))
			endpoint.drain_outbox()
			endpoint.drain_transitions()
		var before: Dictionary = endpoint.status()
		context.equal(
			endpoint.receive(_packet(T.Kind.SYNC_REPLY, 1 if bound in ["max_outbox", "max_transitions"] else 2), _id(2), 2, _id(3, 16)),
			H.Code.BACKPRESSURE,
			"queue bound %s" % bound,
		)
		context.equal(endpoint.status(), before, "all state atomic %s" % bound)
	var options: H.Options = H.Options.new()
	options.max_outbox = 1
	var endpoint: Endpoint = _endpoint(options)
	endpoint.begin(0, _id(1, 16))
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REQUEST, 9, { "fps": 30 }), _id(2), 1), H.Code.BACKPRESSURE, "reply blocked before failure")
	context.equal(endpoint.status().mismatch, { }, "no premature terminal state")
	endpoint.drain_outbox()
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REQUEST, 9, { "fps": 30 }), _id(2), 1), H.Code.OK, "retry same request after drain")
	context.equal(endpoint.status().mismatch.field, "fps", "terminal with reply queued")


# Value: protects=deadline diagnostics under retry pressure; fails_when=atomic send refusal also rolls back expiry; why_new=timeout and capacity were tested separately
func _timeout_pressure(context: RefCounted) -> void:
	for bound: String in ["max_pending_tokens", "max_outbox"]:
		var options: H.Options = H.Options.new()
		options.set(bound, 1)
		options.timeout_us = 1000
		var endpoint: Endpoint = _endpoint(options)
		context.equal(endpoint.begin(0, _id(1, 16)), H.Code.OK, "begin bounded handshake")
		endpoint.drain_events()
		endpoint.drain_transitions()
		context.equal(endpoint.poll(1000, _id(2, 16)), H.Code.BACKPRESSURE, "exact deadline still retries")
		context.equal(endpoint.drain_events().is_empty(), true, "strict deadline does not expire early")
		var before: Dictionary = endpoint.status()
		context.equal(endpoint.poll(1001, PackedByteArray()), H.Code.INVALID_ARGUMENT, "invalid callback token remains refused")
		context.equal(endpoint.status(), before, "invalid callback keeps atomic state")
		context.equal(endpoint.poll(1001, _id(2, 16)), H.Code.BACKPRESSURE, "retry refusal remains observable")
		var events: Array[Dictionary] = endpoint.drain_events()
		context.equal(events.size(), 1, "exactly one due timeout survives retry pressure")
		if not events.is_empty():
			context.equal(events[0].kind, "sync_timeout", "timeout diagnostic retained")
		context.equal(endpoint.status().timeout_sent, true, "timeout committed without publishing a retry")
		context.equal(endpoint.status().requests_sent, before.requests_sent, "unsent request never enters state")
		context.equal(endpoint.status().pending, before.pending, "unsent token never enters history")
		context.equal(endpoint.poll(2002, _id(3, 16)), H.Code.BACKPRESSURE, "later pressure still refuses")
		context.equal(endpoint.drain_events().is_empty(), true, "timeout never duplicates")


func _ownership(context: RefCounted) -> void:
	var oversized: T.Message = _message()
	oversized.config.roster = []
	for index: int in range(100000):
		var identity: PackedByteArray = _id(1)
		identity.encode_u32(0, index + 1)
		oversized.config.roster.append(identity)
	var counted: CountingEndpoint = CountingEndpoint.new()
	context.equal(counted.configure(oversized, _id(2), H.Options.new()), H.Code.INVALID_ARGUMENT, "oversized roster rejected")
	context.equal(counted.identity_checks <= 4, true, "oversized roster rejected before proportional validation (%d checks)" % counted.identity_checks)
	context.equal(counted.status(), { }, "oversized roster never publishes state")
	var local: T.Message = _message()
	var remote: PackedByteArray = _id(2)
	var options: H.Options = H.Options.new()
	var endpoint: Endpoint = Endpoint.new()
	context.equal(endpoint.configure(local, remote, options), H.Code.OK, "configure")
	local.config.fps = 30
	local.config.roster[0][0] = 5
	remote[0] = 6
	options.roundtrips = 1
	var token: PackedByteArray = _id(1, 16)
	context.equal(endpoint.begin(0, token), H.Code.OK, "frozen inputs")
	token[0] = 3
	var outgoing: T.Message = Codec.decode(endpoint.drain_outbox()[0], T.Limits.new()).message
	context.equal(outgoing.config.fps, 60, "config copied")
	context.equal(outgoing.token, _id(1, 16), "token copied")
	context.equal(endpoint.receive(_packet(T.Kind.SYNC_REPLY, 1), _id(2), 1, _id(2, 16)), H.Code.OK, "owned remote")
	var status: Dictionary = endpoint.status()
	status.pending.clear()
	status.remaining = 0
	context.equal(endpoint.status().remaining, 4, "status owned")
	context.equal(endpoint.status().pending.size(), 1, "pending owned")
	context.equal(endpoint.configure(_message(), _id(2), H.Options.new()), H.Code.WRONG_STATE, "one shot")
	for bad: Variant in [null, 1, { }]:
		context.equal(Endpoint.new().configure(bad, _id(2), H.Options.new()), H.Code.INVALID_ARGUMENT, "type gate")
	local = _message()
	local.config.roster = [_id(1), _id(1)]
	context.equal(Endpoint.new().configure(local, _id(2), H.Options.new()), H.Code.INVALID_ARGUMENT, "remote absent in repeated roster")
	local.config.player_count = 3
	local.config.roster = [_id(1), _id(1), _id(2)]
	context.equal(Endpoint.new().configure(local, _id(2), H.Options.new()), H.Code.OK, "repeated endpoint ownership")
	local.config.player_count = 2
	local.config.roster = [_id(1), _id(3)]
	context.equal(Endpoint.new().configure(local, _id(2), H.Options.new()), H.Code.INVALID_ARGUMENT, "remote absent")


func _byte_pattern(width: int, index: int, value: int = 1) -> PackedByteArray:
	var bytes: PackedByteArray = PackedByteArray()
	bytes.resize(width)
	if index >= 0 and index < width:
		bytes[index] = value
	return bytes


func _identity_copy(changes: Dictionary) -> T.Message:
	var local: T.Message = _message()
	for field: String in changes:
		if field == "roster":
			var roster: Array[PackedByteArray] = []
			for identity: PackedByteArray in changes[field]:
				roster.append(identity)
			local.config.roster = roster
		elif field == "player_count":
			local.config.player_count = changes[field]
		else:
			local.set(field, changes[field])
	return local


func _assert_identity_refused(context: RefCounted, local: T.Message, remote: PackedByteArray, label: String) -> void:
	var endpoint: Endpoint = Endpoint.new()
	var code: int = endpoint.configure(local, remote, H.Options.new())
	context.equal(code, H.Code.INVALID_ARGUMENT, label)
	if code != H.Code.INVALID_ARGUMENT:
		return
	context.equal(endpoint.status(), { }, label + " leaves no state")
	context.equal(endpoint.configure(_message(), _id(2), H.Options.new()), H.Code.OK, label + " does not latch")


func _assert_identity_accepted(context: RefCounted, local: T.Message, remote: PackedByteArray, label: String) -> void:
	var endpoint: Endpoint = Endpoint.new()
	context.equal(endpoint.configure(local, remote, H.Options.new()), H.Code.OK, label)
	context.equal(endpoint.status().get("state", "missing"), "initializing", label + " publishes initialization")


# Value: protects=caller identity construction and the configure latch; fails_when=zero, wrong-width,
# absent or equal identities publish state, a refusal latches, or accepted identity bytes are not preserved;
# why_new=ownership covers one-shot, copy and oversized-roster checks and identity covers receive checks,
# not the configure identity matrix or its non-latching refusals; seam=none
# Pinned-only contract, cited in docs rather than asserted locally: src/lib.rs:310-312 accepts a
# connection id only when it is nonzero and its low 16 bits are nonzero; src/network/protocol/mod.rs:645-652
# draws until that predicate holds, consuming rejected candidates; :639-643 equality compares only the peer
# address. Connection-id tests :9332-9419 cover the draw, seeds and no-seed fallback, :9857-9873 checks 100
# seeds, and properties :11405-11449 repeat shape and determinism.
# Local divergence: identities are caller-owned byte strings, no RNG is drawn, no seed reproduces them, and
# there is no endpoint value equality. Any nonzero byte position is accepted, including a zero low 16 bits.
func _identity_preflight(context: RefCounted) -> void:
	var base: Endpoint = Endpoint.new()
	context.equal(base.configure(_message(), _id(2), H.Options.new()), H.Code.OK, "base identities configure")
	context.equal(base.status().get("state", "missing"), "initializing", "base identities publish initialization")
	var zero_eight: PackedByteArray = _byte_pattern(8, -1)
	var zero_sixteen: PackedByteArray = _byte_pattern(16, -1)
	var refusals: Array = [
		["remote sender zero", { }, zero_eight],
		["remote sender seven bytes", { }, _byte_pattern(7, 0)],
		["remote sender nine bytes", { }, _byte_pattern(9, 0)],
		["local sender zero", { "sender_id": zero_eight }, _id(2)],
		["local sender seven bytes", { "sender_id": _byte_pattern(7, 0) }, _id(2)],
		["local sender nine bytes", { "sender_id": _byte_pattern(9, 0) }, _id(2)],
		["session zero", { "session_id": zero_sixteen }, _id(2)],
		["session fifteen bytes", { "session_id": _byte_pattern(15, 0) }, _id(2)],
		["session seventeen bytes", { "session_id": _byte_pattern(17, 0) }, _id(2)],
		["connection zero", { "connection_id": zero_eight }, _id(2)],
		["connection seven bytes", { "connection_id": _byte_pattern(7, 0) }, _id(2)],
		["connection nine bytes", { "connection_id": _byte_pattern(9, 0) }, _id(2)],
		["sender equals remote", { "sender_id": _id(2) }, _id(2)],
		["reply kind refused", { "kind": T.Kind.SYNC_REPLY }, _id(2)],
		["keepalive kind refused", { "kind": T.Kind.KEEP_ALIVE }, _id(2)],
		["compatibility zero", { "min_compat_version": 0 }, _id(2)],
		["compatibility two", { "min_compat_version": 2 }, _id(2)],
		["feature bit two", { "features": 4 }, _id(2)],
		["feature high bit", { "features": T.FEATURE_HISTORY_DROP | 0x80000000 }, _id(2)],
		["roster zero identity beside both senders", { "player_count": 3, "roster": [_id(1), _id(2), zero_eight] }, _id(2)],
		["roster seven-byte identity", { "player_count": 3, "roster": [_id(1), _id(2), _byte_pattern(7, 3)] }, _id(2)],
		["roster nine-byte identity", { "player_count": 3, "roster": [_id(1), _id(2), _byte_pattern(9, 3)] }, _id(2)],
		["roster missing local sender", { "roster": [_id(3), _id(2)] }, _id(2)],
		["roster missing remote sender", { "roster": [_id(1), _id(3)] }, _id(2)],
	]
	for row: Array in refusals:
		_assert_identity_refused(context, _identity_copy(row[1]), row[2], row[0])
	var local_last: PackedByteArray = _byte_pattern(8, 7, 1)
	var session_last: PackedByteArray = _byte_pattern(16, 15, 1)
	var connection_last: PackedByteArray = _byte_pattern(8, 7, 1)
	var near_local: PackedByteArray = _byte_pattern(8, 0, 1)
	near_local[3] = 2
	near_local[7] = 9
	var near_remote: PackedByteArray = _byte_pattern(8, 0, 1)
	near_remote[3] = 3
	near_remote[7] = 9
	var accepts: Array = [
		["local sender last byte only", { "sender_id": local_last, "roster": [local_last, _id(2)] }, _id(2)],
		["session last byte only", { "session_id": session_last }, _id(2)],
		["connection last byte only", { "connection_id": connection_last }, _id(2)],
		["connection high bit only", { "connection_id": _byte_pattern(8, 0, 128) }, _id(2)],
		["connection zero low sixteen bits", { "connection_id": _byte_pattern(8, 2, 1) }, _id(2)],
		["connection free-form bytes", { "connection_id": PackedByteArray([0x12, 0x34, 0x56, 0x78, 0x9A, 0xBC, 0xDE, 0xF0]) }, _id(2)],
		["history drop feature", { "features": T.FEATURE_HISTORY_DROP }, _id(2)],
		["retained drop feature", { "features": T.FEATURE_RETAINED_DROP }, _id(2)],
		["roster order independent", { "roster": [_id(2), _id(1)] }, _id(2)],
		["roster extra identity with both senders", { "player_count": 3, "roster": [_id(1), _id(3), _id(2)] }, _id(2)],
		["sender equality compares all eight bytes", { "sender_id": near_local, "roster": [near_local, near_remote] }, near_remote],
	]
	for row: Array in accepts:
		_assert_identity_accepted(context, _identity_copy(row[1]), row[2], row[0])
	var session: PackedByteArray = PackedByteArray([0xA0, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6, 0xA7, 0xA8, 0xA9, 0xAA, 0xAB, 0xAC, 0xAD, 0xAE, 0xAF])
	var sender: PackedByteArray = PackedByteArray([0xB0, 0xB1, 0xB2, 0xB3, 0xB4, 0xB5, 0xB6, 0xB7])
	var connection: PackedByteArray = PackedByteArray([0xC0, 0xC1, 0xC2, 0xC3, 0xC4, 0xC5, 0xC6, 0xC7])
	var remote_multi: PackedByteArray = PackedByteArray([0xD0, 0xD1, 0xD2, 0xD3, 0xD4, 0xD5, 0xD6, 0xD7])
	var remote_local: T.Message = _identity_copy({ "roster": [_id(1), remote_multi] })
	var remote_endpoint: Endpoint = Endpoint.new()
	var remote_code: int = remote_endpoint.configure(remote_local, remote_multi, H.Options.new())
	context.equal(remote_code, H.Code.OK, "multi-byte remote identity configures")
	if remote_code == H.Code.OK:
		var remote_token: PackedByteArray = _id(1, 16)
		context.equal(remote_endpoint.begin(0, remote_token), H.Code.OK, "multi-byte remote identity begins")
		remote_endpoint.drain_outbox()
		var remote_reply: T.Message = _message(0, 20)
		remote_reply.kind = T.Kind.SYNC_REPLY
		remote_reply.sender_id = remote_multi
		remote_reply.token = remote_token
		remote_reply.config.roster = [_id(1), remote_multi]
		context.equal(remote_endpoint.receive(Codec.encode(remote_reply, T.Limits.new()).bytes, remote_multi, 1, _id(2, 16)), H.Code.OK, "multi-byte remote identity receives")
		context.equal(remote_endpoint.status().remaining, H.Options.new().roundtrips - 1, "multi-byte remote identity decrements")
	var recovered: T.Message = _identity_copy({ "session_id": session, "sender_id": sender, "connection_id": connection, "roster": [sender, _id(2)] })
	var endpoint: Endpoint = Endpoint.new()
	context.equal(endpoint.configure(_identity_copy({ "session_id": zero_sixteen }), _id(2), H.Options.new()), H.Code.INVALID_ARGUMENT, "correction begins from a refusal")
	context.equal(endpoint.status(), { }, "refusal before correction leaves no state")
	var recovered_code: int = endpoint.configure(recovered, _id(2), H.Options.new())
	context.equal(recovered_code, H.Code.OK, "corrected identities configure")
	if recovered_code != H.Code.OK:
		return
	context.equal(endpoint.begin(0, _id(1, 16)), H.Code.OK, "corrected identities begin")
	var packets: Array[PackedByteArray] = endpoint.drain_outbox()
	context.equal(packets.size(), 1, "corrected identities send one request")
	if packets.size() == 1:
		var packet: PackedByteArray = packets[0]
		var decoded: T.Message = _decoded(packet)
		context.equal(decoded.session_id, session, "decoded corrected session")
		context.equal(decoded.sender_id, sender, "decoded corrected sender")
		context.equal(decoded.connection_id, connection, "decoded corrected connection")


# Value: protects=configure refuses a failed local round trip before latching;
# fails_when=a failed decode returns OK, latches state, or blocks recovery;
# why_new=#787 construction audit follow-up; seam=protected _decode_local override
func _decode_preflight(context: RefCounted) -> void:
	var local: T.Message = _message()
	var remote: PackedByteArray = _id(2)
	var options: H.Options = H.Options.new()
	var endpoint: FailingDecodeEndpoint = FailingDecodeEndpoint.new()
	endpoint.remaining_failures = 1
	context.equal(endpoint.configure(local, remote, options), H.Code.INVALID_ARGUMENT, "failed local decode refuses configure")
	context.equal(endpoint.status(), { }, "failed local decode latches no state")
	context.equal(endpoint.begin(1, _id(2, 16)), H.Code.WRONG_STATE, "unconfigured endpoint refuses begin")
	context.equal(endpoint.configure(local, remote, options), H.Code.OK, "refused configure is reconfigure-able")
	context.equal(endpoint.status().get("state", "missing"), "initializing", "reconfigure latches initialization")
	context.equal(endpoint.begin(1, _id(2, 16)), H.Code.OK, "reconfigured endpoint begins")
