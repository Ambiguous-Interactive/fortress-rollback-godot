extends RefCounted

# Value: protects=one link's silence fallback from another link's send refusal; fails_when=aggregate send backpressure restarts every watch; seam=production fallback
const U = preload("res://tests/unit/test_signalfish_fallback.gd")
const F = U.F
const M = U.M
const I = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")
const P = preload("res://addons/fortress_rollback/core/peer_session.gd")


func cases() -> PackedStringArray:
	return PackedStringArray(["send_refusal_keeps_silence"])


func run_case(_name: String, context: RefCounted) -> void:
	var fixture: Dictionary = U.new().build(context, true)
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
	options.max_routes_per_poll = 2
	var fallback: F = fixture.fallback
	context.equal(
		fallback.configure_packet_receiver(fixture.direct, fixture.relay, fixture.membership, fixture.adapter, receive, options),
		F.Code.OK,
		"opt in to direct receive watch",
	)
	# Two links start watched in one poll. W's channel refuses every send from then on.
	var transport: U.SelectiveTransport = fixture.mesh.transport
	transport.busy_target = M.M.uuid_to_peer_id(M.W)
	var to_v: P.Packet = P.Packet.new(fixture.membership.identity(M.V), PackedByteArray([10]))
	var to_w: P.Packet = P.Packet.new(fixture.membership.identity(M.W), PackedByteArray([11]))
	fallback.enqueue_batch([to_v, to_w])
	context.equal(fallback.poll(0).sent, 1, "only the healthy link accepts the first send")
	for now: int in [10, 19]:
		fallback.poll(now)
		context.equal(fallback.status().relay_peers, [], "silence below the window stays direct")
	# V never delivers. W's refusals must not hide V's observable silence.
	fallback.poll(20)
	context.equal(fallback.status().relay_peers.has(M.V), true, "a send refusal on one link cannot suppress another link's fallback")
	context.finish()
	fallback.detach()
	U.new().destroy(fixture)
