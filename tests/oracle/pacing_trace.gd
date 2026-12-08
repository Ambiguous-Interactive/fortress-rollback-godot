extends SceneTree

const Fixture = preload("res://tests/unit/test_peer_session.gd")
const Context = preload("res://tests/runner/test_context.gd")
const Codec = preload("res://addons/fortress_rollback/protocol/protocol_codec.gd")
const I = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")
const L = preload("res://addons/fortress_rollback/protocol/lifecycle_types.gd")
const T = preload("res://addons/fortress_rollback/protocol/protocol_types.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")
const Queue = preload("res://addons/fortress_rollback/core/input_queue.gd")
const Peer = preload("res://addons/fortress_rollback/core/peer_session.gd")

const PLAYERS: int = 5
const FRAMES_BEFORE_DEPARTURE: int = 66

var _context: RefCounted = Context.new(1701)
var _fixture: RefCounted = Fixture.new()
var _mesh: Dictionary
var _host: Peer


func _initialize() -> void:
	var options: L.Options = L.Options.new()
	options.time_sync_window = 2
	options.quality_report_interval_us = 1000
	options.disconnect_behavior = L.Disconnect.CONTINUE
	_mesh = _fixture._build(_context, PLAYERS, 0, true, 128, true, false, 8, options, 0)
	_host = _mesh.peers[0]
	var rows: Array[Dictionary] = [_observe("initial")]
	for frame: int in range(FRAMES_BEFORE_DEPARTURE):
		_mesh.now += 1001
		_deliver_quality(frame)
		_fixture._tick(_context, _mesh)
		rows.append(_observe("step"))
		_exchange()
	for remote: int in [2, 1]:
		var leaving: Peer = _mesh.peers[remote]
		_context.equal(leaving.close(_mesh.now), I.Code.OK, "close real remote")
		_exchange(remote)
		rows.append(_observe("depart", remote))
	var frame: int = _host.status().current_frame
	_context.equal(_host.step(_mesh.now, _fixture._inputs(_mesh, 0)).code, Types.Code.OK, "advance after the last departure")
	rows.append(_observe("step"))
	var inputs: Types.FrameInputs = _host.confirmed_inputs(frame)
	_context.equal(inputs != null, true, "solo continuation confirms the first frame after retirement")
	if inputs != null:
		for slot: int in range(PLAYERS):
			var expected: int = Queue.Status.DISCONNECTED if _mesh.owners[slot] != 0 else Queue.Status.CONFIRMED
			_context.equal(inputs.read(slot).status, expected, "retirement status of slot %d" % slot)
	if not _context.failures.is_empty():
		printerr(JSON.stringify(_context.failures))
		quit(1)
		return
	print("FORTRESS_PACING_RESULT " + JSON.stringify(rows))
	quit(0)


func _deliver_quality(frame: int) -> void:
	for remote: int in [1, 2]:
		_context.equal(_mesh.peers[remote].poll(_mesh.now), I.Code.OK, "remote queues a quality report")
	var limits: T.Limits = T.Limits.new()
	limits.player_count = PLAYERS
	limits.input_width = 4
	var reports: Array[int] = []
	var packets: Array[Dictionary] = _fixture._drain(_mesh)
	for packet: Dictionary in packets:
		var decoded: T.Result = Codec.decode(packet.bytes, limits)
		_context.equal(decoded.code, T.Code.OK, "decode emitted packet")
		if decoded.code != T.Code.OK:
			continue
		if packet.to == 0 and decoded.message.kind == T.Kind.QUALITY_REPORT:
			if packet.from == 1:
				decoded.message.frame_advantage = [-7, -8][frame] if frame < 2 else (14 if frame % 2 == 0 else -4)
			else:
				decoded.message.frame_advantage = -11 if frame == 0 else -12
			var encoded: T.Result = Codec.encode(decoded.message, limits)
			_context.equal(encoded.code, T.Code.OK, "encode controlled quality estimate")
			packet.bytes = encoded.bytes
			reports.append(packet.from)
	_fixture._deliver(_context, _mesh, packets)
	reports.sort()
	_context.equal(reports, [1, 2], "both endpoints supplied a quality report")


func _exchange(already_retired: int = 0) -> void:
	for _round: int in range(12):
		var packets: Array[Dictionary] = _fixture._drain(_mesh)
		if packets.is_empty():
			return
		# The host observes departure through GOODBYE. No new packets go to closed peers.
		if already_retired != 0:
			packets = packets.filter(
				func(packet: Dictionary) -> bool:
					return packet.to < already_retired,
			)
		_fixture._deliver(_context, _mesh, packets)
	_context.equal(_fixture._drain(_mesh).is_empty(), true, "exchange drains within twelve rounds")


func _observe(kind: String, target: int = 0) -> Dictionary:
	var network: Dictionary = _host.network_status()
	var diagnostics: Dictionary = _host.diagnostics()
	_context.equal(network.state, "running", "host remains live")
	var peers: Array[Dictionary] = []
	var identities: Array[PackedByteArray] = _host.peer_ids()
	for index: int in range(identities.size()):
		var endpoint: Dictionary = network.peers[identities[index].hex_encode()]
		var diagnostic: Dictionary = diagnostics.peers[index]
		_context.equal(identities[index], _fixture._id(index + 1), "stable endpoint identity")
		_context.equal(diagnostic.average_frame_advantage, endpoint.average_frame_advantage, "diagnostic endpoint average agrees")
		var observation: Dictionary = {
			"local": endpoint.local_frame_advantage,
			"remote": endpoint.remote_frame_advantage,
			"local_window": endpoint.local_advantages,
			"remote_window": endpoint.remote_advantages,
			"average": endpoint.average_frame_advantage,
			"sample_frame": endpoint.last_submitted_frame,
			"active": not diagnostic.get("dropped", false) and not diagnostic.get("departed", false),
			"handles": Array(endpoint.remote_players),
		}
		peers.append(observation)
	var advice: Array[int] = []
	var dropped: Array[int] = []
	for event: Dictionary in _host.drain_events():
		if event.kind == "wait_recommendation":
			advice.append(event.skip_frames)
		elif event.kind == "peer_dropped":
			dropped.append(event.peer[0] - 1)
	return {
		"kind": kind,
		"target": target,
		"frame": diagnostics.current_frame,
		"peers": peers,
		"aggregate": network.frames_ahead,
		"diagnostic_aggregate": diagnostics.frames_ahead,
		"advice": advice,
		"dropped": dropped,
	}
