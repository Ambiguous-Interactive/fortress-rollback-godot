extends RefCounted

# Value: protects=the receive watch only from observable peer silence; fails_when=a retained inbound packet is counted as peer silence; seam=production fallback and direct adapters
const U = preload("res://tests/unit/test_signalfish_fallback.gd")
const F = U.F
const M = U.M
const I = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")


func cases() -> PackedStringArray:
	return PackedStringArray(["retained_receive", "unobserved_silence"])


func run_case(name: String, context: RefCounted) -> void:
	_silence_watch(context, name == "retained_receive")
	context.finish()


func _silence_watch(context: RefCounted, blocked: bool) -> void:
	var fixture: Dictionary = U.new().build(context)
	var accepted: Array[bool] = [false]
	var deliveries: Array[int] = [0]
	var receive: Callable = func(_sender: String, _bytes: PackedByteArray) -> int:
		deliveries[0] += 1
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
	var fallback: F = fixture.fallback
	context.equal(
		fallback.configure_packet_receiver(fixture.direct, fixture.relay, fixture.membership, fixture.adapter, receive, options),
		F.Code.OK,
		"opt in to direct receive watch",
	)
	fallback.enqueue_batch([U.new().packet(fixture, 10)])
	context.equal(fallback.poll(0).sent, 1, "first direct send starts the watch")
	if blocked:
		# The endpoint refuses the next inbound packet and the adapter retains it for retry:
		# the direct route delivered, but nothing behind the retained head can be observed.
		fixture.mesh.transport.incoming.append({ "source": M.M.uuid_to_peer_id(M.V), "channel": 0, "mode": 0, "bytes": PackedByteArray([7]) })
		context.equal(fallback.poll(9).code, F.Code.BACKPRESSURE, "retained inbound packet reports retryable pressure")
		context.equal(deliveries[0], 1, "the retained packet was offered to the endpoint")
		for now: int in [10, 15, 20, 25]:
			context.equal(fallback.poll(now).code, F.Code.BACKPRESSURE, "retained packet keeps the receive path blocked")
			context.equal(fallback.status().relay_peers, [], "a retained inbound packet is not peer silence")
		context.equal(deliveries[0], 5, "the retained head is offered again, not lost")
		accepted[0] = true
		context.equal(fallback.poll(30).code, F.Code.OK, "endpoint recovery accepts the retained packet")
		context.equal(fallback.status().relay_peers, [], "the delivered packet never authorized relay")
		# The accepted packet refreshes this sender's receipt clock, so only the exact window
		# boundary can prove the watch restarted. The recovery-gap suite owns the multi-peer case.
		fallback.poll(49)
		context.equal(fallback.status().relay_peers, [], "one microsecond below the restarted window stays direct")
		fallback.poll(50)
		context.equal(fallback.status().relay_peers, [M.V], "the restarted watch selects relay at its exact deadline")
	else:
		# Control: nothing is delivered at all, so the link is observably silent.
		for now: int in [10, 19]:
			fallback.poll(now)
			context.equal(fallback.status().relay_peers, [], "silence below the window stays direct")
		fallback.poll(20)
		context.equal(fallback.status().relay_peers, [M.V], "observable silence still selects relay at the window")
	fallback.detach()
	U.new().destroy(fixture)
