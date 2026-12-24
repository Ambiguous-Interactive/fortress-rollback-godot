extends RefCounted

# Value: protects=terminal direct failures fence composed output; fails_when=relay success hides a broken SDK; why_new=busy controls omit SDK errors; seam=transport methods
const U = preload("res://tests/unit/test_signalfish_fallback.gd")
const F = U.F
const M = U.M
const I = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")
const PTypes = preload("res://addons/fortress_rollback/protocol/protocol_types.gd")
const PCodec = preload("res://addons/fortress_rollback/protocol/protocol_codec.gd")


func cases() -> PackedStringArray:
	return PackedStringArray(
		[
			"send_failure",
			"receive_failure",
			"latched_failure",
			"busy_control",
			"failed_configuration",
			"healthy_configuration",
			"opaque_overlap",
			"opaque_lifetime",
			"reciprocal_silence",
			"large_window_boundary",
			"all_peer_watch",
			"blocked_relay_return",
			"relay_return_direct_receipts",
			"local_service_gap",
			"quality_proof_age",
			"probe_loss_retry",
		]
	)


func run_case(name: String, context: RefCounted) -> void:
	if name == "large_window_boundary":
		_large_window_boundary(context)
		context.finish()
		return
	if name == "all_peer_watch":
		_all_peer_watch(context)
		context.finish()
		return
	if name == "local_service_gap":
		_local_service_gap(context)
		context.finish()
		return
	if name == "quality_proof_age":
		_quality_proof_age(context)
		context.finish()
		return
	if name == "probe_loss_retry":
		_probe_loss_retry(context)
		context.finish()
		return
	if name == "blocked_relay_return":
		_blocked_relay_return(context)
		context.finish()
		return
	if name == "relay_return_direct_receipts":
		_relay_return_direct_receipts(context)
		context.finish()
		return
	if name == "reciprocal_silence":
		for mode: String in ["accepted", "boundary_relay", "new_direct", "rejected", "pressured", "recovered_pressure", "startup_relay", "odd_window"]:
			_reciprocal_silence(context, mode)
		context.finish()
		return
	if name in ["opaque_overlap", "opaque_lifetime"]:
		for stop_on: String in (["direct", "relay"] if name == "opaque_lifetime" else [""]):
			_opaque(context, stop_on)
		context.finish()
		return
	if name in ["failed_configuration", "healthy_configuration"]:
		_configuration(context, name == "failed_configuration")
		context.finish()
		return
	var fixture: Dictionary = U.new().build(context, true, 0, 2)
	var transport: FailedTransport = FailedTransport.new()
	fixture.direct.detach()
	fixture.mesh.transport = transport
	context.equal(fixture.direct.configure(fixture.mesh, fixture.membership, fixture.adapter, fixture.peer), F.Code.OK, "bind actual direct adapter")
	var queued: Array[U.P.Packet] = [U.new().packet(fixture, 11)]
	context.equal((fixture.fallback as F).enqueue_batch(queued), F.Code.OK, "coordinator owns original output")
	if name == "receive_failure":
		transport.incoming.append({ "source": M.M.uuid_to_peer_id(M.V), "channel": 0, "mode": 0, "bytes": PackedByteArray([1]) })
		transport.read_error = ERR_CONNECTION_ERROR
	elif name == "busy_control":
		transport.send_error = ERR_BUSY
	else:
		transport.send_error = ERR_CONNECTION_ERROR
	if name == "latched_failure":
		context.equal((fixture.direct as U.Direct).enqueue_batch([U.new().packet(fixture, 22)]), F.Code.OK, "stage direct failure before coordinator service")
		context.equal(fixture.direct.poll(0).code, F.Code.SDK_FAILURE, "actual adapter latches SDK failure")
		fixture.direct.reclaim_pending()
	var result: F.Result = fixture.fallback.poll(0)
	if name == "busy_control":
		context.equal(result.code, F.Code.BACKPRESSURE, "ordinary refusal remains recoverable")
		context.equal(fixture.fallback.poll(1).code, F.Code.OK, "ordinary refusal authorizes zero-grace relay fallback")
		context.equal(fixture.client.sent.size(), 1, "ordinary refusal sends retained original through relay")
		context.bytes_equal(U.E.decode(fixture.client.sent[0], 512).payload, PackedByteArray([11]), 0, "busy control retains exact original bytes")
	else:
		context.equal(result.code, F.Code.SDK_FAILURE, "terminal direct SDK failure is surfaced immediately")
		context.equal(fixture.fallback.status().code, F.Code.SDK_FAILURE, "composed status preserves terminal cause")
		context.equal(fixture.fallback.poll(1).code, F.Code.SDK_FAILURE, "elapsed grace cannot recover terminal failure")
		context.equal(fixture.client.sent.size(), 0, "terminal failure cannot publish relay traffic")
		context.equal(fixture.fallback.status().pending_packets, 1, "terminal failure retains original coordinator output")
		context.equal((fixture.fallback as F).enqueue_batch([U.new().packet(fixture, 33)]), F.Code.SDK_FAILURE, "terminal failure rejects new work")
	U.new().destroy(fixture)
	context.finish()


func _configuration(context: RefCounted, failed: bool) -> void:
	var fixture: Dictionary = U.new().build(context)
	fixture.fallback.detach()
	fixture.direct.detach()
	var transport: FailedTransport = FailedTransport.new()
	fixture.mesh.transport = transport
	context.equal(fixture.direct.configure(fixture.mesh, fixture.membership, fixture.adapter, fixture.peer), F.Code.OK, "prepare direct before composition")
	transport.send_error = ERR_CONNECTION_ERROR if failed else ERR_BUSY
	context.equal((fixture.direct as U.Direct).enqueue_batch([U.new().packet(fixture, 22)]), F.Code.OK, "direct owns its preconfiguration packet")
	context.equal(fixture.direct.poll(0).code, F.Code.SDK_FAILURE if failed else F.Code.BACKPRESSURE, "exercise actual socket before composition")
	fixture.direct.reclaim_pending()
	var candidate: F = F.new()
	var expected: int = F.Code.WRONG_STATE if failed else F.Code.OK
	context.equal(candidate.configure(fixture.direct, fixture.relay, fixture.membership, fixture.adapter, fixture.peer), expected, "refuse terminal direct at composition")
	var plan: M.Plan = M.Plan.new()
	plan.data.topology = "relay"
	plan.data.transport = "relay"
	plan.data.peers.clear()
	fixture.client.session_plan.emit(plan)
	context.equal(candidate.status().code, expected, "relay plan cannot authorize a failed configuration")
	context.equal(candidate.enqueue_batch([U.new().packet(fixture, 11)]), expected, "relay plan cannot hide failed configuration from enqueue")
	context.equal(candidate.poll(1).code, expected, "poll preserves configuration disposition")
	context.equal(fixture.client.sent.size(), 0 if failed else 1, "only healthy composition publishes relay traffic")
	candidate.detach()
	U.new().destroy(fixture)


# Value: protects=opaque attribution, retry and lifetime; fails_when=raw callbacks bypass transport gates or mutate a queued head; seam=production adapters
func _opaque(context: RefCounted, stop_on: String) -> void:
	var fixture: Dictionary = U.new().build(context)
	var seen: Array[Array] = []
	var receive: Callable = func(sender: String, bytes: PackedByteArray) -> int:
		seen.append([sender, bytes.duplicate()])
		if not stop_on.is_empty():
			fixture.client.room_left.emit()
			return I.Code.OK
		bytes[0] = 99
		return I.Code.BACKPRESSURE if seen.size() <= 2 else I.Code.OK
	fixture.fallback.detach()
	fixture.direct.detach()
	fixture.relay.detach()
	context.equal(fixture.direct.configure_packet_receiver(fixture.mesh, fixture.membership, fixture.adapter, Callable()), F.Code.INVALID_ARGUMENT, "packet receiver is required")
	context.equal(fixture.direct.configure_packet_receiver(fixture.mesh, fixture.membership, fixture.adapter, receive), F.Code.OK, "direct accepts an opaque receiver")
	var options: U.Relay.Options = U.Relay.Options.new()
	options.max_packet_bytes = 512
	context.equal(
		fixture.relay.configure_packet_receiver(fixture.client, fixture.config, fixture.info, fixture.membership, fixture.adapter, receive, options),
		F.Code.OK,
		"relay accepts an opaque receiver",
	)
	var other: Callable = func(_sender: String, _bytes: PackedByteArray) -> int:
		return I.Code.OK
	context.equal(
		fixture.fallback.configure_packet_receiver(fixture.direct, fixture.relay, fixture.membership, fixture.adapter, other),
		F.Code.WRONG_STATE,
		"composition requires the same opaque receiver",
	)
	context.equal(
		fixture.fallback.configure_packet_receiver(fixture.direct, fixture.relay, fixture.membership, fixture.adapter, receive),
		F.Code.OK,
		"compose two routes to the same opaque receiver",
	)
	var direct: PackedByteArray = PackedByteArray([41, 42])
	var relay: PackedByteArray = PackedByteArray([51, 52])
	var session: PackedByteArray = fixture.membership.handshake_message().session_id
	fixture.mesh.transport.incoming.append({ "source": 0, "channel": 0, "mode": 0, "bytes": direct })
	if stop_on != "relay":
		fixture.mesh.transport.incoming.append({ "source": M.M.uuid_to_peer_id(M.V), "channel": 0, "mode": 0, "bytes": direct })
	fixture.client.game_data_binary_received.emit(M.V, 1, U.E.encode(session, M.U, M.U, relay))
	fixture.client.game_data_binary_received.emit(M.V, 1, U.E.encode(session, M.V, M.U, relay))
	if stop_on == "relay":
		fixture.client.game_data_binary_received.emit(M.V, 1, U.E.encode(session, M.V, M.U, PackedByteArray([53])))
	var result: F.Result = fixture.fallback.poll(
		0,
		func(_uuid: String) -> Variant:
			return 42,
	)
	if not stop_on.is_empty():
		context.equal(result.code, F.Code.WRONG_STATE, "room change inside callback fences both routes")
		context.equal(result.received, 0, "room change precedes receive completion")
		var first: PackedByteArray = direct if stop_on == "direct" else relay
		context.equal(seen, [[M.V, first]], "terminal callback prevents later receives")
	else:
		context.equal(result.code, F.Code.BACKPRESSURE, "opaque receive pressure is retryable")
		context.equal(result.received, 0, "both pressured routes retain their packets")
		context.equal(fixture.fallback.poll(1).received, 2, "both routes accept retried bytes")
		context.equal(seen, [[M.V, direct], [M.V, relay], [M.V, direct], [M.V, relay]], "callbacks use attributed UUID and exact payloads")
	context.equal(fixture.direct.status().rejected, 1, "unknown direct sender never dispatched")
	context.equal(fixture.relay.status().rejected, 1, "spoofed envelope sender never dispatched")
	U.new().destroy(fixture)


# Value: protects=the all-peer receive watch; fails_when=a peer without a pending send never starts its
# silence clock; why_new=the room must fall back on every fixed peer during a 2.1 s pause; seam=production fallback
func _all_peer_watch(context: RefCounted) -> void:
	var fixture: Dictionary = U.new().build(context, true, 0, 2)
	var receive: Callable = func(_sender: String, _bytes: PackedByteArray) -> int:
		return I.Code.OK
	fixture.fallback.detach()
	fixture.direct.detach()
	fixture.relay.detach()
	context.equal(fixture.direct.configure_packet_receiver(fixture.mesh, fixture.membership, fixture.adapter, receive), F.Code.OK, "bind opaque direct")
	var relay_options: U.Relay.Options = U.Relay.Options.new()
	relay_options.max_packet_bytes = 512
	context.equal(
		fixture.relay.configure_packet_receiver(fixture.client, fixture.config, fixture.info, fixture.membership, fixture.adapter, receive, relay_options),
		F.Code.OK,
		"bind opaque relay",
	)
	var options: F.Options = F.Options.new()
	options.direct_silence_us = 20
	var fallback: F = fixture.fallback
	context.equal(
		fallback.configure_packet_receiver(fixture.direct, fixture.relay, fixture.membership, fixture.adapter, receive, options),
		F.Code.OK,
		"opt in to direct receive watch",
	)
	context.equal(fallback.poll(0).code, F.Code.OK, "arm the room without a pending send")
	context.equal(fallback.status().relay_peers, [], "no peer is due before the window")
	fallback.poll(20)
	context.equal(fallback.status().relay_peers, [M.V, M.W], "every fixed-roster peer watch fires")
	U.new().destroy(fixture)


# Value: protects=the direct quality proof freshness window; fails_when=a delayed poll lets a stale
# proof promote past the reply-receipt limit or a dispatch anchor rejects an oracle-accepted reply;
# why_new=Nightly 51237078849 rejected a stale promoted proof; seam=production poll path
func _quality_proof_age(context: RefCounted) -> void:
	for mode: String in ["within_window", "delayed_poll", "backed_up", "expired_probe"]:
		var fixture: Dictionary = _proof_fixture(context)
		var fallback: F = fixture.fallback
		var direct: ProofDirect = fixture.direct
		var uuid: String = M.V
		context.equal(fallback.poll(0).code, F.Code.OK, "arm the direct watch")
		context.equal(fallback.poll(100).code, F.Code.OK, "a local service gap selects relay")
		context.equal(fallback.status().relay_peers, [uuid], "resume holds relay for the fixed peer")
		var first_token: PackedByteArray = PackedByteArray([1])
		first_token.resize(16)
		var second_token: PackedByteArray = PackedByteArray([2])
		second_token.resize(16)
		var first: U.P.Packet = U.P.Packet.new(fixture.membership.identity(uuid), _proof_report(first_token))
		context.equal(fallback.enqueue_batch([first]), F.Code.OK, "own the first quality report")
		context.equal(fallback.poll(120).code, F.Code.OK, "first report stays on relay")
		context.equal(fixture.client.sent.size(), 1, "relay carried the first report")
		var second: U.P.Packet = U.P.Packet.new(fixture.membership.identity(uuid), _proof_report(second_token))
		context.equal(fallback.enqueue_batch([second]), F.Code.OK, "own the direct probe report")
		context.equal(fallback.poll(140).code, F.Code.OK, "second report probes the original channel")
		context.equal(direct.probe_packets_sent, 1, "direct probe used the original channel")
		direct.drained = mode != "backed_up"
		context.equal(fallback.poll(160).code, F.Code.OK, "drain the channel before reply receipt")
		direct.drained = true
		direct.deliver_reply(second_token, 230)
		var receipt_poll_us: int = 240 if mode == "expired_probe" else 234
		context.equal(fallback.poll(receipt_poll_us).code, F.Code.OK, "poll receipt processes the reply")
		context.equal(fallback.status().relay_peers, [uuid], "reply processing alone does not promote")
		var promotion_us: int = 250 if mode == "within_window" else (330 if mode == "delayed_poll" else 250)
		context.equal(fallback.poll(promotion_us).code, F.Code.OK, "service the promotion poll")
		var expected: Array = [] if mode == "within_window" else [uuid]
		context.equal(fallback.status().relay_peers, expected, "promotion respects the drained-poll freshness anchor")
		U.new().destroy(fixture)


func _proof_fixture(context: RefCounted) -> Dictionary:
	var fixture: Dictionary = U.new().build(context)
	var fallback: F = fixture.fallback
	fallback.detach()
	fixture.direct.detach()
	fixture.relay.detach()
	var relay: U.Relay = fixture.relay
	var relay_options: U.Relay.Options = U.Relay.Options.new()
	relay_options.max_packet_bytes = 512
	var relay_code: int = relay.configure(fixture.client, fixture.config, fixture.info, fixture.membership, fixture.adapter, fixture.peer, relay_options)
	context.equal(relay_code, F.Code.OK, "configure the relay for the proof fixture")
	var direct: ProofDirect = ProofDirect.new()
	var options: F.Options = F.Options.new()
	options.direct_silence_us = 100
	options.restore_after_us = 0
	options.probe_silent_channels = true
	context.equal(fallback.configure(direct, relay, fixture.membership, fixture.adapter, fixture.peer, options), F.Code.OK, "configure the scripted proof fixture")
	fixture.direct = direct
	return fixture


func _proof_report(token: PackedByteArray) -> PackedByteArray:
	var report: PackedByteArray = PackedByteArray([70, 82, 71, 80, PCodec.VERSION, 0, PTypes.Kind.QUALITY_REPORT, 0])
	report.resize(PCodec.HEADER_BYTES + 2)
	report.append_array(token)
	return report


# Value: protects=silent-channel proof retry liveness; fails_when=a lost direct probe reply blocks
# restoration for a full silence window after a fresh report arrived, or a retry extends the proof anchor;
# why_new=a wide-mesh relayed page waited a full silence window per unanswered direct probe;
# seam=production poll path
func _probe_loss_retry(context: RefCounted) -> void:
	for mode: String in ["within_window", "raced_reply", "stale_reply"]:
		var fixture: Dictionary = _proof_fixture(context)
		var fallback: F = fixture.fallback
		var direct: ProofDirect = fixture.direct
		var uuid: String = M.V
		context.equal(fallback.poll(0).code, F.Code.OK, "arm the direct receive watch")
		context.equal(fallback.poll(100).code, F.Code.OK, "a local service gap selects silent relay")
		context.equal(fallback.status().relay_peers, [uuid], "resume holds relay for the fixed peer")
		var first_token: PackedByteArray = PackedByteArray([1])
		first_token.resize(16)
		var second_token: PackedByteArray = PackedByteArray([2])
		second_token.resize(16)
		var first: U.P.Packet = U.P.Packet.new(fixture.membership.identity(uuid), _proof_report(first_token))
		context.equal(fallback.enqueue_batch([first]), F.Code.OK, "own the first quality report")
		context.equal(fallback.poll(120).code, F.Code.OK, "first report stays on relay")
		context.equal(fixture.client.sent.size(), 1, "relay carried the first ordinary report")
		var second: U.P.Packet = U.P.Packet.new(fixture.membership.identity(uuid), _proof_report(second_token))
		context.equal(fallback.enqueue_batch([second]), F.Code.OK, "own the direct probe report")
		context.equal(fallback.poll(140).code, F.Code.OK, "second report probes the original channel")
		context.equal(direct.probe_packets_sent, 1, "the initial report used one direct probe")
		var third_token: PackedByteArray = PackedByteArray([3])
		third_token.resize(16)
		var third: U.P.Packet = U.P.Packet.new(fixture.membership.identity(uuid), _proof_report(third_token))
		context.equal(fallback.enqueue_batch([third]), F.Code.OK, "own another quality report while the probe is pending")
		if mode == "raced_reply":
			direct.deliver_reply(second_token, 160)
		context.equal(fallback.poll(160).code, F.Code.OK, "service the pending report")
		context.equal(direct.probe_packets_sent, 2, "a lost direct probe is retried before the silence window expires")
		context.equal(fallback._silent_channels[uuid].sent_at, 140, "a retry keeps the original probe dispatch anchor")
		context.equal(fixture.client.sent.size(), 2, "ordinary reports continue over relay during the retry")
		if direct.probe_packets.size() >= 2:
			var retried: PackedByteArray = PCodec.quality_token(direct.probe_packets[direct.probe_packets.size() - 1], PTypes.Kind.QUALITY_REPORT)
			context.equal(retried, second_token, "the retry resends the outstanding probe token")
		if mode == "within_window":
			direct.deliver_reply(second_token, 170)
			context.equal(fallback.poll(180).code, F.Code.OK, "receipt poll processes the reply")
			context.equal(fallback.status().relay_peers, [uuid], "reply receipt alone does not promote")
			context.equal(fallback.poll(200).code, F.Code.OK, "promotion poll follows the ready grace")
			context.equal(fallback.status().relay_peers, [], "the retried probe restores within the original proof window")
		elif mode == "raced_reply":
			context.equal(fallback._silent_channels[uuid].token.is_empty(), true, "a reply received with the retry retires the outstanding token")
			context.equal(fallback._silent_channels[uuid].confirmed_at >= 0, true, "the raced reply records its quality proof")
			context.equal(fallback.poll(180).code, F.Code.OK, "promotion poll follows the raced reply")
			context.equal(fallback.status().relay_peers, [], "a retried probe racing its reply restores direct")
		else:
			direct.deliver_reply(second_token, 250)
			context.equal(fallback.poll(260).code, F.Code.OK, "a reply after the original dispatch window is stale")
			context.equal(fallback.status().relay_peers, [uuid], "a retry does not extend the original proof freshness anchor")
			var fourth_token: PackedByteArray = PackedByteArray([4])
			fourth_token.resize(16)
			var fourth: U.P.Packet = U.P.Packet.new(fixture.membership.identity(uuid), _proof_report(fourth_token))
			context.equal(fallback.enqueue_batch([fourth]), F.Code.OK, "own a report after the retry window expired")
			context.equal(fallback.poll(270).code, F.Code.OK, "service the fresh probe report")
			context.equal(direct.probe_packets_sent, 3, "an expired token is replaced by a fresh direct probe")
			if direct.probe_packets.size() >= 3:
				var fresh: PackedByteArray = PCodec.quality_token(direct.probe_packets[direct.probe_packets.size() - 1], PTypes.Kind.QUALITY_REPORT)
				context.equal(fresh, fourth_token, "the replacement probe carries the new report token")
			direct.deliver_reply(fourth_token, 280)
			context.equal(fallback.poll(290).code, F.Code.OK, "receipt poll processes the fresh reply")
			context.equal(fallback.poll(300).code, F.Code.OK, "promotion poll follows the fresh proof")
			context.equal(fallback.status().relay_peers, [], "the fresh probe restores direct after retry expiry")
		U.new().destroy(fixture)


# Value: protects=the paused page's own post-resume route; fails_when=a buffered direct receipt makes the
# resumed page trust the stale link and send its first original inputs direct; why_new=hosted 4.7.2 mixed
# never delivered the paused page's relay rows before the peers restored direct; seam=production fallback
func _local_service_gap(context: RefCounted) -> void:
	var fixture: Dictionary = U.new().build(context, true, 0, 2)
	var receive: Callable = func(_sender: String, _bytes: PackedByteArray) -> int:
		return I.Code.OK
	fixture.fallback.detach()
	fixture.direct.detach()
	fixture.relay.detach()
	context.equal(fixture.direct.configure_packet_receiver(fixture.mesh, fixture.membership, fixture.adapter, receive), F.Code.OK, "bind opaque direct")
	var relay_options: U.Relay.Options = U.Relay.Options.new()
	relay_options.max_packet_bytes = 512
	context.equal(
		fixture.relay.configure_packet_receiver(fixture.client, fixture.config, fixture.info, fixture.membership, fixture.adapter, receive, relay_options),
		F.Code.OK,
		"bind opaque relay",
	)
	var options: F.Options = F.Options.new()
	options.direct_silence_us = 20
	var fallback: F = fixture.fallback
	context.equal(
		fallback.configure_packet_receiver(fixture.direct, fixture.relay, fixture.membership, fixture.adapter, receive, options),
		F.Code.OK,
		"opt in to direct receive watch",
	)
	context.equal(fallback.poll(0).code, F.Code.OK, "arm every peer watch before the pause")
	var queued: U.P.Packet = U.P.Packet.new(fixture.membership.identity(M.V), PackedByteArray([10]))
	context.equal(fallback.enqueue_batch([queued]), F.Code.OK, "own one original before the pause")
	var source: int = M.M.uuid_to_peer_id(M.V)
	fixture.mesh.transport.incoming.append({ "source": source, "channel": 0, "mode": 0, "bytes": PackedByteArray([1]) })
	context.equal(fallback.poll(20).code, F.Code.BACKPRESSURE, "the resume hold reports retryable pressure")
	context.equal(fallback.status().relay_peers, [M.V, M.W], "a local service gap relays to every peer despite the buffered direct receipt")
	context.equal(fallback.status().pending_packets, 1, "the resume hold retains the queued original")
	context.equal(fallback.poll(40).code, F.Code.OK, "send the held original after the next full window")
	context.equal(fixture.mesh.transport.sent, [], "the held original does not go direct")
	context.equal(fixture.client.sent.size(), 1, "the held original leaves over relay")
	context.equal(fallback.status().pending_packets, 0, "a repeated window does not starve the held original")
	U.new().destroy(fixture)


# Value: protects=the return relay when a retained direct head blinds the watch; fails_when=the relay
# receipt is ignored and the paused page never falls back; why_new=hosted 4.7.2 plain kept the paused
# page direct while every peer sent it relay; seam=production fallback
func _blocked_relay_return(context: RefCounted) -> void:
	var fixture: Dictionary = U.new().build(context)
	var receive: Callable = func(_sender: String, bytes: PackedByteArray) -> int:
		return I.Code.BACKPRESSURE if bytes[0] == 1 else I.Code.OK
	fixture.fallback.detach()
	fixture.direct.detach()
	fixture.relay.detach()
	context.equal(fixture.direct.configure_packet_receiver(fixture.mesh, fixture.membership, fixture.adapter, receive), F.Code.OK, "bind opaque direct")
	var relay_options: U.Relay.Options = U.Relay.Options.new()
	relay_options.max_packet_bytes = 512
	context.equal(
		fixture.relay.configure_packet_receiver(fixture.client, fixture.config, fixture.info, fixture.membership, fixture.adapter, receive, relay_options),
		F.Code.OK,
		"bind opaque relay",
	)
	var options: F.Options = F.Options.new()
	options.direct_silence_us = 20
	var fallback: F = fixture.fallback
	context.equal(
		fallback.configure_packet_receiver(fixture.direct, fixture.relay, fixture.membership, fixture.adapter, receive, options),
		F.Code.OK,
		"opt in to direct receive watch",
	)
	var source: int = M.M.uuid_to_peer_id(M.V)
	fixture.mesh.transport.incoming.append({ "source": source, "channel": 0, "mode": 0, "bytes": PackedByteArray([1]) })
	fallback.poll(0)
	context.equal(fixture.direct.receive_blocked(), true, "direct head stays retained")
	var session: PackedByteArray = fixture.membership.handshake_message().session_id
	for at_us: int in [1, 5, 9]:
		fixture.client.game_data_binary_received.emit(M.V, 1, U.E.encode(session, M.V, M.U, PackedByteArray([9])))
		fallback.poll(at_us)
		context.equal(fallback.status().relay_peers, [], "return route waits for the reciprocal half")
	fixture.client.game_data_binary_received.emit(M.V, 1, U.E.encode(session, M.V, M.U, PackedByteArray([9])))
	fallback.poll(11)
	context.equal(fallback.status().relay_peers, [M.V], "first relay receipt arms the return route despite later traffic")
	U.new().destroy(fixture)


# Value: protects=the return relay when a peer keeps sending direct while also using relay; fails_when=the
# fresh direct receipt suppresses the return route and the paused page never relays back; why_new=hosted
# 4.3 plain armed the return route for only one of three peers; seam=production fallback
func _relay_return_direct_receipts(context: RefCounted) -> void:
	var fixture: Dictionary = U.new().build(context)
	var receive: Callable = func(_sender: String, _bytes: PackedByteArray) -> int:
		return I.Code.OK
	fixture.fallback.detach()
	fixture.direct.detach()
	fixture.relay.detach()
	context.equal(fixture.direct.configure_packet_receiver(fixture.mesh, fixture.membership, fixture.adapter, receive), F.Code.OK, "bind opaque direct")
	var relay_options: U.Relay.Options = U.Relay.Options.new()
	relay_options.max_packet_bytes = 512
	context.equal(
		fixture.relay.configure_packet_receiver(fixture.client, fixture.config, fixture.info, fixture.membership, fixture.adapter, receive, relay_options),
		F.Code.OK,
		"bind opaque relay",
	)
	var options: F.Options = F.Options.new()
	options.direct_silence_us = 20
	var fallback: F = fixture.fallback
	context.equal(
		fallback.configure_packet_receiver(fixture.direct, fixture.relay, fixture.membership, fixture.adapter, receive, options),
		F.Code.OK,
		"opt in to direct receive watch",
	)
	var source: int = M.M.uuid_to_peer_id(M.V)
	var direct: Dictionary = { "source": source, "channel": 0, "mode": 0, "bytes": PackedByteArray([1]) }
	fallback.poll(0)
	var session: PackedByteArray = fixture.membership.handshake_message().session_id
	fixture.client.game_data_binary_received.emit(M.V, 1, U.E.encode(session, M.V, M.U, PackedByteArray([9])))
	fallback.poll(1)
	fixture.mesh.transport.incoming.append(direct)
	fallback.poll(10)
	context.equal(fallback.status().relay_peers, [], "fresh direct receipts wait for the relay half")
	fixture.mesh.transport.incoming.append(direct)
	fallback.poll(11)
	context.equal(fallback.status().relay_peers, [M.V], "relay gameplay arms the return route despite fresh direct receipts")
	fallback._direct_proof_us[M.V] = 11
	context.equal(fallback._relay_return_open(M.V, 90), false, "a fresh promotion holds reciprocal re-activation")
	context.equal(fallback._relay_return_open(M.V, 91), true, "the reciprocal hold expires")
	U.new().destroy(fixture)


# Value: protects=reciprocal fallback before two serial silence windows; fails_when=the due retry leaves over the silent channel;
# why_new=ordinary silence tests have effectively immediate delivery; seam=production adapters
func _reciprocal_silence(context: RefCounted, mode: String) -> void:
	var fixture: Dictionary = U.new().build(context)
	var released: Array[bool] = [false]
	var receive: Callable = func(_sender: String, bytes: PackedByteArray) -> int:
		if bytes[0] == 3 and not released[0]:
			return I.Code.BACKPRESSURE
		return I.Code.WRONG_CONNECTION if bytes[0] == 2 else I.Code.OK
	fixture.fallback.detach()
	fixture.direct.detach()
	fixture.relay.detach()
	context.equal(fixture.direct.configure_packet_receiver(fixture.mesh, fixture.membership, fixture.adapter, receive), F.Code.OK, "bind opaque direct")
	var relay_options: U.Relay.Options = U.Relay.Options.new()
	relay_options.max_packet_bytes = 512
	context.equal(
		fixture.relay.configure_packet_receiver(fixture.client, fixture.config, fixture.info, fixture.membership, fixture.adapter, receive, relay_options),
		F.Code.OK,
		"bind opaque relay",
	)
	var options: F.Options = F.Options.new()
	options.direct_silence_us = 21 if mode == "odd_window" else 20
	var fallback: F = fixture.fallback
	context.equal(
		fallback.configure_packet_receiver(fixture.direct, fixture.relay, fixture.membership, fixture.adapter, receive, options),
		F.Code.OK,
		"opt in to direct receive watch",
	)
	var source: int = M.M.uuid_to_peer_id(M.V)
	var direct: Dictionary = { "source": source, "channel": 0, "mode": 0, "bytes": PackedByteArray([1]) }
	if mode != "startup_relay":
		fixture.mesh.transport.incoming.append(direct)
	fallback.enqueue_batch([U.new().packet(fixture, 10)])
	context.equal(fallback.poll(0).sent, 1, "first direct send starts the watch")
	var payload: int = 2 if mode == "rejected" else (3 if mode in ["pressured", "recovered_pressure"] else 1)
	var incoming: PackedByteArray = PackedByteArray([payload])
	var session: PackedByteArray = fixture.membership.handshake_message().session_id
	var boundary_arrival: bool = mode in ["boundary_relay", "pressured"]
	if boundary_arrival:
		fallback.poll(9)
	fixture.client.game_data_binary_received.emit(M.V, 1, U.E.encode(session, M.V, M.U, incoming))
	if not boundary_arrival:
		fallback.poll(9)
	released[0] = mode == "recovered_pressure"
	context.equal(fallback.status().relay_peers, [], "fresh relay still requires half a silence window")
	if mode == "new_direct":
		fixture.mesh.transport.incoming.append(direct)
	var due_us: int = 10
	if mode == "odd_window":
		fallback.poll(10)
		context.equal(fallback.status().relay_peers, [], "odd intervals round the half-window up")
		due_us = 11
	fallback.enqueue_batch([U.new().packet(fixture, 11)])
	var due: F.Result = fallback.poll(due_us)
	var accelerated: bool = mode in ["accepted", "boundary_relay", "odd_window", "recovered_pressure"]
	context.equal(due.sent, 0 if accelerated or mode in ["new_direct", "pressured"] else 1, "wait once for the incoming packets")
	context.equal(fallback.status().relay_peers, [M.V] if accelerated else [], "reciprocal decision uses accepted traffic")
	fallback.poll(due_us)
	if accelerated:
		context.equal(fixture.client.sent.size(), 1, "reciprocal relay sends before the full silence deadline")
		if fixture.client.sent.size() == 1:
			context.equal(U.E.decode(fixture.client.sent[0], 512).payload, PackedByteArray([11]), "relay carries the original due retry")
		context.equal(fixture.mesh.transport.sent, [PackedByteArray([10])], "silent direct channel did not consume the retry")
	else:
		context.equal(fixture.client.sent.size(), 0, "active direct link keeps the relay empty")
		context.equal(fixture.mesh.transport.sent, [PackedByteArray([10]), PackedByteArray([11])], "direct channel carries both packets")
	U.new().destroy(fixture)


# Value: protects=the large-room reciprocal half above the 2.845 s hosted gap; fails_when=the 6 s watch's 3 s half fires at 2.845 s; seam=production fallback
func _large_window_boundary(context: RefCounted) -> void:
	var fixture: Dictionary = U.new().build(context)
	var receive: Callable = func(_sender: String, _bytes: PackedByteArray) -> int:
		return I.Code.OK
	fixture.fallback.detach()
	fixture.direct.detach()
	fixture.relay.detach()
	context.equal(fixture.direct.configure_packet_receiver(fixture.mesh, fixture.membership, fixture.adapter, receive), F.Code.OK, "bind opaque direct")
	var relay_options: U.Relay.Options = U.Relay.Options.new()
	relay_options.max_packet_bytes = 512
	context.equal(
		fixture.relay.configure_packet_receiver(fixture.client, fixture.config, fixture.info, fixture.membership, fixture.adapter, receive, relay_options),
		F.Code.OK,
		"bind opaque relay",
	)
	var options: F.Options = F.Options.new()
	options.direct_silence_us = 6_000_000
	var fallback: F = fixture.fallback
	context.equal(
		fallback.configure_packet_receiver(fixture.direct, fixture.relay, fixture.membership, fixture.adapter, receive, options),
		F.Code.OK,
		"configure the large-room watch",
	)
	var source: int = M.M.uuid_to_peer_id(M.V)
	var direct: Dictionary = { "source": source, "channel": 0, "mode": 0, "bytes": PackedByteArray([1]) }
	fixture.mesh.transport.incoming.append(direct)
	fallback.enqueue_batch([U.new().packet(fixture, 10)])
	context.equal(fallback.poll(0).sent, 1, "first direct send starts the watch")
	var session: PackedByteArray = fixture.membership.handshake_message().session_id
	# A direct receipt at 1 us and a newer relay receipt at 2 us arm the reciprocal half.
	fixture.mesh.transport.incoming.append(direct)
	fallback.poll(1)
	context.equal(fixture.direct.last_received_us(M.V), 1, "direct receipt sets the routine clock")
	fixture.client.game_data_binary_received.emit(M.V, 1, U.E.encode(session, M.V, M.U, PackedByteArray([1])))
	fallback.poll(2)
	context.equal(fallback.status().relay_peers, [], "newer relay traffic alone does not select relay")
	fallback.poll(1_350_000)
	context.equal(fallback.status().relay_peers, [], "the reciprocal half stays above the measured 1.35 s gap")
	fallback.poll(2_845_000)
	context.equal(fallback.status().relay_peers, [], "the reciprocal half stays above the measured 2.845 s gap")
	fallback.poll(3_000_001)
	context.equal(fallback.status().relay_peers, [M.V], "the reciprocal half fires at its exact large-room boundary")
	U.new().destroy(fixture)


class ProofDirect:
	extends U.Direct
	var channel_id: int = 7
	var reply_token: PackedByteArray = PackedByteArray()
	var reply_at_us: int = -1
	var reply_consumed: bool = false
	var observed_reply: bool = false
	var primary_sends: int = 0
	var probe_sends: int = 0
	var probe_packets_sent: int = 0
	var probe_packets: Array[PackedByteArray] = []
	var drained: bool = true


	func matches_session(_membership, _adapter, _peer) -> bool:
		return true


	func status() -> Dictionary:
		return { "code": U.Direct.Code.OK, "pending_packets": 0, "pending_bytes": 0, "received_packets": 0, "received_bytes": 0, "rejected": 0 }


	func packet_limit() -> int:
		return 512


	func send_readiness(_identity: PackedByteArray, size: int) -> int:
		return U.Direct.Code.OK if size >= 1 and size <= 512 else U.Direct.Code.TOO_LARGE


	func channel_instance_id(_uuid: String, _ready_for_bytes: int = 0) -> int:
		return channel_id


	func sent_channel_instance_id(_uuid: String) -> int:
		return channel_id


	func enqueue_batch(packets: Array[U.P.Packet]) -> int:
		primary_sends += packets.size()
		return U.Direct.Code.OK


	func enqueue_probe_batch(packets: Array[U.P.Packet]) -> int:
		probe_sends += packets.size()
		probe_packets_sent += packets.size()
		for packet: U.P.Packet in packets:
			probe_packets.append(packet.bytes.duplicate())
		return U.Direct.Code.OK


	func poll(now_us: int, _next_token_factory: Callable = Callable()) -> U.Direct.Result:
		var result: U.Direct.Result = U.Direct.Result.new()
		observed_reply = not reply_consumed and reply_at_us >= 0 and now_us >= reply_at_us
		result.sent = primary_sends + probe_sends
		primary_sends = 0
		probe_sends = 0
		return result


	func accepted_quality_reply(_uuid: String, channel: int, token: PackedByteArray) -> bool:
		if observed_reply and channel == channel_id and token == reply_token:
			observed_reply = false
			reply_consumed = true
			return true
		return false


	func deliver_reply(token: PackedByteArray, at_us: int) -> void:
		reply_token = token.duplicate()
		reply_at_us = at_us
		reply_consumed = false


	func last_received_us(_uuid: String) -> int:
		return -1


	func receive_blocked() -> bool:
		return false


	func receive_drained() -> bool:
		return drained


	func idle() -> bool:
		return true


	func detach() -> void:
		pass


class FailedTransport:
	extends U.SelectiveTransport
	var send_error: Error = OK
	var read_error: Error = OK


	func put_packet(bytes: PackedByteArray) -> Error:
		return send_error if send_error != OK else super.put_packet(bytes)


	func get_packet_error() -> int:
		return read_error
