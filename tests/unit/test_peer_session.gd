extends RefCounted

# Value: protects=mesh confirmation and retained retransmission; fails_when=partial publication advances or lost input never recovers; why_new=first byte session; seam=none
const Codec = preload("res://addons/fortress_rollback/protocol/protocol_codec.gd")
const Peer = preload("res://addons/fortress_rollback/core/peer_session.gd")
const Config = preload("res://addons/fortress_rollback/core/config.gd")
const Driver = preload("res://addons/fortress_rollback/core/driver.gd")
const Types = preload("res://addons/fortress_rollback/core/session_types.gd")
const T = preload("res://addons/fortress_rollback/protocol/protocol_types.gd")
const H = preload("res://addons/fortress_rollback/protocol/handshake_types.gd")
const I = preload("res://addons/fortress_rollback/protocol/input_endpoint_types.gd")
const L = preload("res://addons/fortress_rollback/protocol/lifecycle_types.gd")
const Game = preload("res://tests/oracle/p2p_game.gd")
const Reference = preload("res://tests/oracle/reference_game.gd")
const Queue = preload("res://addons/fortress_rollback/core/input_queue.gd")
const Replay = preload("res://addons/fortress_rollback/core/replay.gd")
const Player = preload("res://addons/fortress_rollback/core/replay_player.gd")
const FAIR_HANDSHAKE_RETRY_US: int = 1000
const FAIR_HANDSHAKE_TICK_US: int = 1000
const FAIR_HANDSHAKE_ROUNDTRIPS: int = 2
const FAIR_HANDSHAKE_MAX_TICKS: int = 24
const FAIR_HANDSHAKE_RETRY_BOUND: int = 8


func cases() -> PackedStringArray:
	return PackedStringArray(
		[
			"mesh",
			"loss",
			"multiple_locals",
			"backpressure",
			"ingress",
			"partial_publication",
			"reentry",
			"begin_preflight",
			"long_runtime",
			"bounded_soak",
			"request_mismatch",
			"reply_mismatch",
			"low_windows",
			"packet_service",
			"scheduled_inputs",
			"role_registry",
			"delayed_peers",
			"raised_frontier",
			"confirmed_input_lookup",
			"synchronization_events",
			"synchronization_timeout",
			"handshake_fair_delivery",
			"decode_preflight",
			"caller_departure_requests",
			"gossip_disconnect_fold",
			"step_service_surface",
			"pending_output_boundary",
			"max_width_record_replay",
		]
	)


func run_case(name: String, context: RefCounted) -> void:
	match name:
		"mesh":
			for count: int in range(2, 9):
				_run_mesh(context, count, 0, false)
		"loss":
			_run_mesh(context, 2, 2, true)
		"multiple_locals":
			_multiple(context)
		"backpressure":
			_backpressure(context)
		"ingress":
			_ingress(context)
		"partial_publication":
			_partial_publication(context)
		"reentry":
			_reentry(context)
		"begin_preflight":
			_begin_preflight(context)
		"long_runtime":
			_long_runtime(context)
		"bounded_soak":
			_bounded_soak(context)
		"request_mismatch":
			_request_mismatch(context)
		"reply_mismatch":
			_reply_mismatch(context)
		"low_windows":
			_low_windows(context)
		"packet_service":
			_packet_service(context)
		"scheduled_inputs":
			_scheduled_inputs(context)
		"role_registry":
			_role_registry(context)
		"delayed_peers":
			_delayed_peers(context)
		"raised_frontier":
			_raised_frontier(context)
		"confirmed_input_lookup":
			_confirmed_input_lookup(context)
		"synchronization_events":
			_synchronization_events(context)
		"synchronization_timeout":
			_synchronization_timeout(context)
		"handshake_fair_delivery":
			_handshake_fair_delivery(context)
		"decode_preflight":
			_decode_preflight(context)
		"caller_departure_requests":
			_caller_departure_requests(context)
		"gossip_disconnect_fold":
			_gossip_disconnect_fold(context)
		"step_service_surface":
			_step_service_surface(context)
		"pending_output_boundary":
			_pending_output_boundary(context)
		"max_width_record_replay":
			_max_width_record_replay(context)
	context.finish()


func _id(value: int, width: int = 8) -> PackedByteArray:
	var result: PackedByteArray = PackedByteArray()
	result.resize(width)
	result[0] = value + 1
	return result


func _build(
	context: RefCounted,
	count: int,
	delay: int = 0,
	multiple: bool = false,
	pending: int = 128,
	start: bool = true,
	reentry: bool = false,
	window: int = 8,
	lifecycle_options: Variant = null,
	checksum_interval: int = 60,
	trace_frames: int = 0,
	game_override: RefCounted = null,
	queue_capacity: int = 128,
	replay_frames: int = 0,
	expert: bool = false,
	delays: Variant = null,
	handshake: H.Options = null,
	game_script: Script = null,
	input_options: I.Options = null,
	checksums_enabled: bool = true,
) -> Dictionary:
	# Existing P3 fixtures isolate input/ACK traffic; lifecycle fixtures opt in.
	if lifecycle_options == null:
		lifecycle_options = L.Options.new()
		lifecycle_options.enabled = false
	if handshake == null:
		handshake = H.Options.new()
		handshake.roundtrips = 1
	var peers: Array[Peer] = []
	var games: Array[RefCounted] = []
	var owners: PackedInt32Array = PackedInt32Array()
	for slot: int in range(count):
		owners.append(slot / 2 if multiple else slot)
	var peer_count: int = (count + 1) / 2 if multiple else count
	for player: int in range(peer_count):
		var config: Config = Config.new()
		config.player_count = count
		config.local_players.clear()
		for slot: int in range(count):
			if owners[slot] == player:
				config.local_players.append(slot)
		# Change declaration order without changing the roster slots on the wire.
		if multiple and player == 0:
			config.local_players.reverse()
		config.input_width = 4
		config.neutral_input = PackedByteArray([0, 0, 0, 0])
		config.input_delay = delays[player] if delays != null else delay
		config.queue_capacity = queue_capacity
		config.max_prediction_frames = window
		config.history_slots = window + 1
		config.check_distance = 0
		config.sync_test = false
		config.checksums_enabled = checksums_enabled
		config.max_snapshot_bytes = 4 * (count + 3)
		config.replay_max_frames = replay_frames
		config.storage_budget_bytes = 1048576
		config.diagnostic_trace_frames = trace_frames
		config.diagnostic_seed = "2"
		config.diagnostic_version = "p2p-reference-v1"
		config.diagnostic_replay_command = ""
		var local: T.Message = T.Message.new()
		local.kind = T.Kind.SYNC_REQUEST
		local.sender_id = _id(player)
		local.connection_id = _id(player + 20)
		local.session_id = _id(90, 16)
		local.config.player_count = count
		local.config.input_width = 4
		local.config.input_delay = delays[player] if delays != null else delay
		local.config.queue_capacity = queue_capacity
		local.config.max_prediction = window
		local.config.desync_interval = checksum_interval
		local.config.neutral_input = config.neutral_input.duplicate()
		local.config.roster.clear()
		for owner: int in owners:
			local.config.roster.append(_id(owner))
		var input: I.Options = input_options if input_options != null else I.Options.new()
		input.max_pending_frames = pending
		var game: RefCounted = ReentryGame.new(count) if reentry else Game.new(count)
		if not reentry and game_script != null:
			game = game_script.new(count)
		if player == 0 and game_override != null:
			game = game_override
		var peer: Peer = Peer.new()
		var configured: int = (
			peer.configure_expert(config, local, handshake, input, lifecycle_options) if expert else peer.configure(config, local, game, handshake, input, lifecycle_options)
		)
		context.equal(configured, I.Code.OK, "configure mesh")
		if reentry:
			game.peer = weakref(peer)
			game.context = context
		peers.append(peer)
		games.append(game)
		var tokens: Array[PackedByteArray] = []
		for remote: PackedByteArray in peer.peer_ids():
			tokens.append(_id(remote[0] + player * 8, 16))
		if start:
			context.equal(peer.begin(0, tokens), I.Code.OK, "begin mesh")
	var mesh: Dictionary = { "peers": peers, "games": games, "owners": owners, "now": 0 }
	if not start:
		return mesh
	for iteration: int in range(6):
		_deliver(context, mesh, _drain(mesh))
	for peer: Peer in peers:
		context.equal(peer.network_status().state, "running", "handshake reached running")
		peer.drain_events()
	return mesh


func _sample(player: int, frame: int) -> PackedByteArray:
	var bytes: PackedByteArray = PackedByteArray([0, 0, 0, 0])
	bytes.encode_s32(0, (mini(frame, 3) + 1) * (player + 1))
	return bytes


func _inputs(mesh: Dictionary, peer: int) -> Array[Driver.LocalInput]:
	var result: Array[Driver.LocalInput] = []
	var frame: int = mesh.peers[peer].status().current_frame
	for slot: int in range(mesh.owners.size()):
		if mesh.owners[slot] == peer:
			result.append(Driver.LocalInput.new(slot, frame, _sample(slot, frame)))
	return result


func _drain(mesh: Dictionary) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for source: int in range(mesh.peers.size()):
		for packet: Peer.Packet in mesh.peers[source].drain_outbox():
			result.append({ "from": source, "to": packet.to[0] - 1, "bytes": packet.bytes })
	return result


func _deliver(context: RefCounted, mesh: Dictionary, packets: Array[Dictionary]) -> void:
	for packet: Dictionary in packets:
		context.equal(mesh.peers[packet.to].receive(packet.bytes, _id(packet.from), mesh.now), I.Code.OK, "deliver encoded packet")


## The packets a closed peer never receives; its survivors keep everything else.
func _excluding(packets: Array[Dictionary], peer: int) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for packet: Dictionary in packets:
		if packet.to == peer:
			continue
		result.append(packet)
	return result


# Value: protects=public handshake payload and order; fails_when=peer translation drops a progress field; why_new=endpoint tests precede attribution; seam=none
func _synchronization_events(context: RefCounted) -> void:
	var handshake: H.Options = H.Options.new()
	handshake.roundtrips = 4
	var mesh: Dictionary = _build(context, 2, 0, false, 128, false, false, 8, null, 60, 0, null, 128, 0, false, null, handshake)
	for index: int in range(2):
		var peer: Peer = mesh.peers[index]
		context.equal(peer.begin(100000, [_id(index, 16)]), I.Code.OK, "start handshake at 100 ms")
	# Drop the first request from each peer so sends and accepted replies differ.
	context.equal(_drain(mesh).size(), 2, "one initial request from each peer")
	for index: int in range(2):
		var peer: Peer = mesh.peers[index]
		context.equal(peer.poll(301000, [_id(index + 2, 16)]), I.Code.OK, "retry after 201 ms")
		context.equal(peer.drain_events(), [], "sending a retry reports no completed roundtrip")
	for roundtrip: int in range(4):
		mesh.now = 310000 + 25000 * roundtrip
		_deliver(context, mesh, _drain(mesh))
		mesh.now += 15500
		var replies: Array[Dictionary] = _drain(mesh)
		context.equal(replies.size(), 2, "one encoded reply from each peer")
		for packet: Dictionary in replies:
			var peer: Peer = mesh.peers[packet.to]
			var next_token: PackedByteArray = _id(4 + 2 * roundtrip + packet.to, 16)
			context.equal(peer.receive(packet.bytes, _id(packet.from), mesh.now, next_token), I.Code.OK, "accept reply")
		for index: int in range(2):
			var peer: Peer = mesh.peers[index]
			context.equal(peer.network_status().state, "running" if roundtrip == 3 else "synchronizing", "state after roundtrip %d" % (roundtrip + 1))
			if roundtrip == 0:
				var first_progress: Array[Dictionary] = [{ "kind": "synchronizing", "peer": _id(1 - index), "total": 4, "count": 1, "total_requests_sent": 2, "elapsed_ms": 225 }]
				context.equal(peer.drain_events(), first_progress, "public progress before completion for peer %d" % index)
	for index: int in range(2):
		var peer: Peer = mesh.peers[index]
		var remote: PackedByteArray = _id(1 - index)
		var expected: Array[Dictionary] = [
			{ "kind": "synchronizing", "peer": remote, "total": 4, "count": 2, "total_requests_sent": 3, "elapsed_ms": 250 },
			{ "kind": "synchronizing", "peer": remote, "total": 4, "count": 3, "total_requests_sent": 4, "elapsed_ms": 275 },
			{ "kind": "synchronized", "peer": remote },
		]
		context.equal(peer.drain_events(), expected, "public synchronization payload and order for peer %d" % index)
		context.equal(peer.drain_events(), [], "synchronization drain consumes events")


# Value: protects=public timeout payload and recovery; fails_when=deadline is inclusive or timeout stops synchronization; why_new=endpoint has no public peer ID; seam=none
func _synchronization_timeout(context: RefCounted) -> void:
	# The second deadline crosses a millisecond boundary on the first late poll.
	_timeout_exchange(context, 37500, 37)
	_timeout_exchange(context, 37999, 38)


# Value: protects=bounded fair handshake/sticky mismatch; fails_when=no retry/loss or mismatch reaches running/unoriented; why_new=no fair-delivery witness; seam=none
func _handshake_fair_delivery(context: RefCounted) -> void:
	_fair_handshake_case(context, false)
	_fair_handshake_case(context, true)


func _fair_handshake_case(context: RefCounted, mismatching: bool) -> void:
	var mesh: Dictionary = _fair_handshake_mesh(context, mismatching)
	if mesh.is_empty():
		return
	var transport: Dictionary = {
		"limits": mesh.limits,
		"in_flight": [],
		"orders": { },
		"replies": { },
		"last_delivered": { },
		"token_counter": 0,
		"sequence": 0,
		"lost": 0,
		"duplicated": 0,
		"reordered": 0,
		"retries": 0,
		"delivered": 0,
		"post_terminal": 0,
		"terminal_polls": 0,
		"ever_running": false,
		"mismatching": mismatching,
		"ticks": 0,
	}
	for index: int in range(2):
		var token: PackedByteArray = _fair_token(transport)
		context.equal(mesh.peers[index].begin(0, [token]), I.Code.OK, "fair handshake begins peer %d" % index)
		_fair_emit(context, mesh, transport, index, 0, "begin")
	var events: Array[Dictionary] = []
	var reached_tick: int = -1
	var first_incompatible_tick: int = -1
	for tick: int in range(1, FAIR_HANDSHAKE_MAX_TICKS + 1):
		transport.ticks = tick
		var now: int = tick * FAIR_HANDSHAKE_TICK_US
		for index: int in range(2):
			var peer: Peer = mesh.peers[index]
			var poll_token: PackedByteArray = _fair_token(transport)
			var code: int = peer.poll(now, [poll_token])
			if mismatching and peer.network_status().state == "terminated":
				transport.terminal_polls = int(transport.terminal_polls) + 1
				context.equal(code, I.Code.TERMINATED, "terminated mismatch peer refuses later poll")
			else:
				context.equal(code, I.Code.OK, "fair handshake poll succeeds tick %d" % tick)
			_fair_emit(context, mesh, transport, index, tick, "poll")
		_fair_deliver(context, mesh, transport, tick)
		for index: int in range(2):
			var peer: Peer = mesh.peers[index]
			if peer.network_status().state == "running":
				transport.ever_running = true
			for event: Dictionary in peer.drain_events():
				events.append({ "peer": index, "event": event })
				if event.get("kind", "") == "incompatible" and first_incompatible_tick < 0:
					first_incompatible_tick = tick
		if not mismatching and mesh.peers[0].network_status().state == "running" and mesh.peers[1].network_status().state == "running":
			reached_tick = tick
			break
	context.equal(int(transport.lost) > 0, true, "fair transport drops at least one encoded request")
	context.equal(int(transport.duplicated) > 0, true, "fair transport duplicates at least one encoded reply")
	context.equal(int(transport.reordered) > 0, true, "fair transport reorders at least one delivery")
	context.equal(int(transport.retries) > 0, true, "fair handshake poll emits retries")
	context.equal(int(transport.lost) <= FAIR_HANDSHAKE_RETRY_BOUND, true, "fair transport loss stays bounded")
	context.equal(int(transport.duplicated) <= FAIR_HANDSHAKE_RETRY_BOUND, true, "fair transport duplication stays bounded")
	context.equal(int(transport.reordered) <= FAIR_HANDSHAKE_RETRY_BOUND, true, "fair transport reordering stays bounded")
	context.equal(int(transport.retries) <= FAIR_HANDSHAKE_RETRY_BOUND, true, "fair handshake retries stay bounded")
	context.equal(int(transport.delivered) > 0, true, "fair transport delivers encoded packets")
	if not mismatching:
		context.equal(reached_tick > 0 and reached_tick <= FAIR_HANDSHAKE_MAX_TICKS, true, "matching peers reach running within bounded ticks")
		for index: int in range(2):
			var kinds: Array[String] = []
			for record: Dictionary in events:
				if int(record.peer) == index:
					kinds.append(str(record.event.get("kind", "")))
			var progress_at: int = kinds.find("synchronizing")
			var complete_at: int = kinds.find("synchronized")
			context.equal(progress_at >= 0, true, "matching peer %d reports progress before completion" % index)
			context.equal(complete_at > progress_at, true, "matching peer %d completes after progress" % index)
			context.equal(kinds.count("synchronized"), 1, "matching peer %d publishes exactly one synchronized event" % index)
			context.equal(kinds.count("incompatible"), 0, "matching peer %d publishes no incompatibility" % index)
			context.equal(kinds.size(), complete_at + 1, "matching peer %d publishes no event after completion" % index)
		for index: int in range(2):
			var peer: Peer = mesh.peers[index]
			context.equal(peer.network_status().state, "running", "matching peer %d reaches running" % index)
			context.equal(peer.status().reason, Types.Code.OK, "matching peer %d has no failure" % index)
			context.equal(peer.diagnostics().failure, { }, "matching peer %d diagnostics carry no failure" % index)
		return
	context.equal(int(transport.ever_running), 0, "mismatched peers never reach running")
	context.equal(int(transport.post_terminal) > 0, true, "late mismatch traffic targets terminated peers")
	context.equal(int(transport.terminal_polls) > 0, true, "terminated mismatch peers refuse later polls")
	context.equal(first_incompatible_tick > 0 and first_incompatible_tick < int(transport.ticks), true, "mismatch stays sticky through later ticks")
	context.equal(int(transport.ticks), FAIR_HANDSHAKE_MAX_TICKS, "mismatch runs through the bounded sticky tail")
	for index: int in range(2):
		var peer: Peer = mesh.peers[index]
		context.equal(peer.network_status().state, "terminated", "mismatching peer %d terminates" % index)
		context.equal(peer.network_status().state == "running", false, "mismatching peer %d stays out of running" % index)
		context.equal(peer.status().reason, Types.Code.PROTOCOL_FAILED, "mismatching peer %d reports protocol failure" % index)
		var expected_reason: Dictionary = { "field": "fps", "ours": 60 if index == 0 else 61, "theirs": 61 if index == 0 else 60 }
		var incompatible_events: Array[Dictionary] = []
		var other_events: int = 0
		for record: Dictionary in events:
			if int(record.peer) != index:
				continue
			var event: Dictionary = record.event
			if event.get("kind", "") == "incompatible":
				incompatible_events.append(event)
			else:
				other_events += 1
		context.equal(incompatible_events.size(), 1, "mismatching peer %d publishes one incompatibility" % index)
		if incompatible_events.size() == 1:
			context.equal(incompatible_events[0].get("peer"), _id(1 - index), "incompatibility identifies the remote peer")
			context.equal(incompatible_events[0].get("reason"), expected_reason, "incompatibility reason preserves orientation")
		context.equal(other_events, 0, "mismatch publishes no other handshake events")
		context.equal(peer.diagnostics().failure, { "kind": "incompatible", "field": "fps", "peer_index": 0 }, "mismatching peer %d retains sanitized failure diagnostics" % index)


func _fair_handshake_mesh(context: RefCounted, mismatching: bool) -> Dictionary:
	var peers: Array[Peer] = []
	var lifecycle: L.Options = L.Options.new()
	lifecycle.enabled = false
	var limits: T.Limits = T.Limits.new()
	limits.player_count = 2
	limits.input_width = 4
	limits.max_packet_bytes = 65536
	for player: int in range(2):
		var config: Config = Config.new()
		config.player_count = 2
		config.local_players = PackedInt32Array([player])
		config.input_width = 4
		config.neutral_input = PackedByteArray([0, 0, 0, 0])
		config.input_delay = 0
		config.queue_capacity = 128
		config.max_prediction_frames = 8
		config.history_slots = 9
		config.check_distance = 0
		config.sync_test = false
		config.max_snapshot_bytes = 20
		config.storage_budget_bytes = 1048576
		var local: T.Message = T.Message.new()
		local.kind = T.Kind.SYNC_REQUEST
		local.sender_id = _id(player)
		local.connection_id = _id(player + 20)
		local.session_id = _id(90, 16)
		local.config.player_count = 2
		local.config.input_width = 4
		local.config.input_delay = 0
		local.config.max_prediction = 8
		local.config.queue_capacity = 128
		local.config.desync_interval = 60
		local.config.neutral_input = PackedByteArray([0, 0, 0, 0])
		local.config.fps = 61 if mismatching and player == 1 else 60
		local.config.roster.clear()
		local.config.roster.append(_id(0))
		local.config.roster.append(_id(1))
		var handshake: H.Options = H.Options.new()
		handshake.roundtrips = FAIR_HANDSHAKE_ROUNDTRIPS
		handshake.retry_interval_us = FAIR_HANDSHAKE_RETRY_US
		handshake.timeout_us = -1
		var peer: Peer = Peer.new()
		var code: int = peer.configure(config, local, Game.new(2), handshake, I.Options.new(), lifecycle)
		context.equal(code, I.Code.OK, "configure fair handshake peer %d" % player)
		if code != I.Code.OK:
			return { }
		peers.append(peer)
	return { "peers": peers, "limits": limits }


func _fair_token(transport: Dictionary) -> PackedByteArray:
	var value: int = int(transport.token_counter)
	transport.token_counter = value + 1
	return _id(10 + value, 16)


func _fair_emit(context: RefCounted, mesh: Dictionary, transport: Dictionary, from: int, tick: int, origin: String) -> void:
	var peer: Peer = mesh.peers[from]
	var packets: Array[Peer.Packet] = peer.drain_outbox()
	var to: int = 1 - from
	var link: String = "%d>%d" % [from, to]
	for packet: Peer.Packet in packets:
		var decoded: T.Result = Codec.decode(packet.bytes, transport.limits)
		context.equal(decoded.code, T.Code.OK, "fair handshake decodes emitted packet")
		if decoded.code != T.Code.OK:
			return
		var message: T.Message = decoded.message
		context.equal(packet.to, _id(to), "fair handshake packet destination")
		context.equal(message.sender_id, _id(from), "fair handshake packet sender")
		if origin == "poll":
			transport.retries = int(transport.retries) + 1
		var order: int = int(transport.orders.get(link, 0)) + 1
		transport.orders[link] = order
		if message.kind == T.Kind.SYNC_REQUEST:
			if order == 1:
				transport.lost = int(transport.lost) + 1
				continue
		elif message.kind == T.Kind.SYNC_REPLY:
			var reply_count: int = int(transport.replies.get(link, 0)) + 1
			transport.replies[link] = reply_count
		else:
			context.equal(false, true, "fair handshake emits only sync messages")
			return
		var copies: int = 2 if message.kind == T.Kind.SYNC_REPLY and int(transport.replies[link]) == 1 else 1
		if copies == 2:
			transport.duplicated = int(transport.duplicated) + 1
		for copy: int in range(copies):
			var delay: int = 1
			if message.kind == T.Kind.SYNC_REQUEST and order == 2:
				delay = 5
			elif copy == 1:
				delay = 3
			transport.sequence = int(transport.sequence) + 1
			transport.in_flight.append({ "from": from, "to": to, "bytes": packet.bytes.duplicate(), "order": order, "due": tick + delay, "sequence": transport.sequence })


func _fair_deliver(context: RefCounted, mesh: Dictionary, transport: Dictionary, tick: int) -> void:
	var now: int = tick * FAIR_HANDSHAKE_TICK_US
	var due: Array[Dictionary] = []
	var remaining: Array[Dictionary] = []
	for entry: Dictionary in transport.in_flight:
		if int(entry.due) <= tick:
			due.append(entry)
		else:
			remaining.append(entry)
	transport.in_flight = remaining
	while not due.is_empty():
		var best: int = 0
		for index: int in range(1, due.size()):
			var left: Dictionary = due[index]
			var right: Dictionary = due[best]
			if int(left.due) < int(right.due) or (int(left.due) == int(right.due) and int(left.sequence) < int(right.sequence)):
				best = index
		var entry: Dictionary = due[best]
		due.remove_at(best)
		var from: int = int(entry.from)
		var to: int = int(entry.to)
		var link: String = "%d>%d" % [from, to]
		if int(entry.order) < int(transport.last_delivered.get(link, 0)):
			transport.reordered = int(transport.reordered) + 1
		transport.last_delivered[link] = int(entry.order)
		transport.delivered = int(transport.delivered) + 1
		var peer: Peer = mesh.peers[to]
		var was_terminated: bool = peer.network_status().state == "terminated"
		if was_terminated:
			transport.post_terminal = int(transport.post_terminal) + 1
		var token: PackedByteArray = _fair_token(transport)
		var code: int = peer.receive(entry.bytes, _id(from), now, token)
		if peer.network_status().state == "running":
			transport.ever_running = true
		if transport.mismatching and was_terminated:
			context.equal(code, I.Code.TERMINATED, "terminated mismatch peer refuses late packet")
		elif transport.mismatching:
			context.equal(code in [I.Code.OK, I.Code.TERMINATED], true, "mismatch delivery returns accepted or terminal")
		else:
			context.equal(code, I.Code.OK, "matching fair delivery accepts encoded packet")
		_fair_emit(context, mesh, transport, to, tick, "receive")


func _timeout_exchange(context: RefCounted, timeout_us: int, elapsed_ms: int) -> void:
	const START_US: int = 100000
	var handshake: H.Options = H.Options.new()
	handshake.roundtrips = 1
	handshake.timeout_us = timeout_us
	var mesh: Dictionary = _build(context, 2, 0, false, 128, false, false, 8, null, 60, 0, null, 128, 0, false, null, handshake)
	var local: Peer = mesh.peers[0]
	var remote: Peer = mesh.peers[1]
	context.equal(local.begin(START_US, [_id(0, 16)]), I.Code.OK, "start handshake at 100 ms")
	context.equal(local.poll(START_US + timeout_us), I.Code.OK, "poll at the exact deadline")
	context.equal(local.drain_events(), [], "exact deadline emits no timeout")
	context.equal(local.poll(START_US + timeout_us + 1), I.Code.OK, "poll one microsecond past the deadline")
	var timeout: Array[Dictionary] = [{ "kind": "sync_timeout", "peer": _id(1), "elapsed_ms": elapsed_ms }]
	context.equal(local.drain_events(), timeout, "public timeout includes remote ID and whole elapsed milliseconds")
	context.equal(local.network_status().state, "synchronizing", "timeout leaves the peer synchronizing")
	context.equal(local.poll(150000), I.Code.OK, "poll again while the remote is silent")
	context.equal(local.drain_events(), [], "later poll emits no second timeout")

	mesh.now = 160000
	context.equal(remote.begin(mesh.now, [_id(1, 16)]), I.Code.OK, "start the silent remote")
	var requests: Array[Dictionary] = _drain(mesh)
	context.equal(requests.size(), 2, "both peers produced encoded requests")
	_deliver(context, mesh, requests)
	context.equal(local.network_status().state, "synchronizing", "receiving a request does not complete synchronization")
	context.equal(local.drain_events(), [], "public completion waits for the reply")
	var replies: Array[Dictionary] = _drain(mesh)
	context.equal(replies.size(), 2, "both peers answered on the wire after timeout")
	_deliver(context, mesh, replies)
	context.equal(local.network_status().state, "running", "timed-out peer completes on the real reply")
	context.equal(remote.network_status().state, "running", "remote completes the handshake")
	var completion: Array[Dictionary] = [{ "kind": "synchronized", "peer": _id(1) }]
	context.equal(local.drain_events(), completion, "public completion follows the timeout")


func _tick(context: RefCounted, mesh: Dictionary) -> void:
	for index: int in range(mesh.peers.size()):
		context.equal(mesh.peers[index].step(mesh.now, _inputs(mesh, index)).code, Types.Code.OK, "advance peer")
	for game: RefCounted in mesh.games:
		game.requests.clear()


func _run_mesh(context: RefCounted, count: int, delay: int, loss: bool) -> void:
	var mesh: Dictionary = _build(context, count, delay)
	var lost: Array[Dictionary] = []
	for frame: int in range(7):
		mesh.now = (frame + 1) * 1000
		_tick(context, mesh)
		var packets: Array[Dictionary] = _drain(mesh)
		if loss and frame < 3:
			lost.append_array(packets)
		else:
			packets.reverse()
			_deliver(context, mesh, packets)
			_deliver(context, mesh, _drain(mesh))
	if loss:
		mesh.now = 300000
		for peer: Peer in mesh.peers:
			context.equal(peer.poll(mesh.now), I.Code.OK, "retry lost histories")
		_deliver(context, mesh, _drain(mesh))
		_deliver(context, mesh, _drain(mesh))
		_deliver(context, mesh, lost)
		_deliver(context, mesh, _drain(mesh))
	mesh.now += 1000
	_tick(context, mesh)
	_deliver(context, mesh, _drain(mesh))
	_deliver(context, mesh, _drain(mesh))
	var expected: RefCounted = Reference.new(count, 2)
	for frame: int in range(8):
		var inputs: Array[Dictionary] = []
		for slot: int in range(count):
			var bytes: PackedByteArray = _sample(slot, frame - delay) if frame >= delay else PackedByteArray([0, 0, 0, 0])
			inputs.append({ "player": slot, "bytes": bytes.hex_encode(), "status": "confirmed" })
		context.equal(expected.advance(inputs), "", "independent confirmed execution")
	for game: RefCounted in mesh.games:
		context.equal(game.game.bytes(), expected.bytes(), "recovered canonical bytes match confirmed execution")
	for peer: Peer in mesh.peers:
		context.equal(peer.status().confirmed_frame >= 6 + delay, true, "mesh gossip confirms scheduled prefix")
	context.state(8, expected.bytes())


func _delayed_peers(context: RefCounted) -> void:
	# Heterogeneous construction delays: pinned upstream gives every endpoint its own starting
	# schedule, so the mesh still confirms one canonical history with a late and an on-time peer.
	var mesh: Dictionary = _build(context, 2, 0, false, 128, true, false, 4, null, 60, 0, null, 128, 0, false, [2, 0])
	for round: int in range(7):
		mesh.now += 1000
		_tick(context, mesh)
		_deliver(context, mesh, _drain(mesh))
		_deliver(context, mesh, _drain(mesh))
	mesh.now += 1000
	_tick(context, mesh)
	_deliver(context, mesh, _drain(mesh))
	_deliver(context, mesh, _drain(mesh))
	var expected: RefCounted = Reference.new(2, 2)
	for frame: int in range(8):
		var rows: Array[Dictionary] = []
		for slot: int in range(2):
			var start: int = 2 if slot == 0 else 0
			var bytes: PackedByteArray = _sample(slot, frame - start) if frame >= start else PackedByteArray([0, 0, 0, 0])
			rows.append({ "player": slot, "bytes": bytes.hex_encode(), "status": "confirmed" })
		context.equal(expected.advance(rows), "", "independent confirmed execution")
	for game: RefCounted in mesh.games:
		context.equal(game.game.bytes(), expected.bytes(), "heterogeneous starts converge on confirmed bytes")
	for peer: Peer in mesh.peers:
		context.equal(peer.status().confirmed_frame >= 6, true, "both schedules confirm the shared prefix")


func _raised_frontier(context: RefCounted) -> void:
	# #373: a runtime raise stamps the local slot to its padded last_added frame, and the
	# pinned upstream folds connect statuses lazily at every read, so its reported frontier
	# moves with the raise immediately. The mesh confirmation limit must re-derive before
	# the next read instead of waiting for the next poll to observe the stamped rows.
	var mesh: Dictionary = _build(context, 2, 0, false, 128, true, false, 4, null, 60, 0, null, 128, 0, false, [2, 0])
	mesh.now = 1000
	context.equal(mesh.peers[0].step(mesh.now, _inputs(mesh, 0)).code, Types.Code.OK, "delayed peer submits its padded row")
	_deliver(context, mesh, _drain(mesh))
	_deliver(context, mesh, _drain(mesh))
	context.equal(mesh.peers[1].step(mesh.now, _inputs(mesh, 1)).code, Types.Code.OK, "on-time peer submits its first row")
	context.equal(mesh.peers[1].status().current_frame, 1, "the received remote row lets the first frame advance")
	context.equal(mesh.peers[1].status().confirmed_frame, 0, "the un-raised local slot holds the frontier")
	context.equal(mesh.peers[1].set_input_delay(1, 1), Types.Code.OK, "raise accepted")
	context.equal(mesh.peers[1].status().current_frame, 1, "the raise does not advance")
	context.equal(mesh.peers[1].status().confirmed_frame, 1, "the raise-stamped slot joins the frontier without another poll")


func _multiple(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, 4, 2, true)
	for frame: int in range(5):
		mesh.now += 1000
		_tick(context, mesh)
		_deliver(context, mesh, _drain(mesh))
		_deliver(context, mesh, _drain(mesh))
	context.equal(mesh.games[0].game.bytes(), mesh.games[1].game.bytes(), "two local slots retain correct packed order")
	context.equal(mesh.peers[0].status().confirmed_frame, 6, "multiple local delayed confirmation")
	context.equal(mesh.peers[0].set_input_delay(0, 3), Types.Code.UNSUPPORTED, "multi-local peer refuses runtime delay change")
	context.equal(mesh.peers[0].input_delay(0), 2, "refused delay change preserves the peer delay")


## Config and local message for a fixed roster where `owners[slot]` names the machine.
func _role_fixture(count: int, owners: Array, local_owner: int, declared: PackedInt32Array) -> Array:
	var config: Config = Config.new()
	config.player_count = count
	config.local_players = declared.duplicate()
	config.input_width = 4
	config.neutral_input = PackedByteArray([0, 0, 0, 0])
	config.input_delay = 0
	config.max_prediction_frames = 8
	config.history_slots = 9
	config.check_distance = 0
	config.sync_test = false
	config.queue_capacity = 128
	config.max_snapshot_bytes = 4 * (count + 3)
	config.storage_budget_bytes = 1048576
	var local: T.Message = T.Message.new()
	local.kind = T.Kind.SYNC_REQUEST
	local.sender_id = _id(local_owner)
	local.connection_id = _id(local_owner + 20)
	local.session_id = _id(90, 16)
	local.config.player_count = count
	local.config.input_width = 4
	local.config.neutral_input = PackedByteArray([0, 0, 0, 0])
	local.config.input_delay = 0
	local.config.max_prediction = 8
	local.config.queue_capacity = 128
	local.config.desync_interval = 60
	local.config.roster.clear()
	for owner: int in owners:
		local.config.roster.append(_id(owner))
	var handshake: H.Options = H.Options.new()
	handshake.roundtrips = 1
	return [config, local, handshake]


# Value: protects=roster role derivation, local declaration agreement and address grouping;
# fails_when=peer accepts a mismatched local set, drops a multi-slot address or loses role ids;
# why_new=player registry audit; seam=none
func _role_registry(context: RefCounted) -> void:
	for row: Array in [
		[2, [0, 1], 0, [0], I.Code.OK, "single local slot derives from the roster"],
		[2, [0, 1], 0, [], I.Code.INVALID_ARGUMENT, "empty local declaration is refused"],
		[2, [0, 0], 0, [0, 1], I.Code.INVALID_ARGUMENT, "local-only roster is refused"],
		[2, [1, 1], 0, [0], I.Code.INVALID_ARGUMENT, "sender outside the roster is refused"],
		[3, [0, 0, 1], 0, [0, 1], I.Code.OK, "two local slots are accepted"],
		[3, [0, 0, 1], 0, [1, 0], I.Code.OK, "unsorted declaration normalizes"],
		[3, [0, 0, 1], 0, [0], I.Code.INVALID_ARGUMENT, "missing local slot is refused"],
		[3, [0, 1, 1], 0, [0], I.Code.OK, "two-slot remote address is accepted"],
		[3, [0, 1, 2], 0, [0, 1], I.Code.INVALID_ARGUMENT, "remote slot declared local is refused"],
		[3, [0, 1, 2], 1, [1], I.Code.OK, "middle slot can be the local player"],
		[3, [2, 0, 1], 1, [2], I.Code.OK, "remote id order does not follow slot order"],
		[3, [0, 1, 2], 0, [0, 0], I.Code.INVALID_ARGUMENT, "duplicate local slot is refused"],
		[3, [0, 1, 2], 0, [0, 3], I.Code.INVALID_ARGUMENT, "out-of-range local slot is refused"],
	]:
		var fixture: Array = _role_fixture(row[0], row[1], row[2], PackedInt32Array(row[3]))
		var peer: Peer = Peer.new()
		context.equal(peer.configure(fixture[0], fixture[1], Game.new(row[0]), fixture[2], I.Options.new()), row[4], row[5])
	var single: Array = _role_fixture(2, [0, 1], 0, PackedInt32Array([0]))
	var single_peer: Peer = Peer.new()
	context.equal(single_peer.configure(single[0], single[1], Game.new(2), single[2], I.Options.new()), I.Code.OK, "single local configures")
	context.equal(single_peer._config.local_players, PackedInt32Array([0]), "local set is the ascending roster slots")
	var single_ids: Array[PackedByteArray] = single_peer.peer_ids()
	context.equal(single_ids.size(), 1, "one remote address yields one id")
	context.equal(single_ids[0], _id(1), "the remote id is the roster sender")
	context.equal(single_peer._slots_by_peer[0], PackedInt32Array([1]), "the address maps to its slot")
	var unsorted: Array = _role_fixture(3, [0, 0, 1], 0, PackedInt32Array([1, 0]))
	var unsorted_peer: Peer = Peer.new()
	context.equal(unsorted_peer.configure(unsorted[0], unsorted[1], Game.new(3), unsorted[2], I.Options.new()), I.Code.OK, "unsorted declaration configures")
	context.equal(unsorted_peer._config.local_players, PackedInt32Array([0, 1]), "the stored local set is normalized")
	var grouped: Array = _role_fixture(3, [0, 1, 1], 0, PackedInt32Array([0]))
	var grouped_peer: Peer = Peer.new()
	context.equal(grouped_peer.configure(grouped[0], grouped[1], Game.new(3), grouped[2], I.Options.new()), I.Code.OK, "two-slot remote configures")
	context.equal(grouped_peer.peer_ids().size(), 1, "two handles at one address keep one remote id")
	context.equal(grouped_peer._slots_by_peer[0], PackedInt32Array([1, 2]), "the address maps to ascending slots")
	context.equal(grouped_peer._roster.size(), 3, "the full roster stays addressable")
	var reversed: Array = _role_fixture(3, [2, 0, 1], 1, PackedInt32Array([2]))
	var reversed_peer: Peer = Peer.new()
	context.equal(reversed_peer.configure(reversed[0], reversed[1], Game.new(3), reversed[2], I.Options.new()), I.Code.OK, "reversed sender order configures")
	var reversed_ids: Array[PackedByteArray] = reversed_peer.peer_ids()
	context.equal(reversed_ids.size(), 2, "each remote address keeps one id")
	context.equal(reversed_ids[0], _id(0), "remote ids sort by sender, not slot")
	context.equal(reversed_ids[1], _id(2), "the second sorted id follows")
	context.equal(reversed_peer._slots_by_peer[0], PackedInt32Array([1]), "sorted id zero maps to its slot")
	context.equal(reversed_peer._slots_by_peer[1], PackedInt32Array([0]), "sorted id two maps to its slot")
	var retry: Peer = Peer.new()
	var bad: Array = _role_fixture(3, [0, 0, 1], 0, PackedInt32Array([0]))
	context.equal(retry.configure(bad[0], bad[1], Game.new(3), bad[2], I.Options.new()), I.Code.INVALID_ARGUMENT, "role mismatch leaves the peer unconfigured")
	context.equal(retry.peer_ids().is_empty(), true, "the refused role attempt latched no endpoints")
	var good: Array = _role_fixture(3, [0, 0, 1], 0, PackedInt32Array([0, 1]))
	context.equal(retry.configure(good[0], good[1], Game.new(3), good[2], I.Options.new()), I.Code.OK, "the same peer configures once the local set matches")
	context.equal(retry.peer_ids().size(), 1, "rejected role attempt latched no endpoints")
	var mesh: Dictionary = _build(context, 4, 0, true)
	context.equal(mesh.peers[0].peer_ids().size(), 1, "a live two-handle remote keeps one peer id")
	context.equal(mesh.peers[0].peer_ids()[0], _id(1), "the live remote id is the sender identity")
	context.equal(mesh.peers[0]._slots_by_peer[0], PackedInt32Array([2, 3]), "live remote slots stay ascending")
	context.equal(mesh.peers[1]._slots_by_peer[0], PackedInt32Array([0, 1]), "the local set is the remote view")
	context.equal(mesh.peers[0].network_status().peers.size(), 1, "network status groups handles by address")
	mesh.now += 1000
	_tick(context, mesh)
	_deliver(context, mesh, _drain(mesh))
	_deliver(context, mesh, _drain(mesh))
	var received: PackedInt64Array = mesh.peers[0]._core.received_frames()
	context.equal(received[2], 0, "the first remote slot receives the row")
	context.equal(received[3], 0, "the second remote slot receives the same row")
	context.bytes_equal(mesh.peers[0]._core.retained_input(2, 0), _sample(2, 0), 0, "the first slot keeps its packed bytes")
	context.bytes_equal(mesh.peers[0]._core.retained_input(3, 0), _sample(3, 0), 0, "the second slot keeps its packed bytes")


func _backpressure(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, 2, 0, false, 1)
	mesh.now = 1
	_tick(context, mesh)
	var packets: Array[Dictionary] = _drain(mesh)
	mesh.now = 2
	context.equal(mesh.peers[0].step(2, _inputs(mesh, 0)).code, Types.Code.NETWORK_BACKPRESSURE, "unacknowledged cap stops advance")
	context.equal(mesh.peers[0].status().current_frame, 1, "backpressure preserves game frame")
	_deliver(context, mesh, packets)
	_deliver(context, mesh, _drain(mesh))
	context.equal(mesh.peers[0].step(2, _inputs(mesh, 0)).code, Types.Code.OK, "same retained sample recovers after ACK")


func _ingress(context: RefCounted) -> void:
	var setup: Dictionary = _build(context, 2)
	for field: int in range(3):
		for malformed: Variant in [null, false, { }, [], RefCounted.new()]:
			if field == 2 and malformed == null:
				continue
			var handshake: Variant = malformed if field == 0 else H.Options.new()
			var inputs: Variant = malformed if field == 1 else I.Options.new()
			var lifecycle: Variant = malformed if field == 2 else L.Options.new()
			var peer: Peer = Peer.new()
			context.equal(
				peer.configure(setup.peers[0]._config, setup.peers[0]._endpoint(0)._local, Game.new(2), handshake, inputs, lifecycle),
				I.Code.INVALID_ARGUMENT,
				"malformed options fail at the public variant boundary",
			)
			context.equal(peer.network_status().state, "unconfigured", "invalid options preserve fresh configuration")
			context.equal(
				peer.configure(setup.peers[0]._config, setup.peers[0]._endpoint(0)._local, Game.new(2), H.Options.new(), I.Options.new()),
				I.Code.OK,
				"valid retry succeeds after rejected options",
			)
	# A configured peer refuses reconfiguration, so the identity tables can
	# never carry a previous session's members into a roster digest.
	var reused: Peer = Peer.new()
	var reused_options: Array = [H.Options.new(), I.Options.new(), L.Options.new()]
	context.equal(
		reused.configure(setup.peers[0]._config, setup.peers[0]._endpoint(0)._local, Game.new(2), reused_options[0], reused_options[1], reused_options[2]),
		I.Code.OK,
		"the fresh peer configures once",
	)
	context.equal(
		reused.configure(setup.peers[0]._config, setup.peers[0]._endpoint(0)._local, Game.new(2), H.Options.new(), I.Options.new(), L.Options.new()),
		I.Code.WRONG_STATE,
		"a configured peer refuses a second session",
	)
	context.equal(reused._ids.size(), 1, "the remote table keeps exactly one session's members")
	context.equal(reused._roster.size(), 2, "the roster keeps exactly one session's members")
	var mesh: Dictionary = _build(context, 2)
	context.equal(mesh.peers[0].poll(true), I.Code.INVALID_ARGUMENT, "bool clock rejected")
	context.equal(mesh.peers[0].receive(PackedByteArray(), _id(7), 0), I.Code.WRONG_SOURCE, "unregistered transport source rejected")
	context.equal(mesh.peers[0].step(0, []).code, Types.Code.MISSING_LOCAL_INPUT, "missing sample cannot advance")
	var ids: Array[PackedByteArray] = mesh.peers[0].peer_ids()
	ids[0].fill(0)
	context.equal(mesh.peers[0].peer_ids()[0], _id(1), "peer identity accessor owns bytes")
	context.equal(mesh.peers[0].step(0, _inputs(mesh, 0)).code, Types.Code.OK, "invalid ingress did not poison session")


func _partial_publication(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, 3, 0, false, 1)
	mesh.now = 1
	_tick(context, mesh)
	var initial: Array[Dictionary] = _drain(mesh)
	var first_link: Array[Dictionary] = []
	for packet: Dictionary in initial:
		if packet.from == 0 and packet.to == 1:
			first_link.append(packet)
	_deliver(context, mesh, first_link)
	_deliver(context, mesh, _drain(mesh))
	context.equal(mesh.peers[0].network_status().peers[_id(1).hex_encode()].pending_frames, 0, "first endpoint ACK freed capacity")
	context.equal(mesh.peers[0].network_status().peers[_id(2).hex_encode()].pending_frames, 1, "second endpoint remains full")
	mesh.now = 100
	context.equal(mesh.peers[0].step(100, _inputs(mesh, 0)).code, Types.Code.NETWORK_BACKPRESSURE, "second endpoint blocks partial publication")
	context.equal(mesh.peers[0].status().current_frame, 1, "partial publication cannot advance game")
	var retained: Types.InputResult = mesh.peers[0].scheduled_local_input(0)
	context.equal(retained.code, Types.Code.OK, "partially published sample remains available")
	context.equal(retained.frame, 1, "retained frame follows core staging, not the lagging endpoint")
	context.bytes_equal(retained.bytes, _sample(0, 1), 1, "partial publication keeps exact staged input")
	var partial_status: Dictionary = mesh.peers[0].network_status()
	context.equal(partial_status.peers[_id(1).hex_encode()].last_submitted_frame, 1, "first endpoint owns next sample")
	context.equal(partial_status.peers[_id(2).hex_encode()].last_submitted_frame, 0, "second endpoint preserves earlier sample")
	context.equal(partial_status.last_now_us, 100, "partial operation consumes observed clock")
	var published: Array[Dictionary] = _drain(mesh)
	context.equal(published.size(), 1, "only first endpoint emitted next input")
	context.equal(mesh.peers[0].poll(2), I.Code.INVALID_ARGUMENT, "cannot backdate after partial commit")
	context.equal(mesh.peers[0].network_status().last_now_us, 100, "rejected backdated poll preserves authoritative clock")
	context.equal(mesh.peers[0].step(2, _inputs(mesh, 0)).code, Types.Code.INVALID_TIME, "backdated sample retry rejected")
	context.equal(mesh.peers[0].step(100, _inputs(mesh, 0)).code, Types.Code.NETWORK_BACKPRESSURE, "same clock retry preserves blocked sample")
	context.equal(_drain(mesh).size(), 0, "retry does not republish first endpoint sample")
	_deliver(context, mesh, initial)
	_deliver(context, mesh, _drain(mesh))
	_deliver(context, mesh, published)
	_deliver(context, mesh, _drain(mesh))
	context.equal(mesh.peers[0].step(100, _inputs(mesh, 0)).code, Types.Code.OK, "same retained sample recovers after remaining ACK")
	context.equal(mesh.peers[0].status().current_frame, 2, "recovered publication advances once")
	context.equal(mesh.games[0].game.frame, 2, "game callbacks advanced exactly twice")
	context.equal(mesh.peers[0].scheduled_local_input(0).code, Types.Code.MISSING_LOCAL_INPUT, "complete publication and advance release staged sample")
	context.bytes_equal(retained.bytes, _sample(0, 1), 1, "caller retains the old sample after successful retry")


func _begin_preflight(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, 3, 0, false, 128, false)
	var tokens: Array[PackedByteArray] = [_id(1, 16), PackedByteArray()]
	context.equal(mesh.peers[0].begin(100, tokens), I.Code.INVALID_ARGUMENT, "bad later endpoint token rejected before begin")
	context.equal(mesh.peers[0].drain_outbox().size(), 0, "preflight prevents first endpoint handshake")
	context.equal(mesh.peers[0].network_status().last_now_us, -1, "invalid preflight preserves clock")
	for endpoint: Dictionary in mesh.peers[0].network_status().peers.values():
		context.equal(endpoint.state, "initializing", "all endpoint handshakes remain fresh")
	tokens[1] = _id(2, 16)
	context.equal(mesh.peers[0].begin(2, tokens), I.Code.OK, "valid retry begins both endpoints")
	context.equal(mesh.peers[0].drain_outbox().size(), 2, "one request per endpoint after valid begin")


func _reentry(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, 2, 0, false, 128, true, true)
	mesh.now = 1
	_tick(context, mesh)
	for game: RefCounted in mesh.games:
		context.equal(game.probed, true, "real game save callback attempted reentry")
	for peer: Peer in mesh.peers:
		context.equal(peer.network_status().last_now_us, 1, "callback cannot move transport clock")
		context.equal(peer.status().current_frame, 1, "outer step finishes once")


class FailingDecodePeer:
	extends Peer
	var remaining_failures: int = 0


	func _decode_local(encoded: T.Result, limits: T.Limits) -> T.Result:
		if remaining_failures > 0:
			remaining_failures -= 1
			return T.Result.new(T.Code.INVALID_PACKET)
		return super._decode_local(encoded, limits)


class ReentryGame:
	extends Game
	var peer: WeakRef
	var context: RefCounted
	var probed: bool = false


	func _init(players: int) -> void:
		super(players)


	func save_state(frame: int, writer: RefCounted) -> Driver.SaveResult:
		probed = true
		var target: RefCounted = peer.get_ref()
		context.equal(target.poll(1000), I.Code.BUSY, "save callback cannot poll transport")
		context.equal(target.close(1000, 7), I.Code.BUSY, "save callback cannot close session")
		context.equal(target.step(1000, []).code, Types.Code.BUSY, "save callback cannot step session")
		context.equal(target.begin(1000, []), I.Code.BUSY, "save callback cannot begin handshake")
		context.equal(target.receive(PackedByteArray(), target.peer_ids()[0], 1000), I.Code.BUSY, "save callback cannot receive transport")
		context.equal(target.receive_and_poll(PackedByteArray(), target.peer_ids()[0], 1000), I.Code.BUSY, "save callback cannot service packet")
		context.equal(target.configure(null, null, null, null, null), I.Code.BUSY, "save callback cannot configure")
		context.equal(target.drain_outbox().size(), 0, "save callback cannot drain unpublished packets")
		context.equal(target.drain_events().size(), 0, "save callback cannot drain events")
		context.equal(target.drain_transitions().size(), 0, "save callback cannot drain diagnostic transitions")
		return super.save_state(frame, writer)


func _long_runtime(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, 2)
	var observed: int = 0
	for frame: int in range(400):
		mesh.now = frame + 1
		for index: int in range(mesh.peers.size()):
			var code: int = mesh.peers[index].step(mesh.now, _inputs(mesh, index)).code
			context.equal(code, Types.Code.OK, "diagnostic drains sustain frame " + str(frame))
			if code != Types.Code.OK:
				return
		_deliver(context, mesh, _drain(mesh))
		_deliver(context, mesh, _drain(mesh))
		for peer: Peer in mesh.peers:
			var transitions: Array[Dictionary] = peer.drain_transitions()
			observed += transitions.size()
			for transition: Dictionary in transitions:
				context.equal(transition.peer in peer.peer_ids(), true, "diagnostic identifies remote endpoint")
			context.equal(peer.drain_transitions().size(), 0, "diagnostic queue drained exactly once")
			peer.drain_events()
		for game: RefCounted in mesh.games:
			game.requests.clear()
	context.equal(observed > 1024, true, "crossed default transition capacity without freezing")
	context.equal(mesh.games[0].game.bytes(), mesh.games[1].game.bytes(), "long-running canonical gameplay remains identical")
	context.equal(mesh.peers[0].status().current_frame, 400, "long-running game completes every frame")


# Value: protects=long-run bounded mesh storage and original confirmed history;
# fails_when=pending/checksum/history/event/transition/outbox/snapshot containers grow past bounds,
# silence recovery stalls, or confirmed state/history diverges;
# why_new=long_runtime stops at 400 frames/three ring wraps without faults, stalls or high-water assertions; seam=none
func _bounded_soak(context: RefCounted) -> void:
	const COUNT: int = 2
	const FRAMES: int = 2048
	const CHECKPOINT_FRAMES: int = 512
	const WINDOW: int = 8
	const DELAY: int = 1
	const QUEUE_CAPACITY: int = 128
	const CHECKSUM_INTERVAL: int = 12
	const CHECKSUM_CAP: int = 128
	const TICK_US: int = 16667
	const SILENCE_FIRST_FRAME: int = 192
	const SILENCE_FRAME_PERIOD: int = 512
	const SILENCE_TICKS: int = 32
	const MAX_PENDING: int = 128
	const MAX_RECEIVED: int = 128
	const MAX_SNAPSHOT_SLOTS: int = WINDOW + 1
	const MAX_SNAPSHOT_BYTES: int = 4 * (COUNT + 3)
	const MAX_OUTBOX: int = 128
	const MAX_EVENTS: int = 1024
	const MAX_TRANSITIONS: int = 1024
	const MAX_IN_FLIGHT: int = 64
	const MAX_OUTBOX_BATCH: int = 32
	const MAX_PLAN: int = 2 * WINDOW + 2
	const LOSS_PERIOD: int = 37
	const RECOVERY_BOUND: int = 64
	const RETAINED_RECHECK: int = WINDOW / 2
	const DRAIN_STRIDE: int = 4
	const MAX_TICKS: int = FRAMES * 4
	var seed_value: int = context.seed
	var lifecycle: L.Options = L.Options.new()
	lifecycle.enabled = true
	lifecycle.max_checksum_frames = CHECKSUM_CAP
	var mesh: Dictionary = _build(context, COUNT, DELAY, false, 128, true, false, WINDOW, lifecycle, CHECKSUM_INTERVAL, 0, null, 128, 0, false, null, null, SoakGame)
	var peers: Array[Peer] = mesh.peers
	var reference: RefCounted = Reference.new(COUNT, 2)
	var reference_rows: Array[PackedByteArray] = []
	var reference_states: Array[PackedByteArray] = [reference.bytes()]
	for frame: int in range(FRAMES):
		var row: PackedByteArray = PackedByteArray()
		var inputs: Array[Dictionary] = []
		for slot: int in range(COUNT):
			var sample_frame: int = frame - DELAY
			var bytes: PackedByteArray = _soak_sample(slot, sample_frame, seed_value)
			row.append_array(bytes)
			inputs.append({ "player": slot, "bytes": bytes.hex_encode(), "status": "confirmed" })
		var error: String = reference.advance(inputs)
		if not error.is_empty():
			context.equal(error, "", "independent soak reference advances frame %d" % frame)
			return
		reference_rows.append(row)
		reference_states.append(reference.bytes())
	var counters: SoakCounters = SoakCounters.new()
	var ids: Array[PackedByteArray] = [_id(0), _id(1)]
	var in_flight: Array[Dictionary] = []
	var last_delivered_sent: Dictionary = { }
	var silence_until: int = 0
	var next_silence_frame: int = SILENCE_FIRST_FRAME
	var next_checkpoint: int = CHECKPOINT_FRAMES
	while next_checkpoint <= FRAMES:
		while peers[0].status().current_frame < next_checkpoint or peers[1].status().current_frame < next_checkpoint:
			if counters.ticks >= MAX_TICKS:
				context.equal(counters.ticks < MAX_TICKS, true, "soak reaches checkpoint %d within bounded ticks" % next_checkpoint)
				return
			counters.ticks += 1
			mesh.now = counters.ticks * TICK_US
			var min_frame: int = mini(peers[0].status().current_frame, peers[1].status().current_frame)
			if min_frame >= next_silence_frame and counters.ticks >= silence_until:
				silence_until = counters.ticks + SILENCE_TICKS
				next_silence_frame += SILENCE_FRAME_PERIOD
				counters.silence_windows += 1
			var silenced: bool = counters.ticks < silence_until
			if silenced and not counters.silence_active:
				counters.silence_active = true
				counters.silence_drops += in_flight.size()
				in_flight.clear()
			elif not silenced and counters.silence_active:
				counters.silence_active = false
				counters.recovery_pending = true
				counters.recovery_start_frame = min_frame
				counters.recovery_deadline = counters.ticks + RECOVERY_BOUND
			if silenced:
				counters.silence_ticks += 1
			for index: int in range(COUNT):
				var peer: Peer = peers[index]
				if peer.status().current_frame >= next_checkpoint:
					var polled: int = peer.poll(mesh.now)
					if polled != I.Code.OK:
						context.equal(polled, I.Code.OK, "checkpoint leader poll peer=%d tick=%d" % [index, counters.ticks])
						return
					continue
				var frame: int = peer.status().current_frame
				var inputs: Array[Driver.LocalInput] = [Driver.LocalInput.new(index, frame, _soak_sample(index, frame, seed_value))]
				var result: Driver.StepResult = peer.step(mesh.now, inputs)
				if result.code == Types.Code.OK:
					counters.steps_ok += 1
				elif result.code == Types.Code.PREDICTION_STALL:
					counters.steps_stalled += 1
				elif result.code == Types.Code.NETWORK_BACKPRESSURE:
					counters.steps_backpressure += 1
				else:
					context.equal(result.code, Types.Code.OK, "bounded soak step peer=%d tick=%d" % [index, counters.ticks])
					return
			for index: int in range(COUNT):
				_soak_sample_high_water(peers[index], counters)
			var drained: Array[Dictionary] = _drain(mesh)
			counters.max_outbox_batch = maxi(counters.max_outbox_batch, drained.size())
			if drained.size() > MAX_OUTBOX_BATCH:
				context.equal(drained.size() <= MAX_OUTBOX_BATCH, true, "drain size stays bounded tick=%d" % counters.ticks)
				return
			for packet: Dictionary in drained:
				if silenced:
					counters.silence_drops += 1
					continue
				var from: int = packet.from
				var to: int = packet.to
				var loss_phase: int = (seed_value + from * 13 + to * 7) % LOSS_PERIOD
				if (counters.ticks + loss_phase) % LOSS_PERIOD == 0:
					counters.lost += 1
					continue
				counters.sequence += 1
				var entropy: int = _soak_hash(counters.ticks * 131 + from * 17 + to * 31 + counters.sequence * 7 + seed_value, seed_value)
				var copies: int = 2 if entropy % 23 == 0 else 1
				var lag: int = 2 if entropy % 17 == 0 else (1 if entropy % 5 == 0 else 0)
				if copies == 2:
					counters.duplicated += 1
				for copy: int in range(copies):
					in_flight.append({ "from": from, "to": to, "bytes": packet.bytes, "sent": counters.ticks, "due": counters.ticks + 1 + lag + copy })
			counters.max_in_flight = maxi(counters.max_in_flight, in_flight.size())
			if in_flight.size() > MAX_IN_FLIGHT:
				context.equal(in_flight.size() <= MAX_IN_FLIGHT, true, "transport in-flight stays bounded tick=%d" % counters.ticks)
				return
			if not silenced:
				var kept: Array[Dictionary] = []
				for entry: Dictionary in in_flight:
					if int(entry.due) > counters.ticks:
						kept.append(entry)
						continue
					var link: String = "%d>%d" % [entry.from, entry.to]
					var prior_sent: int = int(last_delivered_sent.get(link, -1))
					if int(entry.sent) < prior_sent:
						counters.reordered += 1
					elif int(entry.sent) > prior_sent:
						last_delivered_sent[link] = int(entry.sent)
					var code: int = peers[entry.to].receive(entry.bytes, ids[entry.from], mesh.now)
					if code != I.Code.OK:
						context.equal(code, I.Code.OK, "deliver soak packet tick=%d" % counters.ticks)
						return
					counters.delivered += 1
				in_flight = kept
			for index: int in range(COUNT):
				_soak_sample_high_water(peers[index], counters)
			if not _soak_drain_observations(
				context,
				mesh,
				counters,
				reference_rows,
				reference_states,
				next_checkpoint,
				MAX_EVENTS,
				MAX_TRANSITIONS,
				counters.ticks % DRAIN_STRIDE == 0,
			):
				return
			if counters.recovery_pending and not silenced:
				var min_after: int = mini(peers[0].status().current_frame, peers[1].status().current_frame)
				if min_after > counters.recovery_start_frame:
					var elapsed: int = counters.ticks - (counters.recovery_deadline - RECOVERY_BOUND)
					counters.max_recovery_ticks = maxi(counters.max_recovery_ticks, elapsed)
					counters.recovered_windows += 1
					counters.recovery_pending = false
				elif counters.ticks > counters.recovery_deadline:
					context.equal(min_after > counters.recovery_start_frame, true, "silence window %d recovers within %d ticks" % [counters.silence_windows, RECOVERY_BOUND])
					return
		# Heal and settle both peers exactly at the checkpoint before comparing canonical state.
		var flushed: bool = false
		for flush_round: int in range(RECOVERY_BOUND):
			counters.ticks += 1
			mesh.now = counters.ticks * TICK_US
			in_flight.clear()
			for index: int in range(COUNT):
				var result: Driver.StepResult = peers[index].recover(mesh.now)
				if result.code != Types.Code.OK:
					context.equal(result.code, Types.Code.OK, "soak checkpoint recovery peer=%d frame=%d" % [index, next_checkpoint])
					return
			for iteration: int in range(4):
				for index: int in range(COUNT):
					_soak_sample_high_water(peers[index], counters)
				var drained: Array[Dictionary] = _drain(mesh)
				if drained.is_empty():
					break
				counters.max_outbox_batch = maxi(counters.max_outbox_batch, drained.size())
				for packet: Dictionary in drained:
					var code: int = peers[packet.to].receive(packet.bytes, ids[packet.from], mesh.now)
					if code != I.Code.OK:
						context.equal(code, I.Code.OK, "deliver checkpoint packet peer=%d frame=%d" % [packet.to, next_checkpoint])
						return
					counters.delivered += 1
			for index: int in range(COUNT):
				_soak_sample_high_water(peers[index], counters)
			if not _soak_drain_observations(context, mesh, counters, reference_rows, reference_states, next_checkpoint, MAX_EVENTS, MAX_TRANSITIONS, true):
				return
			var ready: bool = true
			for index: int in range(COUNT):
				var observed: Types.Status = peers[index].status()
				if observed.current_frame != next_checkpoint or observed.confirmed_frame < next_checkpoint - 1 or observed.pending_rollback_frame != -1:
					ready = false
				var endpoint_rows: Dictionary = peers[index].network_status().peers
				for endpoint: Dictionary in endpoint_rows.values():
					if int(endpoint.pending_frames) != 0:
						ready = false
			if ready:
				flushed = true
				break
		context.equal(flushed, true, "checkpoint %d settles within bounded recovery" % next_checkpoint)
		if not flushed:
			return
		if not _soak_checkpoint(
			context,
			mesh,
			counters,
			next_checkpoint,
			reference_rows,
			reference_states,
			WINDOW,
			QUEUE_CAPACITY,
			CHECKSUM_CAP,
			MAX_PENDING,
			MAX_RECEIVED,
			MAX_OUTBOX,
			MAX_EVENTS,
			MAX_TRANSITIONS,
			MAX_PLAN,
			RETAINED_RECHECK,
			FRAMES,
		):
			return
		context.state(next_checkpoint, mesh.games[0].game.bytes())
		next_checkpoint += CHECKPOINT_FRAMES
	context.equal(counters.silence_windows >= 4, true, "soak crossed periodic silence windows")
	context.equal(counters.silence_ticks >= SILENCE_TICKS * counters.silence_windows, true, "silence windows lasted their configured ticks")
	context.equal(counters.silence_drops > 0, true, "silence windows dropped encoded traffic")
	context.equal(counters.recovered_windows, counters.silence_windows, "every silence window recovered")
	context.equal(counters.max_recovery_ticks > 0 and counters.max_recovery_ticks <= RECOVERY_BOUND, true, "silence recovery stays within bound")
	context.equal(counters.steps_stalled > 0, true, "silence windows reached prediction stall")
	context.equal(counters.steps_ok > 0, true, "soak advances healthy frames outside stalls")
	context.equal(counters.lost > 0 and counters.lost < counters.delivered / 4, true, "mild loss dropped encoded packets")
	context.equal(counters.duplicated > 0 and counters.duplicated < counters.delivered / 4, true, "mild duplication repeated encoded packets")
	context.equal(counters.reordered > 0 and counters.reordered < counters.delivered / 4, true, "variable delay reordered encoded packets")
	context.equal(counters.retained_rechecks, RETAINED_RECHECK * COUNT * (FRAMES / CHECKPOINT_FRAMES - 1), "retained confirmed history rechecked across every checkpoint wrap")
	context.equal(counters.sealed_loads, 0, "confirmed frontier never loads a sealed snapshot")
	context.equal(counters.network_interrupted > 0, true, "silence windows publish bounded lifecycle interruption")
	context.equal(counters.network_resumed > 0, true, "delivery resumes lifecycle after silence")
	context.equal(counters.max_in_flight <= MAX_IN_FLIGHT, true, "transport in-flight high-water stays bounded")
	context.equal(counters.max_in_flight > 0, true, "transport in-flight high-water was observed")
	context.equal(counters.max_outbox_batch <= MAX_OUTBOX_BATCH, true, "per-tick outbox drain stays bounded")
	context.equal(counters.max_outbox_batch > 0, true, "outbox drain high-water was observed")
	context.equal(counters.max_outbox <= MAX_OUTBOX, true, "endpoint outbox pre-drain high-water stays bounded")
	context.equal(counters.max_outbox > 0, true, "endpoint outbox pre-drain high-water was observed")
	context.equal(counters.max_events <= MAX_EVENTS, true, "event drain high-water stays bounded")
	context.equal(counters.max_events > 0, true, "event drain high-water was observed")
	context.equal(counters.max_transitions <= MAX_TRANSITIONS, true, "transition drain high-water stays bounded")
	context.equal(counters.max_transitions > 0, true, "transition drain high-water was observed")
	context.equal(counters.max_pending <= MAX_PENDING, true, "pending output high-water stays bounded")
	context.equal(counters.max_pending > 0, true, "pending output high-water was observed")
	context.equal(counters.max_received <= MAX_RECEIVED, true, "received input high-water stays bounded")
	context.equal(counters.max_received > 0, true, "received input high-water was observed")
	context.equal(counters.max_snapshot_slots <= MAX_SNAPSHOT_SLOTS, true, "snapshot slot high-water stays bounded")
	context.equal(counters.max_snapshot_slots > 0, true, "snapshot slot high-water was observed")
	context.equal(counters.max_snapshot_bytes <= MAX_SNAPSHOT_BYTES, true, "snapshot payload high-water stays bounded")
	context.equal(counters.max_snapshot_bytes > 0, true, "snapshot payload high-water was observed")
	context.equal(counters.max_checksum_local <= CHECKSUM_CAP, true, "checksum local storage stays bounded")
	context.equal(counters.max_checksum_local == CHECKSUM_CAP, true, "checksum local ring reaches capacity and evicts")
	context.equal(counters.max_checksum_remote <= CHECKSUM_CAP, true, "checksum remote storage stays bounded")
	context.equal(counters.max_checksum_remote > 0, true, "checksum remote storage observed reports")
	context.equal(counters.max_plan <= MAX_PLAN, true, "callback plan high-water stays bounded")
	context.equal(counters.max_plan > 0, true, "callback plan high-water was observed")
	context.equal(counters.ticks <= FRAMES * 2, true, "endurance schedule completes within bounded ticks")
	for index: int in range(COUNT):
		var stats: Types.Statistics = peers[index].statistics()
		context.equal(stats.rollback_count > 0, true, "soak performs real rollback peer=%d" % index)
		context.equal(stats.resimulated_frames > 0, true, "soak resimulates corrected frames peer=%d" % index)
		context.equal(stats.advanced_frames, FRAMES, "soak advances every frame once peer=%d" % index)
		context.equal(stats.prediction_stalls > 0, true, "soak observes prediction stalls peer=%d" % index)
		context.equal(stats.max_rollback_depth <= WINDOW, true, "rollback depth stays within prediction window peer=%d" % index)
		context.equal(peers[index].status().current_frame, FRAMES, "soak finishes every frame peer=%d" % index)
		context.equal(peers[index].status().confirmed_frame >= FRAMES - 1, true, "soak confirms final prefix peer=%d" % index)
		context.equal(mesh.games[index].game.bytes(), reference_states[FRAMES], "soak canonical state matches reference peer=%d" % index)
		var final_checksums: Dictionary = peers[index].network_status().checksums
		context.equal(int(final_checksums.next_frame) > CHECKSUM_CAP * CHECKSUM_INTERVAL, true, "checksum schedule wraps local storage peer=%d" % index)
	_soak_pressure(context, self)
	var target: int = (FRAMES + 1) * 4 + QUEUE_CAPACITY
	var summary: PackedInt32Array = PackedInt32Array(
		[
			FRAMES,
			counters.ticks,
			counters.silence_windows,
			counters.max_recovery_ticks,
			counters.steps_stalled,
			counters.lost,
			counters.duplicated,
			counters.reordered,
			counters.delivered,
			counters.max_pending,
			counters.max_received,
			counters.max_checksum_local,
			counters.max_checksum_remote,
			counters.immutable_checks,
			counters.network_interrupted,
			counters.network_resumed,
		]
	)
	context.state(target, summary.to_byte_array())


class SoakGame:
	extends Game
	func _record(kind: String, frame: int, inputs: Array[Dictionary]) -> void:
		requests.append({ "kind": kind, "frame": frame, "inputs": inputs, "state_bytes": game.bytes() })


class SoakCounters:
	extends RefCounted
	var ticks: int = 0
	var steps_ok: int = 0
	var steps_stalled: int = 0
	var steps_backpressure: int = 0
	var silence_windows: int = 0
	var silence_ticks: int = 0
	var silence_active: bool = false
	var silence_drops: int = 0
	var recovery_pending: bool = false
	var recovery_start_frame: int = 0
	var recovery_deadline: int = 0
	var recovered_windows: int = 0
	var max_recovery_ticks: int = 0
	var lost: int = 0
	var duplicated: int = 0
	var reordered: int = 0
	var delivered: int = 0
	var sequence: int = 0
	var max_in_flight: int = 0
	var max_outbox: int = 0
	var max_outbox_batch: int = 0
	var max_events: int = 0
	var max_transitions: int = 0
	var max_pending: int = 0
	var max_received: int = 0
	var max_snapshot_slots: int = 0
	var max_snapshot_bytes: int = 0
	var max_checksum_local: int = 0
	var max_checksum_remote: int = 0
	var max_plan: int = 0
	var immutable_checks: int = 0
	var retained_rechecks: int = 0
	var sealed_loads: int = 0
	var network_interrupted: int = 0
	var network_resumed: int = 0
	var verified_frames: PackedInt32Array = PackedInt32Array([0, 0])
	var sealed: PackedInt32Array = PackedInt32Array([-1, -1])
	var recheck_checkpoint: PackedInt32Array = PackedInt32Array([-1, -1])
	var recheck_rows: Array[Dictionary] = [{ }, { }]


func _soak_sample(slot: int, frame: int, seed_value: int) -> PackedByteArray:
	var bytes: PackedByteArray = PackedByteArray([0, 0, 0, 0])
	if frame < 0:
		return bytes
	# Hold each deterministic input for eight frames so rollback happens at block
	# boundaries instead of on every late packet, keeping the long run bounded.
	var block: int = frame / 8
	var value: int = ((block + 1) * (9317 + 137 * slot) + (slot + 1) * 377 + (seed_value & 65535)) & 0xffffffff
	bytes.encode_u32(0, value)
	return bytes


func _soak_sample_high_water(peer: Peer, counters: SoakCounters) -> void:
	counters.max_events = maxi(counters.max_events, peer._events.size())
	for endpoint_index: int in range(peer._ids.size()):
		var endpoint: RefCounted = peer._endpoint(endpoint_index)
		counters.max_pending = maxi(counters.max_pending, endpoint._state.pending.size())
		counters.max_received = maxi(counters.max_received, endpoint._state.received.size())
		counters.max_outbox = maxi(counters.max_outbox, endpoint._outbox.size())
		counters.max_events = maxi(counters.max_events, endpoint._events.size())
		counters.max_transitions = maxi(counters.max_transitions, endpoint._transitions.size())
	counters.max_checksum_local = maxi(counters.max_checksum_local, peer._checksums._local.size())
	for reports: Dictionary in peer._checksums._remote.values():
		counters.max_checksum_remote = maxi(counters.max_checksum_remote, reports.size())
	if peer._core != null:
		counters.max_plan = maxi(counters.max_plan, peer._core._plan.size())
		if peer._core._history != null:
			var history: RefCounted = peer._core._history
			counters.max_snapshot_slots = maxi(counters.max_snapshot_slots, history._slots.size())
			for slot: RefCounted in history._slots:
				counters.max_snapshot_bytes = maxi(counters.max_snapshot_bytes, slot.bytes.size())


func _soak_pressure(context: RefCounted, fixture: RefCounted) -> void:
	var limits: T.Limits = T.Limits.new()
	limits.player_count = 2
	limits.input_width = 4
	var outbox_caps: I.Options = I.Options.new()
	outbox_caps.max_outbox = 4
	outbox_caps.max_events = 64
	outbox_caps.max_transitions = 64
	var outbox_mesh: Dictionary = fixture._build(context, 2, 0, false, 128, true, false, 8, L.Options.new(), 60, 0, null, 128, 0, false, null, null, null, outbox_caps)
	context.equal(outbox_mesh.peers[1].step(1, fixture._inputs(outbox_mesh, 1)).code, Types.Code.OK, "outbox pressure peer supplies negotiated headers")
	var outbox_packets: Array[Dictionary] = fixture._drain(outbox_mesh)
	var quality: T.Message = Codec.decode(outbox_packets[0].bytes, limits).message
	quality.kind = T.Kind.QUALITY_REPORT
	var outbox_peer: RefCounted = outbox_mesh.peers[0]
	var outbox_endpoint: RefCounted = outbox_peer._endpoint(0)
	outbox_peer.drain_outbox()
	outbox_peer.drain_events()
	outbox_peer.drain_transitions()
	var expected_outbox: Array[PackedByteArray] = []
	for count: int in range(4):
		quality.token = _id(count + 1, 16)
		var quality_bytes: PackedByteArray = Codec.encode(quality, limits).bytes
		context.equal(outbox_peer.receive(quality_bytes, fixture._id(1), 1), I.Code.OK, "outbox pressure fills reply %d" % count)
		expected_outbox.append(outbox_endpoint._outbox[-1].duplicate())
		outbox_peer.drain_events()
		outbox_peer.drain_transitions()
	context.equal(expected_outbox[0] != expected_outbox[1], true, "outbox pressure entries are distinguishable")
	var outbox_before: Array = _status_snapshot(outbox_peer)
	quality.token = _id(5, 16)
	var fifth_quality: PackedByteArray = Codec.encode(quality, limits).bytes
	context.equal(outbox_peer.receive(fifth_quality, fixture._id(1), 1), I.Code.BACKPRESSURE, "fifth outbox reply hits configured cap")
	context.equal(_status_snapshot(outbox_peer), outbox_before, "outbox cap refusal preserves peer state")
	var retained_outbox: Array[PackedByteArray] = outbox_endpoint.drain_outbox()
	context.equal(retained_outbox.size(), 4, "outbox cap retains exactly four owned packets")
	for count: int in range(4):
		context.bytes_equal(retained_outbox[count], expected_outbox[count], count, "outbox cap refusal preserves queued reply order")
	var transition_caps: I.Options = I.Options.new()
	transition_caps.max_outbox = 64
	transition_caps.max_events = 64
	transition_caps.max_transitions = 4
	var transition_mesh: Dictionary = fixture._build(context, 2, 0, false, 128, true, false, 8, L.Options.new(), 60, 0, null, 128, 0, false, null, null, null, transition_caps)
	context.equal(transition_mesh.peers[1].step(1, fixture._inputs(transition_mesh, 1)).code, Types.Code.OK, "transition pressure peer supplies negotiated headers")
	var transition_packets: Array[Dictionary] = fixture._drain(transition_mesh)
	var ack: T.Message = Codec.decode(transition_packets[0].bytes, limits).message
	ack.kind = T.Kind.INPUT_ACK
	ack.token.resize(16)
	var transition_peer: RefCounted = transition_mesh.peers[0]
	var transition_endpoint: RefCounted = transition_peer._endpoint(0)
	for frame: int in range(5):
		transition_mesh.now = 10 + frame
		context.equal(transition_peer.step(transition_mesh.now, fixture._inputs(transition_mesh, 0)).code, Types.Code.OK, "transition pressure queues local frame %d" % frame)
		transition_peer.drain_outbox()
		transition_peer.drain_events()
		transition_peer.drain_transitions()
	var expected_transitions: Array[Dictionary] = []
	var transition_time: int = 100
	for count: int in range(4):
		ack.ack_frame = count
		var ack_bytes: PackedByteArray = Codec.encode(ack, limits).bytes
		context.equal(transition_peer.receive(ack_bytes, fixture._id(1), transition_time), I.Code.OK, "transition pressure fills receipt %d" % count)
		expected_transitions.append(transition_endpoint._transitions[-1].duplicate(true))
		transition_peer.drain_events()
		transition_peer.drain_outbox()
		transition_time += 1
	context.equal(expected_transitions[0] != expected_transitions[1], true, "transition pressure entries are distinguishable")
	var transition_before: Array = _status_snapshot(transition_peer)
	ack.ack_frame = 4
	var fifth_ack: PackedByteArray = Codec.encode(ack, limits).bytes
	context.equal(transition_peer.receive(fifth_ack, fixture._id(1), transition_time), I.Code.BACKPRESSURE, "fifth transition receipt hits configured cap")
	context.equal(_status_snapshot(transition_peer), transition_before, "transition cap refusal preserves peer state")
	var retained_transitions: Array[Dictionary] = transition_endpoint.drain_transitions()
	context.equal(retained_transitions.size(), 4, "transition cap retains exactly four owned transitions")
	for count: int in range(4):
		context.equal(retained_transitions[count], expected_transitions[count], "transition cap refusal preserves queued transition order %d" % count)
	var event_options: L.Options = L.Options.new()
	event_options.max_events = 2
	var event_mesh: Dictionary = fixture._build(context, 2, 0, false, 128, true, false, 8, event_options, 1)
	context.equal(event_mesh.peers[0].poll(500001), I.Code.OK, "event pressure observes interruption")
	context.equal(event_mesh.peers[1].poll(500001), I.Code.OK, "event pressure peer sends keepalive")
	event_mesh.now = 500001
	for packet: Dictionary in fixture._drain(event_mesh):
		if packet.from == 1:
			context.equal(event_mesh.peers[0].receive(packet.bytes, fixture._id(1), 500001), I.Code.OK, "event pressure delivers contact")
	event_mesh.peers[0].drain_outbox()
	event_mesh.peers[0].poll(1000003)
	var overflow: Array[Dictionary] = event_mesh.peers[0].drain_events()
	context.equal(
		overflow.map(
			func(event: Dictionary) -> String:
				return event.kind,
		),
		["network_interrupted", "network_resumed", "event_capacity_exceeded"],
		"event capacity reaches cap and keeps the reserved overflow diagnostic",
	)
	context.equal(event_mesh.peers[0].status().reason, Types.Code.PROTOCOL_FAILED, "event overflow terminates explicitly")


func _status_snapshot(peer: RefCounted) -> Array:
	var observed: Types.Status = peer.status()
	var endpoint: RefCounted = peer._endpoint(0)
	return [
		observed.current_frame,
		observed.confirmed_frame,
		observed.pending_rollback_frame,
		observed.lifecycle,
		observed.reason,
		endpoint._outbox.size(),
		endpoint._events.size(),
		endpoint._transitions.size(),
		endpoint._state.pending.size(),
		endpoint._state.received.size(),
	]


func _soak_hash(value: int, seed_value: int) -> int:
	var state: int = (value ^ (seed_value * 2654435761)) & 0xffffffff
	state = ((state ^ (state >> 16)) * 1103515245 + 12345) & 0xffffffff
	state = ((state ^ (state >> 16)) * 1103515245 + 12345) & 0xffffffff
	return state & 0x7fffffff


func _soak_drain_observations(
	context: RefCounted,
	mesh: Dictionary,
	counters: SoakCounters,
	reference_rows: Array[PackedByteArray],
	reference_states: Array[PackedByteArray],
	limit: int,
	max_events: int,
	max_transitions: int,
	drain_queues: bool,
) -> bool:
	for index: int in range(mesh.peers.size()):
		var peer: Peer = mesh.peers[index]
		var frozen: int = counters.sealed[index]
		var game: RefCounted = mesh.games[index]
		for row: Dictionary in game.requests:
			var kind: String = str(row.get("kind", ""))
			var frame: int = int(row.get("frame", -1))
			if frame < 0 or frame > frozen:
				continue
			if kind == "advance":
				if frame + 1 >= reference_states.size():
					continue
				var observed_row: PackedByteArray = PackedByteArray()
				for input: Dictionary in row.get("inputs", []):
					observed_row.append_array(str(input.get("bytes", "")).hex_decode())
				var state_bytes: PackedByteArray = row.get("state_bytes", PackedByteArray())
				if observed_row != reference_rows[frame] or state_bytes != reference_states[frame + 1]:
					context.bytes_equal(observed_row, reference_rows[frame], frame, "sealed confirmed row peer=%d" % index)
					context.bytes_equal(state_bytes, reference_states[frame + 1], frame, "sealed confirmed state peer=%d" % index)
					return false
				counters.immutable_checks += 1
			elif kind in ["save", "load"]:
				var state_bytes: PackedByteArray = row.get("state_bytes", PackedByteArray())
				if state_bytes != reference_states[frame]:
					context.bytes_equal(state_bytes, reference_states[frame], frame, "sealed snapshot state peer=%d" % index)
					return false
				counters.immutable_checks += 1
				if kind == "load":
					counters.sealed_loads += 1
		game.requests.clear()
		var observed: Types.Status = peer.status()
		var next_frame: int = counters.verified_frames[index]
		while next_frame < limit and next_frame < observed.current_frame and next_frame <= observed.confirmed_frame:
			var row: Types.FrameInputs = peer.confirmed_inputs(next_frame)
			if row == null:
				break
			var actual: PackedByteArray = PackedByteArray()
			for slot: int in range(mesh.peers.size()):
				var input: Types.InputResult = row.read(slot)
				if input.code != Types.Code.OK or input.status != Queue.Status.CONFIRMED:
					context.equal(input.code, Types.Code.OK, "confirmed input read peer=%d frame=%d slot=%d" % [index, next_frame, slot])
					context.equal(input.status, Queue.Status.CONFIRMED, "confirmed input status peer=%d frame=%d slot=%d" % [index, next_frame, slot])
					return false
				actual.append_array(input.bytes)
			if actual != reference_rows[next_frame]:
				context.bytes_equal(actual, reference_rows[next_frame], next_frame, "confirmed original input peer=%d" % index)
				return false
			counters.verified_frames[index] = next_frame + 1
			counters.sealed[index] = next_frame
			next_frame += 1
		if counters.recheck_checkpoint[index] >= 0 and observed.current_frame > counters.recheck_checkpoint[index]:
			var copies: Dictionary = counters.recheck_rows[index]
			var frames: Array = copies.keys()
			frames.sort()
			for frame_value: Variant in frames:
				var frame: int = int(frame_value)
				var prior: PackedByteArray = copies[frame_value]
				var retained: Types.FrameInputs = peer.confirmed_inputs(frame)
				if retained == null:
					context.equal(retained != null, true, "retained confirmed frame %d stays readable peer=%d" % [frame, index])
					return false
				var actual: PackedByteArray = PackedByteArray()
				for slot: int in range(mesh.peers.size()):
					actual.append_array(retained.read(slot).bytes)
				if actual != prior or actual != reference_rows[frame]:
					context.bytes_equal(actual, reference_rows[frame], frame, "retained confirmed history peer=%d" % index)
					return false
				counters.retained_rechecks += 1
			counters.recheck_rows[index] = { }
			counters.recheck_checkpoint[index] = -1
		if drain_queues:
			var events: Array[Dictionary] = peer.drain_events()
			counters.max_events = maxi(counters.max_events, events.size())
			for event: Dictionary in events:
				if event.get("kind") == "network_interrupted":
					counters.network_interrupted += 1
				elif event.get("kind") == "network_resumed":
					counters.network_resumed += 1
			if events.size() > max_events:
				context.equal(events.size() <= max_events, true, "event drain stays bounded peer=%d" % index)
				return false
			var transitions: Array[Dictionary] = peer.drain_transitions()
			counters.max_transitions = maxi(counters.max_transitions, transitions.size())
			if transitions.size() > max_transitions:
				context.equal(transitions.size() <= max_transitions, true, "transition drain stays bounded peer=%d" % index)
				return false
	return true


func _soak_checkpoint(
	context: RefCounted,
	mesh: Dictionary,
	counters: SoakCounters,
	checkpoint: int,
	reference_rows: Array[PackedByteArray],
	reference_states: Array[PackedByteArray],
	window: int,
	queue_capacity: int,
	checksum_cap: int,
	max_pending: int,
	max_received: int,
	max_outbox: int,
	max_events: int,
	max_transitions: int,
	max_plan: int,
	retained_recheck: int,
	total_frames: int,
) -> bool:
	var trailing: Array[Dictionary] = _drain(mesh)
	if not trailing.is_empty():
		context.equal(trailing.is_empty(), true, "checkpoint has no undrained outbox frame=%d" % checkpoint)
		return false
	for index: int in range(mesh.peers.size()):
		var peer: Peer = mesh.peers[index]
		var observed: Types.Status = peer.status()
		if observed.current_frame != checkpoint or observed.confirmed_frame < checkpoint - 1 or observed.pending_rollback_frame != -1:
			context.equal(
				[observed.current_frame, observed.confirmed_frame, observed.pending_rollback_frame],
				[checkpoint, checkpoint - 1, -1],
				"checkpoint status peer=%d frame=%d" % [index, checkpoint],
			)
			return false
		context.equal(observed.lifecycle, Types.Lifecycle.RUNNING, "checkpoint remains running peer=%d frame=%d" % [index, checkpoint])
		context.equal(observed.reason, Types.Code.OK, "checkpoint has no failure peer=%d frame=%d" % [index, checkpoint])
		context.equal(counters.verified_frames[index], checkpoint, "every confirmed frame verified peer=%d frame=%d" % [index, checkpoint])
		var report: Dictionary = peer.diagnostics()
		var report_size: int = JSON.stringify(report).length()
		context.equal(report_size < 8192, true, "diagnostics report stays bounded peer=%d frame=%d" % [index, checkpoint])
		context.equal(report.failure, { }, "diagnostics carry no failure peer=%d frame=%d" % [index, checkpoint])
		var network: Dictionary = peer.network_status()
		for endpoint: Dictionary in network.peers.values():
			var pending_size: int = endpoint.pending.size()
			var received_size: int = endpoint.received.size()
			counters.max_pending = maxi(counters.max_pending, maxi(int(endpoint.pending_frames), pending_size))
			counters.max_received = maxi(counters.max_received, received_size)
			context.equal(int(endpoint.pending_frames) == pending_size, true, "pending frame count matches storage peer=%d frame=%d" % [index, checkpoint])
			context.equal(pending_size <= max_pending, true, "pending output storage bounded peer=%d frame=%d" % [index, checkpoint])
			context.equal(received_size <= max_received, true, "received input storage bounded peer=%d frame=%d" % [index, checkpoint])
		var checksums: Dictionary = network.checksums
		var local_frames: int = int(checksums.local_frames)
		counters.max_checksum_local = maxi(counters.max_checksum_local, local_frames)
		context.equal(local_frames <= checksum_cap, true, "local checksum storage bounded peer=%d frame=%d" % [index, checkpoint])
		for remote_count: Variant in checksums.remote_frames.values():
			var remote_frames: int = int(remote_count)
			counters.max_checksum_remote = maxi(counters.max_checksum_remote, remote_frames)
			context.equal(remote_frames <= checksum_cap, true, "remote checksum storage bounded peer=%d frame=%d" % [index, checkpoint])
		var core: RefCounted = peer._core
		var history: RefCounted = core._history
		context.equal(history._slots.size(), window + 1, "snapshot history keeps fixed slot count peer=%d frame=%d" % [index, checkpoint])
		context.equal(history._writer == null, true, "no drafted snapshot writer remains peer=%d frame=%d" % [index, checkpoint])
		context.equal(history._reader == null, true, "no drafted snapshot reader remains peer=%d frame=%d" % [index, checkpoint])
		context.equal(core._batch == null, true, "no drafted callback batch remains peer=%d frame=%d" % [index, checkpoint])
		context.equal(core._originals.is_empty(), true, "no unbounded original snapshot map peer=%d frame=%d" % [index, checkpoint])
		counters.max_plan = maxi(counters.max_plan, core._plan.size())
		context.equal(core._plan.size() <= max_plan, true, "callback plan remains bounded peer=%d frame=%d" % [index, checkpoint])
		for slot: RefCounted in history._slots:
			context.equal(slot.bytes.size() <= 4 * (mesh.peers.size() + 3), true, "snapshot slot payload bounded peer=%d frame=%d" % [index, checkpoint])
		context.equal(core._queues.size(), mesh.peers.size(), "input queue count matches roster peer=%d frame=%d" % [index, checkpoint])
		for queue_slot: int in range(core._queues.size()):
			var queue: RefCounted = core._queues[queue_slot]
			context.equal(queue._capacity, queue_capacity, "input ring capacity fixed peer=%d slot=%d frame=%d" % [index, queue_slot, checkpoint])
			context.equal(queue._frames.size(), queue_capacity, "input frame ring fixed peer=%d slot=%d frame=%d" % [index, queue_slot, checkpoint])
			context.equal(queue._slots.size(), queue_capacity, "input byte ring fixed peer=%d slot=%d frame=%d" % [index, queue_slot, checkpoint])
			context.equal(queue._length <= queue_capacity, true, "input ring logical length bounded peer=%d slot=%d frame=%d" % [index, queue_slot, checkpoint])
			var retained: PackedInt64Array = core.retained_input_range(queue_slot)
			if retained.size() == 2:
				context.equal(retained[1] - retained[0] + 1 <= queue_capacity + 1, true, "retained input span bounded peer=%d slot=%d frame=%d" % [index, queue_slot, checkpoint])
		context.equal(peer._events.is_empty(), true, "peer event storage drained peer=%d frame=%d" % [index, checkpoint])
		for endpoint_index: int in range(peer._ids.size()):
			var endpoint: RefCounted = peer._endpoint(endpoint_index)
			context.equal(endpoint._outbox.is_empty(), true, "endpoint outbox drained peer=%d frame=%d" % [index, checkpoint])
			context.equal(endpoint._events.is_empty(), true, "endpoint event storage drained peer=%d frame=%d" % [index, checkpoint])
			context.equal(endpoint._transitions.is_empty(), true, "endpoint transition storage drained peer=%d frame=%d" % [index, checkpoint])
			context.equal(endpoint._outbox.size() <= max_outbox, true, "endpoint outbox bounded peer=%d frame=%d" % [index, checkpoint])
			context.equal(endpoint._events.size() <= max_events, true, "endpoint events bounded peer=%d frame=%d" % [index, checkpoint])
			context.equal(endpoint._transitions.size() <= max_transitions, true, "endpoint transitions bounded peer=%d frame=%d" % [index, checkpoint])
			context.equal(endpoint._state.pending.size() <= max_pending, true, "endpoint pending storage bounded peer=%d frame=%d" % [index, checkpoint])
			context.equal(endpoint._state.received.size() <= max_received, true, "endpoint received storage bounded peer=%d frame=%d" % [index, checkpoint])
		var peer_checksums: RefCounted = peer._checksums
		context.equal(peer_checksums._local.size() <= checksum_cap, true, "checksum local map bounded peer=%d frame=%d" % [index, checkpoint])
		for reports: Dictionary in peer_checksums._remote.values():
			context.equal(reports.size() <= checksum_cap, true, "checksum remote map bounded peer=%d frame=%d" % [index, checkpoint])
		context.equal(mesh.games[index].game.bytes(), reference_states[checkpoint], "canonical state matches reference peer=%d frame=%d" % [index, checkpoint])
		if checkpoint < total_frames:
			var copies: Dictionary = { }
			for offset: int in range(retained_recheck, 0, -1):
				var frame: int = checkpoint - offset
				var row: Types.FrameInputs = peer.confirmed_inputs(frame)
				if row == null:
					context.equal(row != null, true, "checkpoint captures retained frame %d peer=%d" % [frame, index])
					return false
				var bytes: PackedByteArray = PackedByteArray()
				for slot: int in range(mesh.peers.size()):
					bytes.append_array(row.read(slot).bytes)
				if bytes != reference_rows[frame]:
					context.bytes_equal(bytes, reference_rows[frame], frame, "checkpoint confirmed row peer=%d" % index)
					return false
				copies[frame] = bytes.duplicate()
			counters.recheck_rows[index] = copies
			counters.recheck_checkpoint[index] = checkpoint
	context.equal(mesh.games[0].game.bytes(), mesh.games[1].game.bytes(), "checkpoint peers agree frame=%d" % checkpoint)
	return true


# Value: protects=owned finalized rows; fails_when=repair or retention leaks rows; why_new=mesh checks state rather than lookup boundaries; seam=none
func _confirmed_input_lookup(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, 2)
	var first: Peer = mesh.peers[0]
	context.equal(first.confirmed_inputs(-1) == null, true, "null frame has no input row")
	context.equal(first.confirmed_inputs(100) == null, true, "future frame has no input row")
	mesh.now = 1
	_tick(context, mesh)
	context.equal(first.confirmed_inputs(0) == null, true, "prediction has no finalized input row")
	_deliver(context, mesh, _drain(mesh))
	_deliver(context, mesh, _drain(mesh))
	var rows: Array[Types.FrameInputs] = []
	for peer: Peer in mesh.peers:
		context.equal(peer.status().confirmed_frame, 0, "actual input receipt advances confirmation")
		context.equal(peer.confirmed_inputs(0) == null, true, "confirmed input row stays private during pending repair")
		context.equal(peer.recover(mesh.now).code, Types.Code.OK, "repair without advancing")
		context.equal(peer.statistics().rollback_count, 1, "recovery corrects the predicted input")
		var row: Types.FrameInputs = peer.confirmed_inputs(0)
		context.equal(row != null, true, "repaired confirmed boundary has a row")
		if row == null:
			return
		rows.append(row)
		context.equal(peer.confirmed_inputs(1) == null, true, "frame after the confirmed boundary has no row")
	var copy: PackedByteArray = rows[0].read(0).bytes
	copy.fill(255)
	for frame: int in range(1, 132):
		mesh.now = frame + 1
		_tick(context, mesh)
		_deliver(context, mesh, _drain(mesh))
		_deliver(context, mesh, _drain(mesh))
		for peer: Peer in mesh.peers:
			peer.drain_transitions()
			peer.drain_events()
	for index: int in mesh.peers.size():
		var peer: Peer = mesh.peers[index]
		context.equal(peer.status().confirmed_frame, 131, "confirmation advances past the retained history window")
		context.equal(peer.confirmed_inputs(0) == null, true, "evicted frame has no input row")
		context.equal(peer.confirmed_inputs(131) != null, true, "latest confirmed input survives wrap")
		context.equal(rows[index].player_count(), 2, "detached row retains both slots")
		for slot: int in 2:
			var input: Types.InputResult = rows[index].read(slot)
			context.equal(input.code, Types.Code.OK, "detached slot remains readable")
			context.equal(input.bytes, _sample(slot, 0), "detached row retains actual bytes in slot order")
			context.equal(input.status, Queue.Status.CONFIRMED, "detached slot retains confirmed status")


func _request_mismatch(context: RefCounted) -> void:
	var reasons: Array[Dictionary] = [
		{ "field": "fps", "ours": 60, "theirs": 61 },
		{ "field": "queue_capacity", "ours": 128, "theirs": 256 },
		{ "field": "roster", "ours": [_id(0).hex_encode(), _id(1).hex_encode()], "theirs": [_id(1).hex_encode(), _id(0).hex_encode()] },
		{ "field": "neutral_input", "ours": "00000000", "theirs": "01010101" },
	]
	for reason: Dictionary in reasons:
		_request_mismatch_field(context, reason)
	# Raises are bounded by queue capacity, so the advertised capacity must match the session's.
	var setup: Dictionary = _build(context, 2, 0, false, 128, false)
	var config: Config = setup.peers[0]._config.owned_copy()
	config.queue_capacity = 256
	context.equal(
		Peer.new().configure(config, setup.peers[0]._endpoint(0)._local, Game.new(2), H.Options.new(), I.Options.new()),
		I.Code.INVALID_ARGUMENT,
		"advertised queue capacity must match the session",
	)


func _request_mismatch_field(context: RefCounted, reason: Dictionary) -> void:
	var field: String = reason.field
	var mesh: Dictionary = _build(context, 2, 0, false, 128, false)
	var local: Peer = mesh.peers[0]
	var remote: Peer = mesh.peers[1]
	var tokens: Array[PackedByteArray] = [_id(1, 16)]
	context.equal(local.begin(0, tokens), I.Code.OK, "begin before incompatible request")
	var message: T.Message = T.Message.new()
	message.kind = T.Kind.SYNC_REQUEST
	message.sender_id = _id(1)
	message.connection_id = _id(21)
	message.session_id = _id(90, 16)
	message.token = _id(10, 16)
	message.config.input_width = 4
	message.config.neutral_input = PackedByteArray([0, 0, 0, 0])
	message.config.roster = [_id(0), _id(1)]
	match field:
		"fps":
			message.config.fps = 61
			message.config.queue_capacity = 256
		"queue_capacity":
			message.config.queue_capacity = 256
		"roster":
			message.config.roster = [_id(1), _id(0)]
		"neutral_input":
			message.config.neutral_input = PackedByteArray([1, 1, 1, 1])
	var limits: T.Limits = T.Limits.new()
	limits.input_width = 4
	var packet: T.Result = Codec.encode(message, limits)
	context.equal(packet.code, T.Code.OK, "encode semantically incompatible but valid request")
	context.equal(local.receive(packet.bytes, _id(1), 1), I.Code.OK, "endpoint records request mismatch")
	context.equal(local.network_status().state, "terminated", "request mismatch terminates gameplay facade")
	var report: Dictionary = local.diagnostics()
	context.equal(report.failure.get("kind"), "incompatible", "terminal cause captured before an event drain")
	context.equal(report.failure.get("field"), field, "incompatible field without either negotiated value")
	var events: Array[Dictionary] = local.drain_events()
	context.equal(events.size(), 1, "one public event for %s mismatch" % field)
	if events.size() == 1:
		context.equal(events[0].get("kind"), "incompatible", "public incompatibility event for %s" % field)
		context.equal(events[0].get("peer"), _id(1), "public incompatibility remote ID for %s" % field)
		context.equal(events[0].get("reason"), reason, "public incompatibility first reason for %s" % field)
	context.equal(local.drain_events().is_empty(), true, "public drain consumes the incompatibility event")
	tokens[0] = _id(11, 16)
	context.equal(remote.begin(2, tokens), I.Code.OK, "compatible remote starts a fresh request")
	var later_requests: Array[Peer.Packet] = remote.drain_outbox()
	context.equal(later_requests.size(), 1, "compatible remote sends one encoded request")
	for request: Peer.Packet in later_requests:
		context.equal(local.receive(request.bytes, _id(1), 2), I.Code.TERMINATED, "a compatible request cannot reopen the session")
	context.equal(local.drain_events().is_empty(), true, "terminal peer does not publish another event")
	report = local.diagnostics()
	context.equal(report.failure, { "kind": "incompatible", "field": field, "peer_index": 0 }, "retained mismatch contains only sanitized diagnostics")
	report.failure["field"] = "changed"
	context.equal(local.diagnostics().failure.get("field"), field, "returned mismatch cannot change retained evidence")
	context.equal(JSON.stringify(local.diagnostics()).length() < 8192, true, "mismatch report stays bounded")
	context.equal(local.status().reason, Types.Code.PROTOCOL_FAILED, "mismatch reports protocol failure")
	var stopped: Driver.StepResult = local.step(2, _inputs(mesh, 0))
	context.equal(stopped.code, Types.Code.TERMINATED, "failed handshake cannot advance game")
	context.equal(stopped.reason, Types.Code.PROTOCOL_FAILED, "the stopped peer result keeps the exact cause")
	context.equal(local.status().failure_frame, stopped.failure_frame, "the peer result and the session agree on the failing frame")


# Value: protects=public reply admission and mismatch evidence; fails_when=echo check is reordered or event is lost; why_new=request case has no echo; seam=none
func _reply_mismatch(context: RefCounted) -> void:
	var remote_id: PackedByteArray = _id(1)
	var echo: PackedByteArray = _id(10, 16)
	var limits: T.Limits = T.Limits.new()
	limits.input_width = 4
	for compatible: bool in [false, true]:
		var mesh: Dictionary = _build(context, 2, 0, false, 128, false)
		var local: Peer = mesh.peers[0]
		var remote: Peer = mesh.peers[1]
		context.equal(local.begin(0, [echo]), I.Code.OK, "begin before receiving replies")
		context.equal(remote.begin(0, [_id(12, 16)]), I.Code.OK, "begin remote before delivering the request")
		context.equal(remote.drain_outbox().size(), 1, "drain the remote's initial request")
		var requests: Array[Peer.Packet] = local.drain_outbox()
		context.equal(requests.size(), 1, "local sends one request")
		if requests.size() != 1:
			return
		context.equal(remote.receive(requests[0].bytes, _id(0), 1), I.Code.OK, "remote answers local request")
		var replies: Array[Peer.Packet] = remote.drain_outbox()
		context.equal(replies.size(), 1, "remote sends one reply")
		if replies.size() != 1:
			return
		var decoded: T.Result = Codec.decode(replies[0].bytes, limits)
		context.equal(decoded.code, T.Code.OK, "decode compatible reply")
		if decoded.code != T.Code.OK:
			return
		var reply: T.Message = decoded.message
		context.equal(reply.kind, T.Kind.SYNC_REPLY, "remote answered with a sync reply")
		context.equal(reply.token, echo, "remote echoed the outstanding token")
		reply.config.fps = 120
		reply.config.queue_capacity = 256
		reply.token = _id(11, 16)
		var unknown: T.Result = Codec.encode(reply, limits)
		context.equal(unknown.code, T.Code.OK, "encode incompatible reply with unmatched echo")
		context.equal(local.receive(unknown.bytes, remote_id, 2), I.Code.OK, "ignore reply with unmatched echo")
		context.equal(local.network_status().state, "synchronizing", "unmatched echo leaves synchronization pending")
		context.equal(local.diagnostics().failure, { }, "unmatched echo records no failure")
		context.equal(local.drain_events(), [], "unmatched echo publishes no event")

		if compatible:
			context.equal(local.receive(replies[0].bytes, remote_id, 3), I.Code.OK, "receive original compatible reply")
			context.equal(local.network_status().state, "running", "compatible reply completes synchronization")
			context.equal(local.drain_events(), [{ "kind": "synchronized", "peer": remote_id }], "compatible reply publishes completion")
		else:
			reply.token = echo
			var matched: T.Result = Codec.encode(reply, limits)
			context.equal(matched.code, T.Code.OK, "encode incompatible reply with matching echo")
			context.equal(local.receive(matched.bytes, remote_id, 3), I.Code.OK, "receive incompatible reply with matching echo")
			context.equal(local.network_status().state, "terminated", "matched mismatch terminates gameplay")
			context.equal(local.status().reason, Types.Code.PROTOCOL_FAILED, "matched mismatch reports protocol failure")
			var reason: Dictionary = { "field": "fps", "ours": 60, "theirs": 120 }
			var failure: Dictionary = { "kind": "incompatible", "field": "fps", "peer_index": 0 }
			context.equal(local.diagnostics().failure, failure, "matched mismatch retains only sanitized diagnostics")
			context.equal(local.drain_events(), [{ "kind": "incompatible", "peer": remote_id, "reason": reason }], "matched mismatch publishes first reason")
			context.equal(local.drain_events(), [], "public drain consumes incompatibility")
			context.equal(local.receive(replies[0].bytes, remote_id, 4), I.Code.TERMINATED, "compatible reply cannot reopen terminal peer")
			context.equal(local.drain_events(), [], "terminal peer emits no further event")
			context.equal(local.diagnostics().failure, failure, "diagnostics survive drain and later delivery")
	# A declared peer delay outside the shared symmetric budget is diagnosed at the handshake
	# instead of reaching running and terminating the core on the first remote input.
	var over_mesh: Dictionary = _build(context, 2, 0, false, 128, false)
	var over_local: Peer = over_mesh.peers[0]
	var over_remote: Peer = over_mesh.peers[1]
	context.equal(over_local.begin(0, [echo]), I.Code.OK, "begin before over-budget delay reply")
	context.equal(over_remote.begin(0, [_id(12, 16)]), I.Code.OK, "begin remote before over-budget delay reply")
	over_remote.drain_outbox()
	var over_requests: Array[Peer.Packet] = over_local.drain_outbox()
	context.equal(over_requests.size(), 1, "local sends one request for over-budget delay")
	if over_requests.size() == 1:
		context.equal(over_remote.receive(over_requests[0].bytes, _id(0), 1), I.Code.OK, "remote answers over-budget request")
		var over_replies: Array[Peer.Packet] = over_remote.drain_outbox()
		context.equal(over_replies.size(), 1, "remote sends one reply before over-budget delay")
		if over_replies.size() == 1:
			var over_decoded: T.Result = Codec.decode(over_replies[0].bytes, limits)
			context.equal(over_decoded.code, T.Code.OK, "decode over-budget reply base")
			if over_decoded.code == T.Code.OK:
				var over_reply: T.Message = over_decoded.message
				over_reply.config.input_delay = 56
				var over_encoded: T.Result = Codec.encode(over_reply, limits)
				context.equal(over_encoded.code, T.Code.OK, "encode over-budget reply")
				context.equal(over_local.receive(over_encoded.bytes, remote_id, 2), I.Code.OK, "over-budget reply diagnosed")
				context.equal(over_local.network_status().state, "terminated", "over-budget delay terminates at handshake")
				context.equal(over_local.status().reason, Types.Code.PROTOCOL_FAILED, "over-budget delay protocol failure")
				var expected_reason: Dictionary = { "field": "input_delay", "ours": 0, "theirs": 56 }
				context.equal(over_local.drain_events(), [{ "kind": "incompatible", "peer": remote_id, "reason": expected_reason }], "over-budget delay publishes incompatibility")
				context.equal(over_local.diagnostics().failure, { "kind": "incompatible", "field": "input_delay", "peer_index": 0 }, "over-budget delay diagnostics")


func _low_windows(context: RefCounted) -> void:
	for count: int in [2, 3, 8]:
		for window: int in [0, 1, 2]:
			for delay: int in [0, 2]:
				var config: Config = Config.new()
				config.player_count = count
				config.local_players = PackedInt32Array([0])
				config.sync_test = false
				config.check_distance = 0
				config.max_prediction_frames = window
				config.history_slots = window + 1
				config.input_delay = delay
				config.max_snapshot_bytes = 4 * (count + 3)
				config.storage_budget_bytes = 1048576
				var local: T.Message = T.Message.new()
				local.kind = T.Kind.SYNC_REQUEST
				local.sender_id = _id(0)
				local.connection_id = _id(10)
				local.session_id = _id(90, 16)
				local.config.player_count = count
				local.config.max_prediction = window
				local.config.input_delay = delay
				local.config.roster.clear()
				for slot: int in range(count):
					local.config.roster.append(_id(slot))
				var unsupported: bool = count > 2 and (window == 0 or (window == 1 and delay == 0))
				var expected: int = I.Code.INVALID_ARGUMENT if unsupported else I.Code.OK
				var peer: Peer = Peer.new()
				context.equal(
					peer.configure(config, local, Game.new(count), H.Options.new(), I.Options.new()),
					expected,
					"reject nonprogressing mesh count=%d window=%d delay=%d" % [count, window, delay],
				)

	for profile: Array in [[2, 0, 0], [2, 1, 0], [3, 1, 2]]:
		var mesh: Dictionary = _build(context, profile[0], profile[2], false, 128, true, false, profile[1])
		for tick: int in range(12):
			mesh.now += 1000
			for peer: int in range(mesh.peers.size()):
				var result: Driver.StepResult = mesh.peers[peer].step(mesh.now, _inputs(mesh, peer))
				context.equal(result.code in [Types.Code.OK, Types.Code.PREDICTION_STALL], true, "supported low window services inputs")
			_deliver(context, mesh, _drain(mesh))
			_deliver(context, mesh, _drain(mesh))
		for peer: Peer in mesh.peers:
			context.equal(peer.status().current_frame >= 5, true, "supported low window makes healthy progress")
		for game: RefCounted in mesh.games:
			context.equal(game.game.bytes(), mesh.games[0].game.bytes(), "supported low window canonical peer agreement")


func _packet_service(context: RefCounted) -> void:
	var mesh: Dictionary = _build(context, 4)
	mesh.now = 1
	_tick(context, mesh)
	_drain(mesh)
	context.equal(mesh.peers[0].poll(200001), I.Code.OK, "retry first dropped flight")
	var incoming: PackedByteArray = PackedByteArray()
	for packet: Peer.Packet in mesh.peers[0].drain_outbox():
		if packet.to == _id(1):
			incoming = packet.bytes
	context.equal(incoming.is_empty(), false, "actual retry delivered to peer one")
	var receiver: Peer = mesh.peers[1]
	context.equal(receiver.receive_and_poll(incoming, _id(0), 200002, null, [false]), I.Code.INVALID_ARGUMENT, "preflight retry tokens")
	context.equal(receiver.network_status().last_now_us, 1, "rejected service preserves clock")
	context.equal(receiver.receive_and_poll(incoming, _id(0), 200002), I.Code.OK, "one delivery services all timers")
	var limits: T.Limits = T.Limits.new()
	limits.player_count = 4
	limits.input_width = 4
	var retries: int = 0
	var acknowledgements: int = 0
	for packet: Peer.Packet in receiver.drain_outbox():
		var decoded: T.Result = Codec.decode(packet.bytes, limits)
		context.equal(decoded.code, T.Code.OK, "service emits valid owned packet")
		if decoded.code != T.Code.OK:
			return
		if decoded.message.kind == T.Kind.INPUT:
			retries += 1
			context.equal(decoded.message.statuses[0].last_frame, -1, "simultaneous retry uses pre-delivery receipt bank")
			context.equal(decoded.message.statuses[1].last_frame, 0, "local scheduled receipt remains visible")
		else:
			acknowledgements += 1
			context.equal(decoded.message.ack_frame, 0, "new input retained before inclusive ACK")
	context.equal(retries, 2, "other two links retry in the same service")
	context.equal(acknowledgements, 1, "accepted input acknowledged once")
	context.equal(receiver.poll(400003), I.Code.OK, "later standalone poll sees current receipts")
	var current: int = 0
	for packet: Peer.Packet in receiver.drain_outbox():
		var decoded: T.Result = Codec.decode(packet.bytes, limits)
		if decoded.message.kind == T.Kind.INPUT:
			current += 1
			context.equal(decoded.message.statuses[0].last_frame, 0, "later retry publishes accepted receipt")
	context.equal(current, 3, "all pending links retry at later boundary")


# Value: protects=peer-only retries use owned staged input; fails_when=facade hides or aliases a stalled sample;
# why_new=driver input policy bypasses network staging and grouped slots; seam=none
func _scheduled_inputs(context: RefCounted) -> void:
	var peer: RefCounted = Peer.new()
	context.equal(peer.has_method("scheduled_local_input"), true, "peer reveals its retained sample")
	if not peer.has_method("scheduled_local_input"):
		return
	context.equal(peer.scheduled_local_input(0).code, Types.Code.NOT_CONFIGURED, "unconfigured peer has no sample")
	for pending: int in [1, 128]:
		var mesh: Dictionary = _build(context, 4, 2, true, pending, true, false, 2)
		peer = mesh.peers[0]
		for player: int in [0, 1]:
			context.equal(peer.scheduled_local_input(player).code, Types.Code.MISSING_LOCAL_INPUT, "new local slot needs a sample")
		for player: int in [-1, 2, 4, 2147483647]:
			context.equal(peer.scheduled_local_input(player).code, Types.Code.INVALID_PLAYER, "remote and invalid slots cannot expose samples")
		var incomplete: Array[Driver.LocalInput] = [_inputs(mesh, 0)[0]]
		context.equal(peer.step(mesh.now, incomplete).code, Types.Code.MISSING_LOCAL_INPUT, "fresh omitted slot refuses incomplete list")
		context.equal(peer.scheduled_local_input(0).code, Types.Code.MISSING_LOCAL_INPUT, "incomplete list does not stage its valid prefix")
		var empty: Array[Driver.LocalInput] = []
		context.equal(peer.step(mesh.now, empty).code, Types.Code.MISSING_LOCAL_INPUT, "fresh empty list needs samples")
		var packets: Array[Dictionary] = []
		var stalled: int = Types.Code.OK
		for frame: int in range(8):
			mesh.now = frame + 1
			stalled = peer.step(mesh.now, _inputs(mesh, 0)).code
			packets.append_array(_drain(mesh))
			if stalled != Types.Code.OK:
				break
			for player: int in [0, 1]:
				context.equal(peer.scheduled_local_input(player).code, Types.Code.MISSING_LOCAL_INPUT, "completed advance releases sample")
		context.equal(stalled, Types.Code.NETWORK_BACKPRESSURE if pending == 1 else Types.Code.PREDICTION_STALL, "real peer staging reaches expected pressure")
		var frame: int = peer.status().current_frame
		var retry: Array[Driver.LocalInput] = []
		var retained: Array[Types.InputResult] = []
		for player: int in [0, 1]:
			var sample: Types.InputResult = peer.scheduled_local_input(player)
			context.equal(sample.code, Types.Code.OK, "stalled sample is available")
			context.equal(sample.frame, frame + 2, "sample frame includes negotiated delay")
			context.bytes_equal(sample.bytes, _sample(player, frame), frame, "staged sample preserves original buttons")
			retry.append(Driver.LocalInput.new(player, frame, sample.bytes))
			sample.bytes[0] ^= 255
			context.bytes_equal(peer.scheduled_local_input(player).bytes, _sample(player, frame), frame, "owned reads cannot change the retry")
			retained.append(sample)
		context.equal(peer.step(mesh.now, retry).code, stalled, "owned samples rebuild an identical retry")
		context.equal(peer.step(mesh.now, empty).code, stalled, "staged empty retry preserves actual pressure")
		var conflicting: Array[Driver.LocalInput] = [Driver.LocalInput.new(0, frame, PackedByteArray([99, 0, 0, 0]))]
		context.equal(peer.step(mesh.now, conflicting).code, Types.Code.INPUT_ALREADY_SUBMITTED, "partial conflicting retry cannot replace original buttons")
		var wrong_frame: Array[Driver.LocalInput] = [Driver.LocalInput.new(0, frame + 1, retry[0].bytes)]
		context.equal(peer.step(mesh.now, wrong_frame).code, Types.Code.INVALID_FRAME, "omitted retained slots cannot mask supplied sample errors")
		context.equal(peer.status().current_frame, frame, "retry cannot invent progress")
		context.equal(peer.recover(mesh.now).code, Types.Code.OK, "recovery preserves staged local samples")
		for player: int in [0, 1]:
			context.bytes_equal(peer.scheduled_local_input(player).bytes, retry[player].bytes, frame, "recovery leaves retained sample usable")
		for remote_frame: int in range(frame + 1):
			context.equal(mesh.peers[1].step(mesh.now, _inputs(mesh, 1)).code, Types.Code.OK, "remote supplies missing history")
			packets.append_array(_drain(mesh))
			_deliver(context, mesh, packets)
			packets.clear()
			_deliver(context, mesh, _drain(mesh))
		context.equal(peer.step(mesh.now, empty).code, Types.Code.OK, "empty retry advances original delayed samples after pressure clears")
		context.equal(peer.status().current_frame, frame + 1, "successful retry advances exactly once")
		for player: int in [0, 1]:
			context.equal(peer.scheduled_local_input(player).code, Types.Code.MISSING_LOCAL_INPUT, "successful retry releases every local slot")
			context.equal(retained[player].bytes[0], _sample(player, frame)[0] ^ 255, "owned result survives recovery and advance")


# Value: protects=peer configure refuses a failed local round trip before latching;
# fails_when=a failed decode returns OK or leaves the session configured-but-unusable;
# why_new=#787 construction audit follow-up; seam=protected _decode_local override
func _decode_preflight(context: RefCounted) -> void:
	var config: Config = Config.new()
	config.player_count = 2
	config.local_players = PackedInt32Array([0])
	config.input_width = 4
	config.neutral_input = PackedByteArray([0, 0, 0, 0])
	config.max_prediction_frames = 8
	config.history_slots = 9
	config.check_distance = 0
	config.sync_test = false
	config.max_snapshot_bytes = 20
	config.storage_budget_bytes = 1048576
	var local: T.Message = T.Message.new()
	local.kind = T.Kind.SYNC_REQUEST
	local.sender_id = _id(0)
	local.connection_id = _id(20)
	local.session_id = _id(90, 16)
	local.config.input_width = 4
	local.config.neutral_input = PackedByteArray([0, 0, 0, 0])
	local.config.roster = [_id(0), _id(1)]
	var handshake: H.Options = H.Options.new()
	handshake.roundtrips = 1
	var input: I.Options = I.Options.new()
	var controls: L.Options = L.Options.new()
	controls.enabled = true
	controls.disconnect_behavior = L.Disconnect.CONTINUE
	var peer: FailingDecodePeer = FailingDecodePeer.new()
	peer.remaining_failures = 1
	context.equal(peer.configure(config, local, Game.new(2), handshake, input, controls), I.Code.INVALID_ARGUMENT, "failed local decode refuses configure")
	context.equal(peer.peer_ids().is_empty(), true, "failed local decode latches no peer ids")
	context.equal(peer.configure(config, local, Game.new(2), handshake, input, controls), I.Code.OK, "refused configure is reconfigure-able")
	context.equal(peer.peer_ids().size(), 1, "reconfigure latches the remote id")


# Value: protects=the caller departure surface and survivor agreement; fails_when=a per-handle disconnect API
# exists, a caller goodbye breaks the fixed view, or a departed slot stops repeating its frozen value;
# why_new=#791 pinned caller disconnect request audit; seam=none
func _caller_departure_requests(context: RefCounted) -> void:
	var fresh: Peer = Peer.new()
	context.equal(fresh.has_method("close"), true, "whole-session close is the caller departure API")
	context.equal(fresh.has_method("disconnect_player"), false, "no pinned disconnect_player API")
	context.equal(fresh.has_method("remove_player"), false, "no pinned remove_player API")
	context.equal(fresh.has_method("disconnect_player_with_policy"), false, "no pinned disconnect policy API")
	context.equal(fresh.has_method("disconnect"), true, "inherited Object.disconnect method exists")
	var controls: L.Options = L.Options.new()
	controls.disconnect_behavior = L.Disconnect.CONTINUE
	var mesh: Dictionary = _build(context, 3, 0, false, 128, true, false, 8, controls)
	var departed: int = 2
	var limits: T.Limits = T.Limits.new()
	limits.player_count = 3
	limits.input_width = 4
	var stale_input: PackedByteArray = PackedByteArray()
	for frame: int in range(8):
		mesh.now += 1000
		_tick(context, mesh)
		var packets: Array[Dictionary] = _drain(mesh)
		if stale_input.is_empty():
			for packet: Dictionary in packets:
				if packet.from != departed:
					continue
				var decoded: T.Result = Codec.decode(packet.bytes, limits)
				if decoded.code == T.Code.OK and decoded.message.kind == T.Kind.INPUT:
					stale_input = packet.bytes.duplicate()
					break
		_deliver(context, mesh, packets)
		_deliver(context, mesh, _drain(mesh))
	for survivor: int in [0, 1]:
		context.equal(mesh.peers[survivor].status().confirmed_frame >= 6, true, "confirmed frontier before the caller departure")
	context.equal(stale_input.is_empty(), false, "captured a real departed INPUT packet")
	var frame_before: int = mesh.peers[0].status().current_frame
	context.equal(mesh.peers[departed].close(mesh.now, 7), I.Code.OK, "caller goodbye departs the peer")
	_deliver(context, mesh, _excluding(_drain(mesh), departed))
	var cuts: Dictionary = { 0: -1, 1: -1 }
	var reasons: Dictionary = { 0: -1, 1: -1 }
	var dropped_counts: Dictionary = { 0: 0, 1: 0 }
	var dropped_peers: Dictionary = { 0: PackedByteArray(), 1: PackedByteArray() }
	for iteration: int in range(400):
		if cuts[0] >= 0 and cuts[1] >= 0:
			break
		mesh.now += 1000
		for survivor: int in [0, 1]:
			context.equal(mesh.peers[survivor].poll(mesh.now), I.Code.OK, "survivor services the departure")
		for survivor: int in [0, 1]:
			mesh.peers[survivor].drain_transitions()
			for event: Dictionary in mesh.peers[survivor].drain_events():
				if event.kind == "peer_dropped":
					dropped_counts[survivor] += 1
					dropped_peers[survivor] = event.get("peer", PackedByteArray())
					if cuts[survivor] < 0:
						cuts[survivor] = event.frame
				elif event.kind == "disconnected" and reasons[survivor] < 0:
					reasons[survivor] = event.reason
		_deliver(context, mesh, _excluding(_drain(mesh), departed))
	context.equal(cuts[0] >= 0, true, "the first survivor freezes the caller departure")
	context.equal(cuts[1], cuts[0], "both survivors freeze the same frame")
	for survivor: int in [0, 1]:
		context.equal(reasons[survivor], 7, "the survivor records the caller reason")
		context.equal(mesh.peers[survivor].status().lifecycle, Types.Lifecycle.RUNNING, "the match survives the caller departure")
		context.equal(mesh.peers[survivor].peer_ids().size(), 2, "peer_ids keeps the fixed mesh view")
		var departed_index: int = mesh.peers[survivor].peer_ids().find(_id(departed))
		context.equal(departed_index >= 0, true, "the departed identity stays in the fixed view")
		var report: Dictionary = mesh.peers[survivor].diagnostics()
		context.equal(report.peers.size(), 2, "diagnostics keep one row per original remote")
		var dropped_row: Dictionary = report.peers[departed_index]
		context.equal(dropped_row.get("dropped", false), true, "diagnostics flag the departed row")
		context.equal(int(dropped_row.get("freeze_frame", -1)), cuts[survivor], "diagnostics carry the frozen frame")
		context.equal(report.peers[1 - departed_index].has("dropped"), false, "the live row carries no dropped flag")
	var watcher: Peer = mesh.peers[0]
	var confirmed_before: int = watcher.status().confirmed_frame
	var watcher_frame: int = watcher.status().current_frame
	var watcher_departed: int = watcher.peer_ids().find(_id(departed))
	var watcher_rows: Dictionary = watcher.diagnostics().peers[watcher_departed]
	var replayed: T.Result = Codec.decode(stale_input, limits)
	context.equal(replayed.code, T.Code.OK, "the captured departed packet decodes")
	if replayed.code != T.Code.OK:
		return
	# A frame above the watcher's frontier, so ordinary duplicate handling would
	# differ: only the departed-sender guard keeps the endpoint untouched.
	replayed.message.start_frame = confirmed_before + 5
	var future_packet: T.Result = Codec.encode(replayed.message, limits)
	context.equal(future_packet.code, T.Code.OK, "the future-frame replay encodes")
	if future_packet.code != T.Code.OK:
		return
	context.equal(watcher.receive(future_packet.bytes, _id(departed), mesh.now), I.Code.OK, "a departed peer's future-frame packet is accepted and ignored")
	context.equal(watcher.status().confirmed_frame, confirmed_before, "the departed packet moves no confirmation")
	context.equal(watcher.status().current_frame, watcher_frame, "the departed packet moves no frontier")
	context.equal(watcher.diagnostics().peers[watcher_departed], watcher_rows, "the departed endpoint keeps its own status")
	context.equal(watcher.poll(mesh.now + 1), I.Code.OK, "poll after the departed packet")
	context.equal(watcher.status().confirmed_frame, confirmed_before, "poll after the departed packet still moves nothing")
	context.equal(watcher.diagnostics().peers[watcher_departed], watcher_rows, "poll keeps the departed endpoint status")
	var cut_row: Types.FrameInputs = watcher.confirmed_inputs(cuts[0])
	context.equal(cut_row != null, true, "the frozen cut has a confirmed row")
	if cut_row == null:
		return
	context.equal(cut_row.read(departed).status, Queue.Status.CONFIRMED, "the cut row keeps the last confirmed input")
	var frozen_value: PackedByteArray = cut_row.read(departed).bytes
	for frame: int in range(3):
		mesh.now += 1000
		for survivor: int in [0, 1]:
			context.equal(mesh.peers[survivor].step(mesh.now, _inputs(mesh, survivor)).code, Types.Code.OK, "survivor advances past the cut")
		_deliver(context, mesh, _excluding(_drain(mesh), departed))
		_deliver(context, mesh, _excluding(_drain(mesh), departed))
		for survivor: int in [0, 1]:
			for event: Dictionary in mesh.peers[survivor].drain_events():
				if event.kind == "peer_dropped":
					dropped_counts[survivor] += 1
					dropped_peers[survivor] = event.get("peer", PackedByteArray())
	for survivor: int in [0, 1]:
		context.equal(dropped_counts[survivor], 1, "exactly one departure event per survivor")
		context.equal(dropped_peers[survivor], _id(departed), "the departure names the departed identity")
	for survivor: int in [0, 1]:
		var survivor_view: Peer = mesh.peers[survivor]
		context.equal(survivor_view.status().current_frame, frame_before + 3, "the survivor keeps advancing")
		context.equal(survivor_view.status().confirmed_frame > cuts[survivor], true, "the confirmed frontier passes the cut")
		context.equal(survivor_view.status().reason, Types.Code.OK, "no terminal cause")
		var later: Types.FrameInputs = survivor_view.confirmed_inputs(survivor_view.status().confirmed_frame)
		context.equal(later != null, true, "post-cut confirmation has a row")
		if later == null:
			return
		context.equal(later.read(departed).status, Queue.Status.DISCONNECTED, "the departed slot reads disconnected past the cut")
		context.equal(later.read(departed).bytes, frozen_value, "the departed slot repeats the frozen value")


# Value: protects=the no-gossip-freeze boundary and post-agreement stability; fails_when=packet status
# gossip flips or freezes any slot, a nonzero epoch status is accepted, a hostile or departed packet
# perturbs the agreed state, or survivors disagree the cut; why_new=caller_departure_requests pins
# goodbyes without hostile gossip; seam=none
func _gossip_disconnect_fold(context: RefCounted) -> void:
	var controls: L.Options = L.Options.new()
	controls.disconnect_behavior = L.Disconnect.CONTINUE
	var mesh: Dictionary = _build(context, 3, 0, false, 128, true, false, 8, controls)
	var departed: int = 2
	var gossiper: int = 1
	var limits: T.Limits = T.Limits.new()
	limits.player_count = 3
	limits.input_width = 4
	var captured: PackedByteArray = PackedByteArray()
	for frame: int in range(8):
		mesh.now += 1000
		_tick(context, mesh)
		var packets: Array[Dictionary] = _drain(mesh)
		if captured.is_empty():
			for packet: Dictionary in packets:
				if packet.from != gossiper or packet.to != 0:
					continue
				var carrier: T.Result = Codec.decode(packet.bytes, limits)
				if carrier.code == T.Code.OK and carrier.message.kind == T.Kind.INPUT:
					captured = packet.bytes.duplicate()
					break
		_deliver(context, mesh, packets)
		_deliver(context, mesh, _drain(mesh))
	for survivor: int in [0, 1]:
		context.equal(mesh.peers[survivor].status().confirmed_frame >= 6, true, "confirmed frontier before the departure")
	context.equal(captured.is_empty(), false, "captured a real gossip-carrier INPUT packet")
	var frame_before: int = mesh.peers[0].status().current_frame
	context.equal(mesh.peers[departed].close(mesh.now, 9), I.Code.OK, "the caller departs with reason 9")
	_deliver(context, mesh, _excluding(_drain(mesh), departed))
	var cuts: Dictionary = { 0: -1, 1: -1 }
	var reasons: Dictionary = { 0: -1, 1: -1 }
	var dropped: Dictionary = { 0: 0, 1: 0 }
	for iteration: int in range(400):
		if cuts[0] >= 0 and cuts[1] >= 0:
			break
		mesh.now += 1000
		for survivor: int in [0, 1]:
			context.equal(mesh.peers[survivor].poll(mesh.now), I.Code.OK, "survivor services the departure")
		for survivor: int in [0, 1]:
			mesh.peers[survivor].drain_transitions()
			for event: Dictionary in mesh.peers[survivor].drain_events():
				if event.kind == "peer_dropped":
					dropped[survivor] += 1
					if cuts[survivor] < 0:
						cuts[survivor] = event.frame
				elif event.kind == "disconnected" and reasons[survivor] < 0:
					reasons[survivor] = event.reason
		_deliver(context, mesh, _excluding(_drain(mesh), departed))
	context.equal(cuts[0] >= 0, true, "the first survivor freezes the departure")
	context.equal(cuts[0], cuts[1], "both survivors freeze the same frame")
	for survivor: int in [0, 1]:
		context.equal(reasons[survivor], 9, "the survivor records the caller reason")
		context.equal(dropped[survivor], 1, "exactly one departure event per survivor")
		context.equal(mesh.peers[survivor].status().lifecycle, Types.Lifecycle.RUNNING, "the match survives the departure")
		var view: Peer = mesh.peers[survivor]
		context.equal(view.peer_ids().size(), 2, "peer_ids keeps the fixed mesh view")
		var departed_index: int = view.peer_ids().find(_id(departed))
		context.equal(departed_index >= 0, true, "the departed identity stays in the fixed view")
		var report: Dictionary = view.diagnostics()
		context.equal(report.peers.size(), 2, "diagnostics keep one row per original remote")
		context.equal(report.peers[departed_index].get("dropped", false), true, "diagnostics flag the departed row")
		context.equal(int(report.peers[departed_index].get("freeze_frame", -1)), cuts[survivor], "diagnostics carry the frozen frame")
		var live_row: Dictionary = report.peers[1 - departed_index]
		context.equal(live_row.has("dropped"), false, "no third-party row froze")
		context.equal(live_row.has("departed"), false, "no third-party row departed")
	var watcher: Peer = mesh.peers[0]
	var carrier: T.Result = Codec.decode(captured, limits)
	context.equal(carrier.code, T.Code.OK, "the captured gossip-carrier decodes")
	if carrier.code != T.Code.OK:
		return
	context.equal(carrier.message.sender_id, _id(gossiper), "the carrier names its true sender")
	# The most hostile row: the receiver's own slot, marked dead by a packet. The pinned
	# gossip fold would mine and freeze exactly such a row; the port must refuse it.
	carrier.message.statuses[0].disconnected = true
	var hostile: T.Result = Codec.encode(carrier.message, limits)
	context.equal(hostile.code, T.Code.OK, "the hostile status bits ride the wire format")
	if hostile.code != T.Code.OK:
		return
	var confirmed_before: int = watcher.status().confirmed_frame
	var current_before: int = watcher.status().current_frame
	var rows_before: Array[Dictionary] = watcher.diagnostics().peers
	context.equal(watcher.receive(hostile.bytes, _id(gossiper), mesh.now), I.Code.UNSUPPORTED_KIND, "a disconnected gossip status is refused")
	context.equal(watcher.status().confirmed_frame, confirmed_before, "the refused packet moves no confirmation")
	context.equal(watcher.status().current_frame, current_before, "the refused packet moves no frontier")
	context.equal(watcher.diagnostics().peers, rows_before, "the refused packet perturbs no peer row")
	context.equal(watcher.drain_events(), [], "the refusal publishes no event")
	var epoch_carrier: T.Result = Codec.decode(captured, limits)
	context.equal(epoch_carrier.code, T.Code.OK, "the epoch carrier decodes")
	if epoch_carrier.code != T.Code.OK:
		return
	epoch_carrier.message.statuses[0].epoch = 1
	var epoch_hostile: T.Result = Codec.encode(epoch_carrier.message, limits)
	context.equal(epoch_hostile.code, T.Code.OK, "the epoch bits ride the wire format")
	if epoch_hostile.code != T.Code.OK:
		return
	context.equal(watcher.receive(epoch_hostile.bytes, _id(gossiper), mesh.now), I.Code.UNSUPPORTED_KIND, "a nonzero epoch gossip status is refused")
	context.equal(watcher.status().confirmed_frame, confirmed_before, "the epoch refusal moves no confirmation")
	context.equal(watcher.status().current_frame, current_before, "the epoch refusal moves no frontier")
	context.equal(watcher.diagnostics().peers, rows_before, "the epoch refusal perturbs no peer row")
	context.equal(watcher.receive(hostile.bytes, _id(departed), mesh.now), I.Code.OK, "the departed sender's hostile packet is accepted and ignored")
	context.equal(watcher.status().confirmed_frame, confirmed_before, "the departed packet moves no confirmation")
	context.equal(watcher.diagnostics().peers, rows_before, "the departed packet perturbs no peer row")
	context.equal(watcher.drain_events(), [], "the ignored packet publishes no event")
	var dropped_total: Dictionary = { 0: dropped[0], 1: dropped[1] }
	var frozen: Dictionary = { 0: PackedByteArray(), 1: PackedByteArray() }
	for frame: int in range(3):
		mesh.now += 1000
		for survivor: int in [0, 1]:
			context.equal(mesh.peers[survivor].step(mesh.now, _inputs(mesh, survivor)).code, Types.Code.OK, "survivor advances past the hostile packets")
		_deliver(context, mesh, _excluding(_drain(mesh), departed))
		_deliver(context, mesh, _excluding(_drain(mesh), departed))
	for survivor: int in [0, 1]:
		for event: Dictionary in mesh.peers[survivor].drain_events():
			if event.kind == "peer_dropped":
				dropped_total[survivor] += 1
	for survivor: int in [0, 1]:
		var view: Peer = mesh.peers[survivor]
		var departed_index: int = view.peer_ids().find(_id(departed))
		context.equal(view.status().current_frame, frame_before + 3, "the survivor keeps advancing")
		context.equal(view.status().confirmed_frame > cuts[survivor], true, "the confirmed frontier passes the cut")
		context.equal(view.status().reason, Types.Code.OK, "no terminal cause")
		context.equal(dropped_total[survivor], 1, "no hostile packet re-drops a slot")
		context.equal(int(view.diagnostics().peers[departed_index].get("freeze_frame", -1)), cuts[survivor], "the freeze frame never re-rolls")
		context.equal(view.diagnostics().peers[1 - departed_index].has("dropped"), false, "the live row stays clean after hostile packets")
		var later: Types.FrameInputs = view.confirmed_inputs(view.status().confirmed_frame)
		context.equal(later != null, true, "post-cut confirmation has a row")
		if later == null:
			return
		context.equal(later.read(departed).status, Queue.Status.DISCONNECTED, "the departed slot reads disconnected past the cut")
		frozen[survivor] = later.read(departed).bytes
	context.equal(frozen[0].is_empty(), false, "the departed slot carries a frozen value")
	context.equal(frozen[0], frozen[1], "both survivors freeze the same bytes")


# Value: protects=peer step service surface; fails_when=step events lose attribution or repeat, stalls miscount,
# idle recovery calls the game, failed steps lose queued events, completion misses an attempt, or correction plans
# reorder; why_new=stall and retry cases check codes without the service surface; seam=none
func _step_service_surface(context: RefCounted) -> void:
	var options: L.Options = L.Options.new()
	var completions: Array[Dictionary] = []
	var mesh: Dictionary = _build(context, 2, 0, false, 128, true, false, 8, options)
	mesh.peers[0].step_completed.connect(
		func(code: int, before: int, after: int) -> void:
			completions.append({ "code": code, "before": before, "after": after }),
	)
	mesh.now = 1
	var first: Driver.StepResult = mesh.peers[0].step(mesh.now, _inputs(mesh, 0))
	context.equal(first.code, Types.Code.OK, "first step advances")
	context.equal(first.frame_before, 0, "step result reports the frame before")
	context.equal(first.frame_after, 1, "step result reports the frame after")
	context.equal(first.events.is_empty(), true, "peer step results carry no core events")
	context.equal(mesh.peers[0].drain_events(), [], "publishing the local input emits no peer event")
	_deliver(context, mesh, _drain(mesh))
	mesh.now = 2
	context.equal(mesh.peers[1].step(mesh.now, _inputs(mesh, 1)).code, Types.Code.OK, "remote step advances")
	context.equal(
		mesh.peers[1].drain_events(),
		[{ "kind": "inputs_received", "peer": _id(0), "start_frame": 0, "frame_count": 1 }],
		"delivered rows publish one attributed input event",
	)
	context.equal(mesh.peers[1].drain_events(), [], "peer event drain is one-shot")
	_deliver(context, mesh, _drain(mesh))
	mesh.now = 3
	context.equal(mesh.peers[0].step(mesh.now, _inputs(mesh, 0)).code, Types.Code.OK, "local step services the remote rows")
	context.equal(
		mesh.peers[0].drain_events(),
		[{ "kind": "inputs_received", "peer": _id(1), "start_frame": 0, "frame_count": 1 }],
		"attributed input event reaches the local peer",
	)
	var stalled_mesh: Dictionary = _build(context, 2, 0, false, 128, true, false, 2, options)
	stalled_mesh.peers[0].step_completed.connect(
		func(code: int, before: int, after: int) -> void:
			completions.append({ "code": code, "before": before, "after": after }),
	)
	var stalled: Peer = stalled_mesh.peers[0]
	for tick: int in range(2):
		stalled_mesh.now += 1
		for index: int in range(stalled_mesh.peers.size()):
			context.equal(stalled_mesh.peers[index].step(stalled_mesh.now, _inputs(stalled_mesh, index)).code, Types.Code.OK, "window frame %d advances" % tick)
	stalled_mesh.now += 1
	var blocked: Driver.StepResult = stalled.step(stalled_mesh.now, _inputs(stalled_mesh, 0))
	context.equal(blocked.code, Types.Code.PREDICTION_STALL, "full window stalls the step")
	context.equal(blocked.frame_before, 2, "stall reports the reached frame")
	context.equal(blocked.frame_after, 2, "stall does not advance")
	var counters: Types.Statistics = stalled.statistics()
	context.equal(counters.prediction_stalls, 1, "stall counted once")
	context.equal(counters.advanced_frames, 2, "stall adds no advance")
	context.equal(counters.rollback_count, 0, "stall alone corrects nothing")
	var conflict: Driver.LocalInput = Driver.LocalInput.new(0, 2, PackedByteArray([9, 9, 9, 9]))
	context.equal(stalled.step(stalled_mesh.now, [conflict]).code, Types.Code.INPUT_ALREADY_SUBMITTED, "conflicting retry refused")
	context.equal(stalled.statistics().prediction_stalls, 1, "refused retry is not a stall")
	_deliver(context, stalled_mesh, _drain(stalled_mesh))
	_deliver(context, stalled_mesh, _drain(stalled_mesh))
	stalled_mesh.now += 1
	var recorded: int = stalled_mesh.games[0].requests.size()
	context.equal(stalled.step(stalled_mesh.now, _inputs(stalled_mesh, 0)).code, Types.Code.OK, "confirmation lifts the stall")
	var kinds: PackedStringArray = PackedStringArray()
	for row: Dictionary in stalled_mesh.games[0].requests.slice(recorded):
		kinds.append("%s@%d" % [row.kind, row.frame])
	context.equal(
		kinds,
		PackedStringArray(["load@0", "advance@0", "save@1", "advance@1", "save@2", "advance@2"]),
		"correction loads the first wrong frame and resimulates in order",
	)
	var resumed: Types.Statistics = stalled.statistics()
	context.equal(resumed.rollback_count, 1, "correction counted once")
	context.equal(resumed.resimulated_frames, 2, "correction resimulates both wrong frames")
	context.equal(resumed.advanced_frames, 3, "completed retry advances once more")
	context.equal(resumed.prediction_stalls, 1, "retry is not a second stall")
	context.equal(stalled.status().current_frame, 3, "resumed step advances the frame")
	var recorded_idle: int = stalled_mesh.games[0].requests.size()
	context.equal(stalled.recover(stalled_mesh.now).code, Types.Code.OK, "idle recovery succeeds")
	context.equal(stalled.status().current_frame, 3, "idle recovery never advances")
	context.equal(stalled_mesh.games[0].requests.size(), recorded_idle, "idle recovery runs no game callback")
	context.equal(stalled.recover(stalled_mesh.now).code, Types.Code.OK, "repeated idle recovery still succeeds")
	context.equal(stalled_mesh.games[0].requests.size(), recorded_idle, "repeated recovery stays callback-free")
	var pressure: Dictionary = _build(context, 3, 0, false, 1)
	pressure.peers[0].step_completed.connect(
		func(code: int, before: int, after: int) -> void:
			completions.append({ "code": code, "before": before, "after": after }),
	)
	pressure.now = 1
	_tick(context, pressure)
	var initial: Array[Dictionary] = _drain(pressure)
	var inbound: Array[Dictionary] = []
	for packet: Dictionary in initial:
		if packet.to == 0:
			inbound.append(packet)
	_deliver(context, pressure, inbound)
	pressure.now = 100
	var failed: Driver.StepResult = pressure.peers[0].step(100, _inputs(pressure, 0))
	context.equal(failed.code, Types.Code.NETWORK_BACKPRESSURE, "unacknowledged endpoints block the step")
	context.equal(failed.events.is_empty(), true, "failed step carries no core events")
	var retained: Array[Dictionary] = pressure.peers[0].drain_events()
	context.equal(retained.size(), 2, "failed step keeps the events delivered before it")
	for event: Dictionary in retained:
		context.equal(event.kind, "inputs_received", "retained events keep their kind")
		context.equal(event.peer in pressure.peers[0].peer_ids(), true, "retained events keep peer attribution")
	context.equal(pressure.peers[0].drain_events(), [], "retention drain is one-shot")
	_deliver(context, pressure, initial)
	_deliver(context, pressure, _drain(pressure))
	_deliver(context, pressure, _drain(pressure))
	context.equal(pressure.peers[0].step(100, _inputs(pressure, 0)).code, Types.Code.OK, "same retained sample recovers after the ACK")
	var codes: Array[int] = []
	for row: Dictionary in completions:
		codes.append(row.code)
	context.equal(
		codes,
		[
			Types.Code.OK,
			Types.Code.OK,
			Types.Code.OK,
			Types.Code.OK,
			Types.Code.PREDICTION_STALL,
			Types.Code.INPUT_ALREADY_SUBMITTED,
			Types.Code.OK,
			Types.Code.OK,
			Types.Code.OK,
			Types.Code.OK,
			Types.Code.NETWORK_BACKPRESSURE,
			Types.Code.OK,
		],
		"every configured attempt reports exactly one completion",
	)


# Value: protects=peer withheld-link 128 pending boundary and recovery; fails_when=held link blocks early or ACK cannot drain; why_new=endpoint case skips mesh; seam=none
func _pending_output_boundary(context: RefCounted) -> void:
	# max_prediction 128 needs queue_capacity >= 2 * 128 + 2 for zero input delay.
	var mesh: Dictionary = _build(context, 2, 0, false, 128, true, false, 128, null, 60, 0, null, 258)
	var withheld: Array[Dictionary] = []
	for frame: int in range(128):
		mesh.now = frame + 1
		context.equal(mesh.peers[0].step(mesh.now, _inputs(mesh, 0)).code, Types.Code.OK, "sender advances with held link frame %d" % frame)
		context.equal(mesh.peers[1].step(mesh.now, _inputs(mesh, 1)).code, Types.Code.OK, "receiver advances with held link frame %d" % frame)
		var packets: Array[Dictionary] = _drain(mesh)
		for packet: Dictionary in packets:
			if packet.from == 0:
				withheld.append(packet)
			else:
				context.equal(mesh.peers[packet.to].receive(packet.bytes, _id(packet.from), mesh.now), I.Code.OK, "deliver receiver input to sender")
		var trailing: Array[Dictionary] = _drain(mesh)
		for packet: Dictionary in trailing:
			if packet.from == 0:
				withheld.append(packet)
			else:
				context.equal(mesh.peers[packet.to].receive(packet.bytes, _id(packet.from), mesh.now), I.Code.OK, "deliver trailing receiver input to sender")
	var key: String = _id(1).hex_encode()
	var sender: Dictionary = mesh.peers[0].network_status().peers[key]
	context.equal(sender.pending_frames, 128, "withheld link reaches full 128 pending frames")
	context.equal(sender.last_submitted_frame, 127, "withheld link submitted frames through 127")
	mesh.now = 129
	context.equal(mesh.peers[0].step(mesh.now, _inputs(mesh, 0)).code, Types.Code.NETWORK_BACKPRESSURE, "129th frame blocks while link is withheld")
	var blocked_status: Dictionary = mesh.peers[0].network_status()
	context.equal(blocked_status.peers[key].pending_frames, 128, "blocked sender keeps bounded pending queue")
	context.equal(blocked_status.peers[key].last_submitted_frame, 127, "blocked sender retains submitted frontier")
	context.equal(mesh.peers[0].status().current_frame, 128, "blocked sender preserves game frame")
	var pending_before_delivery: Array[Dictionary] = _drain(mesh)
	for packet: Dictionary in pending_before_delivery:
		if packet.from == 0:
			withheld.append(packet)
		else:
			context.equal(mesh.peers[packet.to].receive(packet.bytes, _id(packet.from), mesh.now), I.Code.OK, "deliver pending receiver input")
	_deliver(context, mesh, withheld)
	var replies: Array[Dictionary] = _drain(mesh)
	_deliver(context, mesh, replies)
	context.equal(mesh.peers[0].network_status().peers[key].pending_frames, 0, "withheld delivery ACK drains pending output")
	var retried: Driver.StepResult = mesh.peers[0].step(mesh.now, _inputs(mesh, 0))
	context.equal(retried.code, Types.Code.OK, "retained sample advances after withheld delivery")
	context.equal(mesh.peers[0].status().current_frame, 129, "recovered sender advances exactly once")
	context.equal(mesh.peers[1].status().current_frame, 128, "held receiver keeps its own frame frontier")


# Value: protects=maximum-width two-peer sessions, confirmed history and replay round-trip;
# fails_when=65536-byte configs fail, withheld/reordered inputs miss correction, or replay bytes/states differ;
# why_new=width-65536 tests cover only config/endpoint geometry and replay suites use width 4; seam=none
func _max_width_record_replay(context: RefCounted) -> void:
	const COUNT: int = 2
	const WIDTH: int = 65536
	const FRAMES: int = 10
	const WINDOW: int = 8
	const DELAY: int = 1
	const QUEUE_CAPACITY: int = 24
	const HISTORY_SLOTS: int = 12
	const PACKET_BYTES: int = 131200
	const SNAPSHOT_BYTES: int = 20
	const MEMORY_CAP: int = 16777216
	var neutral: PackedByteArray = PackedByteArray()
	neutral.resize(WIDTH)
	neutral.fill(0)
	var lifecycle: L.Options = L.Options.new()
	var handshake: H.Options = H.Options.new()
	handshake.roundtrips = 1
	handshake.max_packet_bytes = PACKET_BYTES
	var input_options: I.Options = I.Options.new()
	input_options.max_pending_frames = 16
	input_options.max_received_frames = 16
	input_options.max_input_frames = 8
	input_options.max_outbox = 16
	input_options.max_events = 64
	input_options.max_transitions = 256
	input_options.max_buffer_bytes = (input_options.max_pending_frames + 1 + input_options.max_received_frames) * WIDTH
	context.equal(input_options.max_buffer_bytes <= MEMORY_CAP, true, "maximum-width endpoint buffer stays within 16 MiB")
	var peers: Array[Peer] = []
	var games: Array[RefCounted] = []
	var configs: Array[Config] = []
	for player: int in range(COUNT):
		var config: Config = Config.new()
		config.player_count = COUNT
		config.local_players = PackedInt32Array([player])
		config.input_width = WIDTH
		config.neutral_input = neutral.duplicate()
		config.input_delay = DELAY
		config.max_prediction_frames = WINDOW
		config.queue_capacity = QUEUE_CAPACITY
		config.history_slots = HISTORY_SLOTS
		config.check_distance = 0
		config.sync_test = false
		config.max_snapshot_bytes = SNAPSHOT_BYTES
		config.replay_max_frames = FRAMES
		config.storage_budget_bytes = config.required_storage_bytes()
		config.diagnostic_seed = "2"
		config.diagnostic_version = "p2p-max-width-v1"
		context.equal(config.validate(), Types.Code.OK, "maximum-width config validates")
		context.equal(config.storage_budget_bytes <= MEMORY_CAP, true, "maximum-width session storage stays within 16 MiB")
		context.equal((config.queue_capacity + 1) * WIDTH <= MEMORY_CAP, true, "maximum-width queue bytes stay within 16 MiB")
		var local: T.Message = T.Message.new()
		local.kind = T.Kind.SYNC_REQUEST
		local.sender_id = _id(player)
		local.connection_id = _id(player + 20)
		local.session_id = _id(90, 16)
		local.config.player_count = COUNT
		local.config.input_width = WIDTH
		local.config.input_delay = DELAY
		local.config.max_prediction = WINDOW
		local.config.queue_capacity = QUEUE_CAPACITY
		local.config.desync_interval = 60
		local.config.neutral_input = neutral.duplicate()
		local.config.roster.clear()
		local.config.roster.append(_id(0))
		local.config.roster.append(_id(1))
		var game: RefCounted = Game.new(COUNT, WIDTH)
		var peer: Peer = Peer.new()
		var configured: int = peer.configure(config, local, game, handshake, input_options, lifecycle)
		context.equal(configured, I.Code.OK, "maximum-width peer configures")
		if configured != I.Code.OK:
			return
		peers.append(peer)
		games.append(game)
		configs.append(config)
	for player: int in range(COUNT):
		var tokens: Array[PackedByteArray] = []
		for remote: PackedByteArray in peers[player].peer_ids():
			tokens.append(_id(remote[0] + player * 8, 16))
		context.equal(peers[player].begin(0, tokens), I.Code.OK, "maximum-width handshake begins")
	var mesh: Dictionary = { "peers": peers, "games": games, "now": 0 }
	var handshake_limits: T.Limits = T.Limits.new()
	handshake_limits.player_count = COUNT
	handshake_limits.input_width = WIDTH
	handshake_limits.max_packet_bytes = PACKET_BYTES
	for iteration: int in range(6):
		var handshake_packets: Array[Dictionary] = _drain(mesh)
		if iteration == 0:
			context.equal(handshake_packets.size(), COUNT, "maximum-width handshake emits one request per peer")
			for packet: Dictionary in handshake_packets:
				var decoded_request: T.Result = Codec.decode(packet.bytes, handshake_limits)
				context.equal(decoded_request.code, T.Code.OK, "maximum-width handshake request decodes")
				if decoded_request.code == T.Code.OK:
					context.equal(decoded_request.message.config.input_width, WIDTH, "maximum-width handshake preserves config width")
					context.equal(decoded_request.message.config.neutral_input.size(), WIDTH, "maximum-width handshake preserves neutral input")
					context.equal(decoded_request.message.config.neutral_input, neutral, "maximum-width handshake preserves neutral bytes")
					context.equal(decoded_request.message.max_packet_bytes, PACKET_BYTES, "maximum-width handshake advertises the packet cap")
		_deliver(context, mesh, handshake_packets)
	for player: int in range(COUNT):
		var peer: Peer = peers[player]
		context.equal(peer.network_status().state, "running", "maximum-width handshake reaches running")
		var remote_key: String = _id(1 - player).hex_encode()
		var observed_handshake: Dictionary = peer.network_status().peers[remote_key].handshake
		context.equal(observed_handshake.state, "running", "maximum-width endpoint handshake agrees")
		context.equal(observed_handshake.remote_packet_bytes, PACKET_BYTES, "maximum-width handshake retains the packet cap")
		context.equal(observed_handshake.remote_input_delay, DELAY, "maximum-width handshake binds the declared input delay")
		context.equal(peer.status().current_frame, 0, "maximum-width session starts at frame zero")
		peer.drain_events()
	var samples: Array[PackedByteArray] = []
	for frame: int in range(FRAMES):
		for slot: int in range(COUNT):
			samples.append(_wide_sample(slot, frame, WIDTH))
	var reference: RefCounted = Reference.new(COUNT, 2, WIDTH)
	var reference_states: Array[PackedByteArray] = [reference.bytes()]
	for frame: int in range(FRAMES):
		var row: Array[Dictionary] = []
		for slot: int in range(COUNT):
			var expected: PackedByteArray = neutral if frame < DELAY else samples[(frame - DELAY) * COUNT + slot]
			row.append({ "player": slot, "bytes": expected.hex_encode(), "status": "confirmed" })
		context.equal(reference.advance(row), "", "independent maximum-width reference advances frame %d" % frame)
		reference_states.append(reference.bytes())
	var withheld: Array[Dictionary] = []
	var held_count: int = 0
	var reordered_count: int = 0
	for frame: int in range(FRAMES):
		mesh.now = (frame + 1) * 1000
		for player: int in range(COUNT):
			var peer: Peer = peers[player]
			var sample_frame: int = peer.status().current_frame
			context.equal(sample_frame, frame, "maximum-width peer %d reaches frame %d" % [player, frame])
			var sample: PackedByteArray = samples[sample_frame * COUNT + player]
			var result: Driver.StepResult = peer.step(mesh.now, [Driver.LocalInput.new(player, sample_frame, sample)])
			context.equal(result.code, Types.Code.OK, "maximum-width peer %d advances frame %d" % [player, frame])
			if result.code != Types.Code.OK:
				return
		var packets: Array[Dictionary] = _drain(mesh)
		var held_direction: int = 0 if frame == 2 else (1 if frame == 5 else -1)
		var release_direction: int = 0 if frame == 3 else (1 if frame == 6 else -1)
		if held_direction >= 0:
			for packet: Dictionary in packets:
				if packet.from == held_direction:
					withheld.append(packet)
					held_count += 1
				else:
					context.equal(peers[packet.to].receive(packet.bytes, _id(packet.from), mesh.now), I.Code.OK, "deliver opposite maximum-width packet")
			_deliver(context, mesh, _drain(mesh))
		elif release_direction >= 0:
			_deliver(context, mesh, packets)
			_deliver(context, mesh, _drain(mesh))
			for packet: Dictionary in withheld:
				if packet.from != release_direction:
					continue
				context.equal(peers[packet.to].receive(packet.bytes, _id(packet.from), mesh.now), I.Code.OK, "deliver older maximum-width packet after newer input")
				reordered_count += 1
			withheld.clear()
			_deliver(context, mesh, _drain(mesh))
		else:
			_deliver(context, mesh, packets)
			_deliver(context, mesh, _drain(mesh))
		if frame == 2:
			for player: int in range(COUNT):
				context.equal(peers[player].statistics().rollback_count, 0, "timely maximum-width delivery predicts without correction")
	var rounds: int = 0
	while rounds < 16:
		var ready: bool = true
		for peer: Peer in peers:
			var progress: Types.RecordingStatus = peer.recording_status()
			if progress.finalized_frames != FRAMES or progress.pending_frames != 0 or peer.status().pending_rollback_frame != -1:
				ready = false
		if ready:
			break
		rounds += 1
		mesh.now += 1000
		for peer: Peer in peers:
			context.equal(peer.recover(mesh.now).code, Types.Code.OK, "maximum-width recovery finalizes confirmed history")
		_deliver(context, mesh, _drain(mesh))
		_deliver(context, mesh, _drain(mesh))
	context.equal(rounds < 16, true, "maximum-width peers settle within bounded recovery rounds")
	context.equal(withheld.is_empty(), true, "every withheld maximum-width packet is delivered")
	context.equal(held_count > 0, true, "withheld actual maximum-width packets")
	context.equal(reordered_count > 0, true, "older maximum-width packets arrived after newer input")
	for player: int in range(COUNT):
		var peer: Peer = peers[player]
		var observed: Types.Status = peer.status()
		context.equal(observed.current_frame, FRAMES, "maximum-width peer %d finishes every frame" % player)
		context.equal(observed.confirmed_frame >= FRAMES - 1, true, "maximum-width peer %d confirms the full prefix" % player)
		context.equal(observed.pending_rollback_frame, -1, "maximum-width peer %d has no pending correction" % player)
		var statistics: Types.Statistics = peer.statistics()
		context.equal(statistics.rollback_count > 0, true, "maximum-width peer %d performs a real rollback" % player)
		context.equal(statistics.resimulated_frames > 0, true, "maximum-width peer %d resimulates corrected history" % player)
		var progress: Types.RecordingStatus = peer.recording_status()
		context.equal(progress.finalized_frames, FRAMES, "maximum-width peer %d finalizes every recorded frame" % player)
		context.equal(progress.omitted_frames, 0, "maximum-width peer %d omits no recorded frames" % player)
		context.equal(games[player].game.bytes(), reference_states[FRAMES], "maximum-width peer %d canonical bytes match the independent reference" % player)
		context.equal(games[player].game.bytes(), games[0].game.bytes(), "maximum-width peers converge on canonical bytes")
	for frame: int in range(FRAMES):
		for player: int in range(COUNT):
			var row: Types.FrameInputs = peers[player].confirmed_inputs(frame)
			context.equal(row != null, true, "maximum-width peer %d exposes confirmed frame %d" % [player, frame])
			if row == null:
				continue
			for slot: int in range(COUNT):
				var expected: PackedByteArray = neutral if frame < DELAY else samples[(frame - DELAY) * COUNT + slot]
				var actual: Types.InputResult = row.read(slot)
				context.equal(actual.status, Queue.Status.CONFIRMED, "maximum-width confirmed frame %d slot %d is confirmed" % [frame, slot])
				context.equal(actual.bytes, expected, "maximum-width confirmed frame %d slot %d keeps original input" % [frame, slot])
	var capture: Driver.StepResult = peers[0].capture_replay_boundary()
	context.equal(capture.code, Types.Code.OK, "maximum-width peer captures the terminal replay boundary")
	context.equal(capture.frame_before, FRAMES, "maximum-width capture starts at the final frame")
	context.equal(capture.frame_after, FRAMES, "maximum-width capture adds no frame")
	var recorded: RefCounted = peers[0].replay()
	context.equal(recorded.input_width(), WIDTH, "maximum-width replay records the width")
	context.equal(recorded.player_count(), COUNT, "maximum-width replay records the roster")
	context.equal(recorded.frame_count(), FRAMES, "maximum-width replay records every frame")
	context.equal(recorded.skipped_frames(), 0, "maximum-width replay skips no frame")
	context.equal(recorded.input_delay(), DELAY, "maximum-width replay records the input delay")
	context.equal(recorded.max_prediction_frames(), WINDOW, "maximum-width replay records the prediction window")
	context.equal(recorded.neutral_input(), neutral, "maximum-width replay records the neutral input")
	context.equal(recorded.matches_config(configs[0]), true, "maximum-width replay matches its session config")
	var bytes: PackedByteArray = recorded.to_bytes()
	context.equal(bytes.is_empty(), false, "maximum-width replay serializes bytes")
	context.equal(bytes.size() > WIDTH * FRAMES, true, "maximum-width replay carries full-width rows")
	var decoded: Replay = Replay.new()
	context.equal(decoded.decode(bytes), Replay.DecodeCode.OK, "maximum-width replay decodes")
	context.equal(decoded.frame_count(), FRAMES, "decoded maximum-width replay keeps every frame")
	context.equal(decoded.input_width(), WIDTH, "decoded maximum-width replay keeps the width")
	context.equal(decoded.to_bytes() == bytes, true, "maximum-width replay re-encodes byte-identically")
	context.equal(decoded.to_bytes().size(), bytes.size(), "re-encoded maximum-width replay preserves its byte length")
	context.equal(decoded.checksum(FRAMES).size(), Replay.CHECKSUM_BYTES, "maximum-width replay carries terminal checksum evidence")
	for frame: int in range(FRAMES):
		var row: Types.FrameInputs = decoded.inputs(frame)
		context.equal(row != null, true, "decoded maximum-width replay exposes frame %d" % frame)
		if row == null:
			continue
		for slot: int in range(COUNT):
			var expected: PackedByteArray = neutral if frame < DELAY else samples[(frame - DELAY) * COUNT + slot]
			var actual: Types.InputResult = row.read(slot)
			context.equal(actual.status, Queue.Status.CONFIRMED, "decoded maximum-width frame %d slot %d is confirmed" % [frame, slot])
			context.equal(actual.bytes, expected, "decoded maximum-width frame %d slot %d preserves original input" % [frame, slot])
	var playback_game: RefCounted = Game.new(COUNT, WIDTH)
	var callback_player: Player = Player.new()
	context.equal(callback_player.configure(decoded, playback_game, SNAPSHOT_BYTES), Types.Code.OK, "maximum-width callback replay configures")
	for frame: int in range(FRAMES):
		context.equal(callback_player.step(), Types.Code.OK, "maximum-width callback replay advances frame %d" % frame)
		context.equal(playback_game.game.bytes(), reference_states[frame + 1], "maximum-width callback replay matches canonical frame %d" % frame)
	context.equal(callback_player.step(), Types.Code.OK, "maximum-width callback replay validates the terminal boundary")
	context.equal(callback_player.is_final_state_validated(), true, "maximum-width callback replay validates terminal state")
	context.equal(callback_player.step(), Types.Code.FRAME_EXHAUSTED, "maximum-width callback replay completes")
	context.equal(callback_player.is_complete(), true, "maximum-width callback replay reports completion")
	context.equal(playback_game.game.bytes(), games[0].game.bytes(), "maximum-width callback replay matches the uninterrupted confirmed run")
	context.equal(playback_game.game.bytes(), reference_states[FRAMES], "maximum-width callback replay matches the independent reference")
	var expert_game: RefCounted = Game.new(COUNT, WIDTH)
	var expert_player: Player = Player.new()
	context.equal(expert_player.configure_expert(decoded, SNAPSHOT_BYTES), Types.Code.OK, "maximum-width expert replay configures")
	for frame: int in range(FRAMES):
		context.equal(_dispatch_replay(expert_player, expert_game), Types.Code.OK, "maximum-width expert replay advances frame %d" % frame)
		context.equal(expert_game.game.bytes(), reference_states[frame + 1], "maximum-width expert replay matches canonical frame %d" % frame)
	context.equal(_dispatch_replay(expert_player, expert_game), Types.Code.OK, "maximum-width expert replay validates the terminal boundary")
	context.equal(expert_player.is_final_state_validated(), true, "maximum-width expert replay validates terminal state")
	context.equal(_dispatch_replay(expert_player, expert_game), Types.Code.FRAME_EXHAUSTED, "maximum-width expert replay completes")
	context.equal(expert_player.is_complete(), true, "maximum-width expert replay reports completion")
	context.equal(expert_game.game.bytes(), games[0].game.bytes(), "maximum-width expert replay matches the uninterrupted confirmed run")
	context.equal(expert_game.game.bytes(), reference_states[FRAMES], "maximum-width expert replay matches the independent reference")
	context.state(FRAMES, games[0].game.bytes())
	var close_time: int = mesh.now + 1000
	for player: int in range(COUNT):
		context.equal(peers[player].close(close_time, 0), I.Code.OK, "maximum-width peer %d closes cleanly" % player)
		context.equal(peers[player].status().lifecycle, Types.Lifecycle.TERMINATED, "closed maximum-width peer %d terminates" % player)
		context.equal(peers[player].status().reason, Types.Code.TERMINATED, "closed maximum-width peer %d retains clean termination" % player)


func _wide_sample(slot: int, frame: int, width: int) -> PackedByteArray:
	var change_frame: int = 2 if slot == 0 else 5
	var phase: int = 1 if frame >= change_frame else 0
	var fill: int = 17 + slot * 61 + phase * 103
	var bytes: PackedByteArray = PackedByteArray()
	bytes.resize(width)
	bytes.fill(fill)
	bytes[0] = (fill + 1) & 255
	bytes[width / 2] = (fill + 2) & 255
	bytes[width - 1] = (fill + 3) & 255
	return bytes


func _dispatch_replay(player: Player, game: RefCounted) -> int:
	var result: Types.Result = player.begin_advance()
	if result.code != Types.Code.READY:
		return result.code
	while true:
		var request: Types.Request = result.batch.next_request()
		if request == null:
			return Types.Code.OK
		var checksum: PackedByteArray = PackedByteArray()
		var ok: bool = false
		if request.kind == Types.Kind.SAVE:
			var saved: Driver.SaveResult = game.save_state(request.frame, request.writer)
			ok = saved.ok
			checksum = saved.checksum
		else:
			ok = game.simulate_frame(request.frame, request.inputs)
		var code: int = player.complete_request(request.batch_id, request.request_id, ok, checksum).code
		if code != Types.Code.OK:
			return code
	return Types.Code.OK
