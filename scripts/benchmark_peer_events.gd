extends "res://scripts/benchmark_session_hot_path.gd"

const Fixture = preload("res://tests/unit/test_peer_session.gd")
const Context = preload("res://tests/runner/test_context.gd")
const Peer = preload("res://addons/fortress_rollback/core/peer_session.gd")
const Lifecycle = preload("res://addons/fortress_rollback/protocol/lifecycle_types.gd")
const InputEndpoint = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")
const EVENT_SAMPLES: int = 101
const EVENT_CAPACITY: int = 2


func _initialize() -> void:
	var reports: Array[Dictionary] = []
	for workload: String in ["empty", "full", "overflow"]:
		var times: Array[int] = []
		var kinds: PackedStringArray
		for repetition: int in range(EVENT_SAMPLES + 1):
			var sample: Dictionary = _event_drain(workload)
			if sample.is_empty():
				return
			kinds = sample["kinds"]
			if repetition > 0:
				times.append(sample["usec"])
		var row: Dictionary = {
			"workload": workload,
			"events": kinds,
			"samples": EVENT_SAMPLES,
			"elapsed_us": times,
			"p50_us": _percentile(times, 50),
			"p95_us": _percentile(times, 95),
			"p99_us": _percentile(times, 99),
		}
		reports.append(row)
	print(JSON.stringify({ "engine": Engine.get_version_info().string, "event_capacity": EVENT_CAPACITY, "warmups": 1, "reports": reports }))
	quit()


func _event_drain(workload: String) -> Dictionary:
	var fixture: Fixture = Fixture.new()
	var context: Context = Context.new(1)
	var options: Lifecycle.Options = Lifecycle.Options.new()
	options.max_events = EVENT_CAPACITY
	var mesh: Dictionary = fixture._build(context, 2, 0, false, 128, true, false, 8, options)
	var local: Peer = mesh.peers[0]
	var remote: Peer = mesh.peers[1]
	var expected: PackedStringArray = PackedStringArray()
	var reason: int = Types.Code.OK
	var before: PackedByteArray = mesh.games[0].game.bytes()
	if workload != "empty":
		# An actual peer interruption and renewed contact fill the event inventory.
		var interrupted_at: int = options.disconnect_notify_us + 1
		context.equal(local.poll(interrupted_at), InputEndpoint.Code.OK, "interrupt local")
		context.equal(remote.poll(interrupted_at), InputEndpoint.Code.OK, "produce remote contact")
		for packet: Dictionary in fixture._drain(mesh):
			if packet.from == 1:
				context.equal(local.receive(packet.bytes, fixture._id(1), interrupted_at), InputEndpoint.Code.OK, "resume local")
		expected = PackedStringArray(["network_interrupted", "network_resumed"])
		if workload == "overflow":
			local.poll(interrupted_at * 2 + 1)
			expected.append("event_capacity_exceeded")
			reason = Types.Code.PROTOCOL_FAILED
	var start: int = Time.get_ticks_usec()
	var events: Array[Dictionary] = local.drain_events()
	var elapsed: int = Time.get_ticks_usec() - start
	var kinds: PackedStringArray = PackedStringArray()
	for event: Dictionary in events:
		kinds.append(event.kind)
	context.equal(kinds, expected, "owned event kinds and order")
	context.equal(local.status().reason, reason, "only overflow terminates")
	context.equal(local.drain_events().size(), 0, "second drain is empty")
	context.equal(mesh.games[0].game.bytes(), before, "event publication preserves canonical gameplay state")
	if not context.failures.is_empty():
		_fail("event benchmark %s disagrees with the lifecycle contract: %s" % [workload, context.failures])
		return { }
	return { "kinds": kinds, "usec": elapsed }
