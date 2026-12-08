extends RefCounted

# Value: protects=the receive watch only from observable peer silence; fails_when=an unread interval counts for any peer; seam=production fallback and direct adapters
const U = preload("res://tests/unit/test_signalfish_fallback.gd")
const F = U.F
const M = U.M
const I = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")
const P = preload("res://addons/fortress_rollback/core/peer_session.gd")


func cases() -> PackedStringArray:
	return PackedStringArray(["other_peer_recovery_gap", "within_poll_block"])


func run_case(name: String, context: RefCounted) -> void:
	if name == "within_poll_block":
		_within_poll_block(context)
	else:
		_other_peer_recovery_gap(context)
	context.finish()


## The poll that first retains a refused packet read only up to that packet, so the pause
## before it is unobserved for every peer behind the retained head.
func _within_poll_block(context: RefCounted) -> void:
	var fixture: Dictionary = U.new().build(context, true)
	var accepted: Array[bool] = [false]
	var receive: Callable = func(_sender: String, _bytes: PackedByteArray) -> int:
		return I.Code.OK if accepted[0] else I.Code.BACKPRESSURE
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
	options.max_routes_per_poll = 2
	var fallback: F = fixture.fallback
	context.equal(
		fallback.configure_packet_receiver(fixture.direct, fixture.relay, fixture.membership, fixture.adapter, receive, options),
		F.Code.OK,
		"opt in to direct receive watch",
	)
	var to_v: P.Packet = P.Packet.new(fixture.membership.identity(M.V), PackedByteArray([10]))
	var to_w: P.Packet = P.Packet.new(fixture.membership.identity(M.W), PackedByteArray([11]))
	fallback.enqueue_batch([to_v, to_w])
	context.equal(fallback.poll(0).sent, 2, "first direct sends start both watches")
	fixture.mesh.transport.incoming.append({ "source": M.M.uuid_to_peer_id(M.V), "channel": 0, "mode": 0, "bytes": PackedByteArray([7]) })
	context.equal(fallback.poll(200).code, F.Code.BACKPRESSURE, "the poll that retains a packet reports pressure")
	context.equal(fallback.status().relay_peers, [], "the blocking poll cannot count the pause before it")
	accepted[0] = true
	context.equal(fallback.poll(400).code, F.Code.OK, "the endpoint accepts the retained packet")
	context.equal(fallback.status().relay_peers, [], "the clearing poll cannot count the unread gap either")
	fallback.poll(419)
	context.equal(fallback.status().relay_peers, [], "silence below the window stays direct after clearing")
	fallback.poll(420)
	var resumed: Array = fallback.status().relay_peers.duplicate()
	resumed.sort()
	context.equal(resumed, [M.V, M.W], "the restarted watches still select relay at the window")
	fallback.detach()
	U.new().destroy(fixture)


func _other_peer_recovery_gap(context: RefCounted) -> void:
	var fixture: Dictionary = U.new().build(context, true)
	var accepted: Array[bool] = [false]
	var receive: Callable = func(_sender: String, _bytes: PackedByteArray) -> int:
		return I.Code.OK if accepted[0] else I.Code.BACKPRESSURE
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
	options.max_routes_per_poll = 2
	var fallback: F = fixture.fallback
	context.equal(
		fallback.configure_packet_receiver(fixture.direct, fixture.relay, fixture.membership, fixture.adapter, receive, options),
		F.Code.OK,
		"opt in to direct receive watch",
	)
	# One packet to each of the two remotes starts both watches in one poll.
	var to_v: P.Packet = P.Packet.new(fixture.membership.identity(M.V), PackedByteArray([10]))
	var to_w: P.Packet = P.Packet.new(fixture.membership.identity(M.W), PackedByteArray([11]))
	fallback.enqueue_batch([to_v, to_w])
	context.equal(fallback.poll(0).sent, 2, "first direct sends start both watches")
	# A packet from one remote arrives and is retained by the refusing endpoint.
	fixture.mesh.transport.incoming.append({ "source": M.M.uuid_to_peer_id(M.V), "channel": 0, "mode": 0, "bytes": PackedByteArray([7]) })
	context.equal(fallback.poll(9).code, F.Code.BACKPRESSURE, "retained inbound packet reports retryable pressure")
	for now: int in [10, 19]:
		context.equal(fallback.poll(now).code, F.Code.BACKPRESSURE, "retained packet keeps the receive path blocked")
		context.equal(fallback.status().relay_peers, [], "a retained inbound packet is not peer silence")
	# The endpoint recovers only on a poll after a long unread gap. Accepting the retained
	# packet refreshes its sender only; the other remote's watch must restart too.
	accepted[0] = true
	context.equal(fallback.poll(200).code, F.Code.OK, "endpoint recovery accepts the retained packet")
	context.equal(fallback.status().relay_peers, [], "the recovery poll cannot count the unread gap for any peer")
	fallback.poll(219)
	context.equal(fallback.status().relay_peers, [], "silence below the window stays direct after recovery")
	fallback.poll(220)
	var resumed: Array = fallback.status().relay_peers.duplicate()
	resumed.sort()
	context.equal(resumed, [M.V, M.W], "both restarted watches select relay at the window")
	fallback.detach()
	U.new().destroy(fixture)
